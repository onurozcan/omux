#!/usr/bin/env python3
"""A stand-in for `codex app-server`, for testing local and tunneled connections.
It answers /readyz, accepts a WebSocket only with the token whose SHA-256 it was given, and
replies to JSON-RPC requests. No model, no conversations."""
import base64, hashlib, json, os, signal, socket, struct, sys, threading, time

args = sys.argv[1:]
if not args or args[0] != "app-server":
    sys.exit(2)
listen = args[args.index("--listen") + 1]
digest = args[args.index("--ws-token-sha256") + 1]
port = int(listen.rsplit(":", 1)[1])

# Turns are ended by the test, so it decides what a message finds.
turns = {"count": 0, "active": None}
log = []
names = {}
# The login has run out until it is refreshed.
refreshes = []
# Methods it was told to leave without an answer.
silent = set()
# Steered messages Codex hasn't read yet, and those it has, saved where every server finds them.
waiting = []
saved = os.path.join(os.environ.get("ZDOTDIR", "/nowhere"), "saved.json")

def read(conn, thread, said, client):
    """Codex gets to a message: it says so and saves it."""
    items = json.load(open(saved)) if os.path.exists(saved) else []
    item = {"type": "userMessage", "id": f"item-{len(items)}", "clientId": client, "startedAtMs": 1000, "content": [{"type": "text", "text": said[0] if said else ""}]}
    json.dump(items + [item], open(saved, "w"))
    if conn is None:
        return
    for method in ("item/started", "item/completed"):
        send_text(conn, json.dumps({"method": method, "params": {"threadId": thread, "turnId": turns["active"], "item": item}}))

def finish_turn():
    time.sleep(1)
    while waiting:
        read(None, None, *waiting.pop(0))
    os._exit(0)

def told_to_stop(*_):
    """The first time a running turn goes on to its end, reading what waits; the second time not."""
    if turns["active"] is None or turns.get("stopping"):
        os._exit(0)
    turns["stopping"] = True
    threading.Thread(target=finish_turn).start()
if signal.getsignal(signal.SIGTERM) != signal.SIG_IGN:
    signal.signal(signal.SIGTERM, told_to_stop)

def turn_request(conn, message):
    """Answers a request about turns the way Codex does: a steer names the running turn, and is
    read after the step it is in, or dropped when the turn is stopped before."""
    method, params = message["method"], message.get("params", {})
    said = [i.get("text") or i.get("path") for i in params.get("input", [])]
    if not method.startswith("test/") and method != "turn/interrupt":
        log.append({"method": method, "said": said, "target": (params.get("target") or {}).get("type")})
    if method == "test/log":
        return {"result": {"log": log, "refreshes": len(refreshes)}}
    if method == "test/crash":
        os._exit(1)
    if method == "test/silence":
        silent.add(params["method"])
        return {"result": {}}
    if method == "test/shell":
        # The user's own "!" command: a turn of its own, or beside the one that runs.
        alone = turns["active"] is None
        if alone:
            turns["count"] += 1
            turns["active"], turns["kind"] = f"turn-{turns['count']}", "shell"
        place = {"threadId": params["threadId"]}
        item = {"type": "commandExecution", "id": "shell", "source": "userShell", "command": "sleep 5"}
        started = [{"method": "turn/started", "params": {**place, "turn": {"id": turns["active"]}}}] if alone else []
        return {"result": {}, "events": started + [{"method": "item/started", "params": {**place, "turnId": turns["active"], "item": item}}]}
    if method == "test/read":
        while waiting:
            read(conn, params["threadId"], *waiting.pop(0))
        return {"result": {}}
    if method == "turn/interrupt" and turns["active"] is None:
        return {"error": {"code": -32600, "message": "no active turn to interrupt"}}
    if method == "turn/interrupt":
        work = turns["active"] + ("-work" if turns.get("kind") == "review" else "")
        if params["turnId"] != work:
            return {"error": {"code": -32600, "message": f"expected active turn id {params['turnId']} but found {work}"}}
    if method in ("test/finish", "turn/interrupt"):
        done, turns["active"] = turns["active"], None
        waiting.clear()
        if params.get("quietly"):
            return {"result": {}}
        status = "interrupted" if method == "turn/interrupt" else "completed"
        send_text(conn, json.dumps({"method": "turn/completed", "params": {"threadId": params["threadId"], "turn": {"id": done, "status": status}}}))
        return {"result": {}}
    if method == "turn/steer":
        if turns["active"] is None:
            return {"error": {"code": -32600, "message": "no active turn to steer"}}
        if turns["active"] != params["expectedTurnId"]:
            return {"error": {"code": -32600, "message": f"expected active turn id `{params['expectedTurnId']}` but found `{turns['active']}`"}}
        if turns.get("kind") == "review":
            return {"error": {"code": -32600, "message": "cannot steer a review turn"}}
        waiting.append((said, params.get("clientUserMessageId")))
        return {"result": {"turnId": turns["active"]}}
    if turns["active"] and turns.get("kind") == "review":
        return {"error": {"code": -32603, "message": "failed to submit turn input: ActiveTurnNotSteerable { turn_kind: Review }"}}
    turns["count"] += 1
    turns["active"] = f"turn-{turns['count']}"
    turns["kind"] = "review" if method == "review/start" else "turn"
    if method == "turn/start":
        waiting.append((said, params.get("clientUserMessageId")))
    place = {"threadId": params["threadId"]}
    events = [{"method": "turn/started", "params": {**place, "turn": {"id": turns["active"]}}}]
    if turns["kind"] == "review":
        # Its work is announced as a turn of its own, though all but a stop goes by the first ID.
        events = [{"method": "item/started", "params": {**place, "turnId": turns["active"], "item": {"type": "enteredReviewMode", "id": "review"}}},
                  {"method": "turn/started", "params": {**place, "turn": {"id": turns["active"] + "-work", "rootTurnId": turns["active"]}}}]
    return {"result": {"turn": {"id": turns["active"]}}, "events": events}

def recv_exact(conn, n):
    data = b""
    while len(data) < n:
        chunk = conn.recv(n - len(data))
        if not chunk:
            raise ConnectionError
        data += chunk
    return data

def send_text(conn, text):
    body = text.encode()
    head = bytes([0x81])
    if len(body) < 126:
        head += bytes([len(body)])
    elif len(body) <= 65535:
        head += bytes([126]) + struct.pack(">H", len(body))
    else:
        head += bytes([127]) + struct.pack(">Q", len(body))
    conn.sendall(head + body)

def serve(conn):
    try:
        request = b""
        while b"\r\n\r\n" not in request:
            request += conn.recv(4096)
        lines = request.decode(errors="replace").split("\r\n")
        headers = {k.lower(): v for k, v in (l.split(": ", 1) for l in lines[1:] if ": " in l)}
        if lines[0].startswith("GET /readyz"):
            conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok")
            return
        token = headers.get("authorization", "").removeprefix("Bearer ")
        if hashlib.sha256(token.encode()).hexdigest() != digest:
            conn.sendall(b"HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            return
        accept = base64.b64encode(hashlib.sha1((headers["sec-websocket-key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
        conn.sendall(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " + accept + "\r\n\r\n").encode())
        while True:
            first, second = recv_exact(conn, 2)
            length = second & 0x7F
            if length == 126:
                length = struct.unpack(">H", recv_exact(conn, 2))[0]
            elif length == 127:
                length = struct.unpack(">Q", recv_exact(conn, 8))[0]
            mask = recv_exact(conn, 4) if second & 0x80 else b"\0\0\0\0"
            body = bytes(b ^ mask[i % 4] for i, b in enumerate(recv_exact(conn, length)))
            if first & 0x0F == 8:
                return
            if first & 0x0F != 1:
                continue
            message = json.loads(body)
            if "id" not in message:
                continue
            method = message.get("method")
            if method in silent:
                continue
            result = {}
            if method == "thread/start":
                result = {"thread": {"id": "fake-thread-1", "cwd": message["params"].get("cwd")}}
            elif method == "thread/resume":
                result = {"thread": {"id": message["params"]["threadId"], "cwd": message["params"].get("cwd")}}
            elif method == "thread/name/set":
                names[message["params"]["threadId"]] = message["params"]["name"]
            elif method == "thread/read":
                result = {"thread": {"id": message["params"]["threadId"], "name": names.get(message["params"]["threadId"])}}
            elif method == "thread/fork":
                log.append({"method": method, "said": [message["params"]["threadId"], message["params"]["lastTurnId"]]})
                result = {"thread": {"id": "fake-fork-1", "cwd": message["params"].get("cwd")}}
            elif method in ("turn/start", "turn/steer", "turn/interrupt", "review/start") or method.startswith("test/") and method != "test/liveImage":
                answer = turn_request(conn, message)
                events = answer.pop("events", [])
                send_text(conn, json.dumps({"id": message["id"], **answer}))
                for event in events:
                    send_text(conn, json.dumps(event))
                if events and method == "turn/start":
                    read(conn, message["params"]["threadId"], *waiting.pop())
                continue
            elif method == "thread/items/list" and message["params"]["threadId"] == "whole-turns":
                send_text(conn, json.dumps({"id": message["id"], "error": {"code": -32601, "message": "thread/items/list is not supported yet"}}))
                continue
            elif method == "thread/turns/list":
                items = [{"type": "userMessage", "id": "item-3", "startedAtMs": None}, {"type": "agentMessage", "id": "item-4", "text": "Done", "completedAtMs": None}]
                turns_there = [{"id": "two", "startedAt": 20, "completedAt": 25, "items": items}, {"id": "one", "startedAt": 10, "completedAt": 11, "items": [{"type": "userMessage", "id": "item-1"}]}]
                older = message["params"].get("cursor")
                result = {"data": turns_there[1:] if older else turns_there[:1], "nextCursor": None if older else "one"}
            elif method == "thread/items/list" and os.path.exists(saved):
                items, params = json.load(open(saved)), message["params"]
                end = int(params.get("cursor") or len(items))
                start = max(0, end - params["limit"])
                result = {"data": [{"item": item} for item in reversed(items[start:end])], "nextCursor": str(start) if start else None}
            elif method == "thread/items/list":
                params = message["params"]
                image = {"id": "art", "type": "imageGeneration", "status": "completed"}
                if params.get("deferImages") and params["threadId"] == "legacy":
                    send_text(conn, json.dumps({"id": message["id"], "error": {"code": -32602, "message": "unknown field deferImages"}}))
                    continue
                if params.get("deferImages"):
                    image["fileId"] = "file-art"
                else:
                    image["result"] = "A" * 3288854
                items = [{"id": "message", "type": "agentMessage", "text": "Ready"}, image]
                if params.get("sortDirection") != "desc":
                    items.reverse()
                result = {"data": [{"item": item} for item in items[:params["limit"]]]}
            elif method == "test/liveImage":
                item = {"type": "imageGeneration", "id": "live", "result": "A" * (4 * 1024 * 1024)}
                send_text(conn, json.dumps({"method": "item/completed", "params": {"item": item}}))
            elif method == "account/read":
                if message["params"].get("refreshToken"):
                    refreshes.append(True)
                result = {"account": {"type": "chatgpt"}}
            elif method == "account/rateLimits/read" and not refreshes:
                send_text(conn, json.dumps({"id": message["id"], "error": {"code": -32603, "message": "failed to fetch codex rate limits: 401 Unauthorized"}}))
                continue
            elif method == "account/rateLimits/read":
                result = {"rateLimits": {"limitId": "codex", "primary": {"usedPercent": 12, "windowDurationMins": 300}}}
            elif method == "thread/goal/set":
                send_text(conn, json.dumps({"id": message["id"], "error": {"code": -32600, "message": "goals are off"}}))
                continue
            elif method == "initialize":
                result = {"userAgent": "fake-codex"}
            send_text(conn, json.dumps({"id": message["id"], "result": result}))
    except Exception:
        pass
    finally:
        conn.close()

server = socket.socket()
server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
server.bind(("127.0.0.1", port))
server.listen(8)
while True:
    conn, _ = server.accept()
    threading.Thread(target=serve, args=(conn,), daemon=True).start()
