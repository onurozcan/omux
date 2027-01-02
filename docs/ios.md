# omux on your iPhone

See your sessions, answer what they ask, write to them and start new ones from your phone. The app is a remote for omux on your Mac. The agents, your code and your logins stay there.

The app isn't in the App Store yet. Until it is, you can [build it yourself](#building-it).

## Connecting your phone

1. On your Mac, open **Settings › Phone**. It shows a code.
2. On your iPhone, open omux and scan it. Allow omux to find devices on your network when iOS asks.

A code works for one phone and for 10 minutes. **Copy as a link** gives the same as text, to paste in the app instead.

At home your phone finds your Mac in your own network, with nothing in between. To reach it from anywhere else, set up [your own server](phone-server.md).

omux has to be open on your Mac, and the Mac awake. **Keep this Mac awake** in Settings › Phone keeps it from falling asleep by itself while an agent works, and for an hour after one asked you something. Closing the lid still puts it to sleep.

## What it can do

- **Home** shows who needs you first, then who is working and what the others said last.
- **Cards.** Allow or deny a request, answer questions, and approve a plan or say what to change in it. A card shows the whole command or change. Each answer counts only for the request you saw, and only while it is still open.
- **Chat.** Read the conversation as it is written, write to the agent and stop it. A session opens at its newest message, and the ones you looked at last are there at once when you come back to them.
- **Start a session** in any of your projects, with the agent you choose, on a branch of its own if you like.

## What it can't do

These are for your Mac. The Mac checks them, not the phone.

- Open a shell, or type into one. A message goes to the session’s agent or nowhere. When omux can’t tell that the agent is the one reading, the message waits in the session’s message box on your Mac, and the app says so.
- Write to sessions on another machine. omux can’t see from here whether their agent still runs.
- Run commands that begin with `!` or `/`.
- Make an agent ask less: no “allow all edits”, no other permission mode, and no rule for a whole tool or for everything that begins like a command. Where Claude Code offers it, you can allow exactly this command for good in that project.
- Allow a long command before you have scrolled to its end.
- Trust a folder, hooks or an MCP server, or spend money. You can say no to them, or go on without.
- Allow what it can't show in full, such as a very long command or a change to a file of thousands of lines. The card says so.

What a phone allows counts for that one request. A command that then wants omux to type into a shell is asked about separately.

How Claude Code asks in a project is set on your Mac, and sessions started from the phone follow it. The app shows it before you start one, for example “Asks you”, “Rarely asks” or “Doesn’t ask”.

## How it is protected

- Your phone and your Mac talk over an encrypted connection of their own, made with the [Noise protocol](https://noiseprotocol.org/noise.html) (IK, Curve25519, ChaCha20-Poly1305, SHA-256). Nothing between them can read or change what they send, a server included.
- The code holds your Mac's public key and a secret that lets one phone in. After that your Mac knows the phone by its key, which never leaves the phone's Keychain.
- omux listens only while a code is on show or a phone is connected to it, and only for devices in the same network. Calls that say nothing or don't stop are turned away, so they can't take up the places for your phone or slow your Mac down.
- Your conversations aren’t stored on the phone. The app keeps the last ones in memory until iOS or you close it. Only a message you began for a new session is saved, in a file that can’t be read while the phone is locked and isn’t in backups.
- The app asks for Face ID when you open it and before something is allowed. Both are in its settings.
- **Remove** beside a phone in Settings › Phone ends its connection and keeps it out.

## Building it

You need Xcode 26 or later, [XcodeGen](https://github.com/yonaskolb/XcodeGen), and an iPhone with iOS 26 or later.

```sh
brew install xcodegen
cd ios
xcodegen
open omux.xcodeproj
```

Under **Signing & Capabilities**, choose your own team and give the app a bundle identifier of your own. Then run it on your iPhone.

What the phone and the Mac say to each other is in `Sources/OmuxRemote`, which both apps build. The chat is the same page the Mac shows, from `Resources/transcript`. `Tests/omuxTests/RemoteLinkTests.swift` and `PhoneTests.swift` check the connection and what a phone may do:

```sh
swift test --filter 'RemoteLinkTests|PhoneTests'
```
