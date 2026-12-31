# omux for macOS

Install the [omux](https://omux.app) desktop app to work with Claude Code, Codex, Gemini and terminal sessions in one workspace. Requires an Apple silicon Mac running macOS 14 or later.

Run one of these commands in Terminal.

```sh
npx @oozn/omux
```

```sh
bunx @oozn/omux
```

You can also [download the signed disk image](https://github.com/onurozcan/omux/releases/latest) and drag omux into Applications.

## What the installer does

The package contains a shell installer with no npm dependencies or install hooks. Running it downloads the corresponding release ZIP from [GitHub](https://github.com/onurozcan/omux/releases), checks the SHA-256 digest, verifies the signed app and asks Gatekeeper to assess it. It installs into `/Applications` without requesting administrator privileges. Open omux from Applications when the command finishes.

An existing copy stays in place. To update it, use **omux → Check for Updates…** in the menu bar. If you prefer another location, choose an existing writable folder with `npx @oozn/omux --destination "$HOME/Applications"`.

Run `npx @oozn/omux --help` to see the options. The app supplies its own `omux` command inside sessions. Install and sign in to your preferred agent CLIs separately.

## Links

[Website](https://omux.app) · [Source](https://github.com/onurozcan/omux) · [Report an issue](https://github.com/onurozcan/omux/issues) · [MIT license](https://github.com/onurozcan/omux/blob/main/LICENSE)
