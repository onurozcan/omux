# Your own server for the iPhone app

At home, [omux on your iPhone](ios.md) reaches your Mac directly. Anywhere else the two need a place where both can call, because your router lets nobody in from outside. That is all this server does: it passes on what they send each other.

It is a small Cloudflare Worker in [`relay/`](../relay) that runs in your own account. For one person it stays far below the limits of [Cloudflare's free plan](https://developers.cloudflare.com/durable-objects/platform/pricing/).

## Setting it up

You need a [Cloudflare account](https://dash.cloudflare.com/sign-up) and [Node.js](https://nodejs.org).

```sh
git clone https://github.com/onurozcan/omux.git
cd omux/relay
npx wrangler deploy
```

Wrangler opens your browser so you can sign in. At the end it prints the address of your server, such as `https://omux-relay.your-name.workers.dev`.

On your Mac, open **Settings › Phone**, choose **My own server**, enter the address and click **Check**. Once a phone is connected or a code is on show, it says **Connected**.

A new phone gets the address with the code. A phone you connected before learns it the next time it is in the same network as your Mac. Nothing has to be typed on the phone.

To update the server, run `git pull` and `npx wrangler deploy` again. `npx wrangler delete` removes it.

## What the server knows

- **It can't read anything.** Your phone and your Mac encrypt everything for each other before it leaves them. The server sees who is connected, when, and how much they send.
- **It keeps two things for each Mac:** a hash of the token that only this Mac has and uses for no other server, so nobody else can take its calls, and the day it was last there. After 90 days without the Mac, both are deleted.
- **It writes no logs.** `observability` is off in `wrangler.jsonc`.
- **It doesn't decide who gets in.** Your Mac does. Someone who knows your server's address can't reach your sessions with it, or find out whether your Mac is there: for that they would need the number made from your Mac's key, which only the code holds.

## Trying it on your Mac

```sh
cd relay
npx wrangler dev --port 8799
```

In another window, `node --test --test-force-exit test.mjs` checks it. To try it with omux, enter `http://` with your Mac's own address and the port, such as `http://192.168.1.4:8799`. omux takes an address without `https` only in your own network.

## Running something else

Any server that does the following works. A room is 20 hex digits that omux makes from your Mac's key, and every address is a WebSocket.

| Address | Who calls | What happens |
| --- | --- | --- |
| `/v1/<room>/mac` | The Mac, with `Authorization: Bearer <token>` | It waits there. The first token seen in a room owns it, and any other gets 403. |
| `/v1/<room>/phone` | A phone | The Mac gets the text message `{"call":"<32 hex digits>"}`. Without a Mac there, the phone gets 503. |
| `/v1/<room>/take/<call>` | The Mac, with the same header | From now on, every binary message goes from one end to the other unchanged. |

What the phone sends before the Mac has taken the call has to be kept and sent first. Messages have at most 65,535 bytes. When one end leaves, close the other.

Once a caller has shown the Mac that it is one of its phones, the Mac says so on the line where it waits: `{"known":"<call>"}`. This relay allows 16 calls in a room at a time. When another comes, it ends the oldest one that isn't known, so nobody can block the way by calling and saying nothing. Your server may ignore the message.
