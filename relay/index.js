// A relay for omux: it brings a phone and a Mac together that can't reach each other. Both call
// here, and it passes on what they send. That is encrypted between the two, so this server can't
// read or change it, and nothing of it is kept or logged. See docs/phone-server.md.
import { DurableObject } from "cloudflare:workers";

/** How long a phone waits for its Mac to take the call. */
const RINGS = 15_000;
/** A Mac that hasn't been here for this long is forgotten. */
const KEPT = 90 * 86_400_000;
/** Phones that ring or talk in one room at the same time. */
const CALLS = 16;
/** The first words of a phone, and any message after them. omux never sends longer ones. */
const HELLO = 4096, MOST = 70_000;

const say = (text, status) => new Response(text + "\n", { status });
const hex = (bytes) => [...new Uint8Array(bytes)].map((b) => b.toString(16).padStart(2, "0")).join("");

export default {
  fetch(request, env) {
    const { pathname } = new URL(request.url);
    if (pathname === "/") return say("This is a relay for omux. Enter its address in omux on your Mac, in Settings, Phone.", 200);
    const room = pathname.match(/^\/v1\/([0-9a-f]{20})\/(?:mac|phone|take\/[0-9a-f]{32})$/)?.[1];
    if (!room) return say("There is nothing here.", 404);
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") return say("Only omux can use this address.", 426);
    return env.ROOMS.getByName(room).fetch(request);
  },
};

/** One Mac, and the phones that call it. Between two messages it may sleep: what it has to know then is with each connection. */
export class Room extends DurableObject {
  async fetch(request) {
    const [, , , what, call] = new URL(request.url).pathname.split("/");
    if (what === "phone") return this.rings();
    if (!(await this.isOwner(request, what === "mac"))) return say("This room belongs to another Mac.", 403);
    return what === "mac" ? this.waits() : this.takes(call);
  }

  /** The first Mac that waits here owns the room: later only its token may wait and take calls. */
  async isOwner(request, mayMoveIn) {
    const token = request.headers.get("Authorization")?.match(/^Bearer ([0-9a-f]{64})$/)?.[1];
    if (!token) return false;
    const mine = hex(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(token)));
    const owner = this.ctx.storage.kv.get("owner");
    if (owner !== undefined || !mayMoveIn) return owner === mine;
    this.ctx.storage.kv.put("owner", mine);
    return true;
  }

  /** The Mac's line: on it, it hears who calls. */
  async waits() {
    for (const old of this.open("mac")) old.close(4001, "Another line took its place");
    this.ctx.storage.kv.put("seen", Date.now());
    if ((await this.ctx.storage.getAlarm()) === null) await this.ctx.storage.setAlarm(Date.now() + KEPT);
    return this.accept(["mac"], null);
  }

  /** A phone calls. Its Mac is told, and takes the call on a connection of its own. */
  async rings() {
    const [mac] = this.open("mac");
    if (!mac) return say("That Mac isn't here.", 503);
    if (!this.makesRoom()) return say("Too many phones at once.", 429);
    const call = hex(crypto.getRandomValues(new Uint8Array(16)));
    const answer = this.accept(["phone", call], { call, phone: true, since: Date.now() });
    mac.send(JSON.stringify({ call }));
    await this.ctx.storage.setAlarm(Date.now() + RINGS);
    return answer;
  }

  /** Silence keeps nobody out: of those the Mac doesn't know, the one that called first makes room. */
  makesRoom() {
    const calls = this.open("phone").map((ws) => ({ ws, ...ws.deserializeAttachment() }));
    if (calls.length < CALLS) return true;
    const [first] = calls.filter((one) => !one.known).sort((a, b) => a.since - b.since);
    if (!first) return false;
    this.left(first.ws);
    first.ws.close(4003, "Others are calling");
    return true;
  }

  takes(call) {
    const [phone] = this.open(call), about = phone?.deserializeAttachment();
    if (!about || about.taken) return say("That call is over.", 404);
    phone.serializeAttachment({ call, phone: true, taken: true, since: about.since });
    return this.accept(["taken", "for " + call], { call }, about.hello);
  }

  accept(tags, about, first) {
    const [theirs, mine] = Object.values(new WebSocketPair());
    this.ctx.acceptWebSocket(mine, tags);
    if (about) mine.serializeAttachment(about);
    if (first) mine.send(first);
    return new Response(null, { status: 101, webSocket: theirs });
  }

  /** A connection that was closed can be listed a while longer. */
  open(tag) {
    return this.ctx.getWebSockets(tag).filter((one) => one.readyState === WebSocket.READY_STATE_OPEN);
  }

  other(about) {
    return this.open(about.phone ? "for " + about.call : about.call)[0];
  }

  webSocketMessage(ws, message) {
    const about = ws.deserializeAttachment();
    // The Mac's line is there to listen. All it says is which calls are from its phones.
    if (!about) {
      const call = typeof message === "string" && message.match(/^\{"known":"([0-9a-f]{32})"\}$/)?.[1];
      const [phone] = call ? this.open(call) : [];
      if (phone) phone.serializeAttachment({ ...phone.deserializeAttachment(), known: true });
      return;
    }
    if (typeof message === "string" || message.byteLength > MOST) return ws.close(1009, "That isn't from omux");
    const other = this.other(about);
    if (other) return other.send(message);
    // What a phone says first waits with it until the Mac is there. It says no more than that.
    if (!about.phone || about.taken || about.hello || message.byteLength > HELLO) return ws.close(1008, "Nobody is there yet");
    ws.serializeAttachment({ ...about, hello: message });
  }

  webSocketClose(ws) {
    this.left(ws);
  }

  webSocketError(ws) {
    this.left(ws);
  }

  /** One end has gone, so the other can go too. */
  left(ws) {
    const about = ws.deserializeAttachment();
    if (about) this.other(about)?.close(1000, "The other end left");
  }

  async alarm() {
    const now = Date.now();
    let rings = false;
    for (const phone of this.open("phone")) {
      const { taken, since } = phone.deserializeAttachment();
      if (taken) continue;
      if (now - since >= RINGS - 500) phone.close(4002, "The Mac didn't take the call");
      else rings = true;
    }
    const isUsed = this.open("mac").length > 0 || now - (this.ctx.storage.kv.get("seen") ?? 0) < KEPT;
    if (!rings && !isUsed) return this.ctx.storage.deleteAll();
    await this.ctx.storage.setAlarm(now + (rings ? RINGS : KEPT));
  }
}
