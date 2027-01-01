// The relay from outside: "npx wrangler dev --port 8799" in this folder, then "node --test --test-force-exit".
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { get } from "node:http";
import { test } from "node:test";

const base = process.env.RELAY ?? "http://127.0.0.1:8799";
const room = () => randomBytes(10).toString("hex"), token = () => randomBytes(32).toString("hex");
const bytes = (n) => new Uint8Array(randomBytes(n));

/** The status of a request that asks for a WebSocket: 101, or why not. */
const status = (path, key) => new Promise((done, fail) => {
  const request = get(base + path, { headers: { Connection: "Upgrade", Upgrade: "websocket", "Sec-WebSocket-Version": "13", "Sec-WebSocket-Key": randomBytes(16).toString("base64"), ...(key && { Authorization: "Bearer " + key }) } });
  request.on("upgrade", (answer, socket) => { socket.destroy(); done(answer.statusCode); });
  request.on("response", (answer) => { answer.resume(); done(answer.statusCode); });
  request.on("error", fail);
});

class Line {
  constructor(path, key) {
    this.heard = []; this.waiting = [];
    this.ws = new WebSocket(base.replace("http", "ws") + path, key ? { headers: { Authorization: "Bearer " + key } } : {});
    this.ws.binaryType = "arraybuffer";
    this.open = new Promise((done, fail) => { this.ws.onopen = () => done(this); this.ws.onerror = () => fail(new Error("no line to " + path)); });
    // wrangler's own server can leave the bare connection open after the two said goodbye.
    this.over = new Promise((done) => {
      this.ws.onclose = (e) => done(e.code);
      const look = setInterval(() => { if (this.ws.readyState > WebSocket.OPEN) { clearInterval(look); setTimeout(done, 300, 0); } }, 20);
      look.unref();
    });
    this.ws.onmessage = ({ data }) => { const next = this.waiting.shift(); next ? next(data) : this.heard.push(data); };
  }
  next() { return this.heard.length ? Promise.resolve(this.heard.shift()) : new Promise((done) => this.waiting.push(done)); }
  send(data) { this.ws.send(data); }
  close() { this.ws.close(); }
}
const line = (path, key) => new Line(path, key).open;
const within = (ms, promise, what) => Promise.race([promise, new Promise((_, fail) => setTimeout(() => fail(new Error("waited for " + what)), ms))]);

async function connected(at = room(), key = token()) {
  const mac = await line(`/v1/${at}/mac`, key), phone = await line(`/v1/${at}/phone`);
  const hello = bytes(300);
  phone.send(hello);
  const { call } = JSON.parse(await within(3000, mac.next(), "the call"));
  const taken = await line(`/v1/${at}/take/${call}`, key);
  assert.deepEqual(new Uint8Array(await within(3000, taken.next(), "the first words")), hello);
  return { at, key, mac, phone, taken, call };
}

test("only its own addresses answer", async () => {
  assert.equal((await fetch(base + "/")).status, 200);
  for (const path of ["/v1", "/v1/abc/mac", `/v1/${room()}/other`, `/v1/${room()}/take/12`, `/v1/${room().toUpperCase()}x/mac`]) assert.equal((await fetch(base + path)).status, 404, path);
  assert.equal((await fetch(`${base}/v1/${room()}/mac`)).status, 426);
});

test("a room belongs to the first Mac, and nobody calls an empty one", async () => {
  const at = room(), key = token();
  assert.equal(await status(`/v1/${at}/phone`), 503, "no Mac is there");
  assert.equal(await status(`/v1/${at}/mac`), 403, "without a token");
  assert.equal(await status(`/v1/${at}/mac`, "short"), 403);
  const mac = await line(`/v1/${at}/mac`, key);
  assert.equal(await status(`/v1/${at}/mac`, token()), 403, "another Mac");
  assert.equal(await status(`/v1/${at}/take/${"0".repeat(32)}`, token()), 403);
  assert.equal(await status(`/v1/${at}/take/${"0".repeat(32)}`, key), 404, "nobody called");
  const next = await line(`/v1/${at}/mac`, key);
  assert.ok([4001, 0].includes(await within(3000, mac.over, "the old line to end")));
  next.close();
});

test("a call is taken once, and both hear each other in order", async () => {
  const { at, key, mac, phone, taken, call } = await connected();
  assert.equal(await status(`/v1/${at}/take/${call}`, key), 404, "taken already");
  const sent = [1, 65_000, 20, 65_535, 3].map(bytes);
  for (const one of sent) taken.send(one);
  for (const one of sent) assert.deepEqual(new Uint8Array(await within(3000, phone.next(), "a message")), one);
  phone.send(sent[1]);
  assert.deepEqual(new Uint8Array(await within(3000, taken.next(), "an answer")), sent[1]);
  phone.close();
  await within(3000, taken.over, "the Mac's end to close");
  mac.close();
});

test("the phone hears when the Mac leaves, and two phones don't mix", async () => {
  const one = await connected(), two = await line(`/v1/${one.at}/phone`);
  two.send(bytes(40));
  const { call } = JSON.parse(await within(3000, one.mac.next(), "the second call"));
  const second = await line(`/v1/${one.at}/take/${call}`, one.key);
  await second.next();
  const word = bytes(10);
  second.send(word);
  assert.deepEqual(new Uint8Array(await within(3000, two.next(), "its own message")), word);
  assert.equal(one.phone.heard.length, 0);
  one.taken.close();
  await within(3000, one.phone.over, "the phone's end to close");
  assert.equal(two.ws.readyState, WebSocket.OPEN);
  for (const each of [two, second, one.mac]) each.close();
});

test("what isn't from omux is shown out", async () => {
  const at = room(), key = token(), mac = await line(`/v1/${at}/mac`, key);
  for (const words of [["text"], [bytes(5000)], [bytes(10), bytes(10)]]) {
    const phone = await line(`/v1/${at}/phone`);
    words.forEach((one) => phone.send(one));
    assert.ok([1008, 1009, 0].includes(await within(3000, phone.over, "the end")));
  }
  const { phone, mac: other } = await connected();
  phone.send(bytes(70_001));
  assert.ok([1009, 0].includes(await within(3000, phone.over, "the end")));
  const many = [];
  for (let i = 0; i < 3; i++) many.push(await line(`/v1/${at}/phone`));
  const codes = await within(25_000, Promise.all(many.map((one) => one.over)), "calls nobody takes");
  assert.ok(codes.every((code) => [4002, 0].includes(code)));
  assert.equal(await status(`/v1/${at}/phone`), 101, "others can call");
  for (const each of [mac, other]) each.close();
});

test("silence keeps no phone out", async () => {
  const at = room(), mac = await line(`/v1/${at}/mac`, token()), many = [], calls = [];
  const ring = async () => { const phone = await line(`/v1/${at}/phone`); calls.push(JSON.parse(await within(3000, mac.next(), "a call")).call); return phone; };
  const know = async (...known) => { for (const call of known) mac.send(JSON.stringify({ known: call })); await new Promise((done) => setTimeout(done, 150)); };
  for (let i = 0; i < 16; i++) many.push(await ring());
  mac.send("nonsense");
  await know(calls[0], "0".repeat(32));
  const late = await ring();
  await within(3000, many[1].over, "the one that waited longest to make room");
  assert.equal(many[0].ws.readyState, WebSocket.OPEN, "the Mac knows this one");
  assert.equal(late.ws.readyState, WebSocket.OPEN);
  await know(...calls.slice(2));
  assert.equal(await status(`/v1/${at}/phone`), 429, "all of them are its phones");
  for (const each of [mac, late, ...many]) each.close();
});
