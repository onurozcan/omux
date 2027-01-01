# Building omux

```sh
./build.sh
open /Applications/omux.app
```

`build.sh` builds a release binary, assembles `build/omux.app`, and then **replaces `/Applications/omux.app`** so the Finder service and Dock entry stay registered. It uses a Developer ID Application identity when available, then Apple Development, with ad hoc signing as a fallback.

```sh
./build.sh --beta
```

builds and installs **omux Beta** next to the release app instead, with its own bundle id, preferences and workspace, so you can try a branch without touching your sessions. On its first launch it copies the release app's settings.

Run `./build.sh --beta-main` to stage the regular profile in `build/beta-main/omux.app` with automatic updates turned off. This leaves your installed apps untouched.

## Distribution

Push the release commit to GitHub so the Host builds workflow can build and test the two Linux helpers. On your Mac, run

```sh
./scripts/fetch-host.sh
./build.sh --dist
```

The distribution build checks both helper archives against their checksums. It then creates the GitHub release files, signed with the Developer ID certificate and the hardened runtime, notarized, stapled, and packaged as `build/omux-<version>.dmg` and `.zip`. It also signs the zip for Sparkle and adds the version to `site/appcast.xml`, which goes live with the site. It needs the notarization credentials stored once with `xcrun notarytool store-credentials omux-notary`; `--no-notarize` only signs.

### Terminal installers

After publishing the stable GitHub release, run `python3 scripts/prepare-installers.py` from the repository root. It reads the version in `Info.plist`, checks the GitHub asset digests against any local builds, updates `site/install` and writes the npm package and Homebrew cask under `build/installers/`. The generator never publishes.

1. Compare the release hashes and test the installer with `sh site/install --destination "$(mktemp -d)"`. The app is installed only in that directory.
2. Copy `build/installers/Casks/omux.rb` into `Casks/omux.rb` in [homebrew-tap](https://github.com/onurozcan/homebrew-tap), review the change and push it.
3. Review the tarball with `npm publish --dry-run --access public build/installers/oozn-omux-<version>.tgz`, replacing `<version>` with the release number. Publish that tarball without `--dry-run`. Bun and npx use this same package. Confirm both commands report the new version with `--version`.
4. Commit the updated shell installer alongside the Sparkle feed, deploy the tracked site files and compare `curl -fsSL https://omux.app/install` with `site/install`.

## Tests

```sh
swift test
```

The opt-in Codex integration checks are described in [codex.md](codex.md#checks). A GitHub Actions workflow builds and tests every pull request.

The iPhone app has [its own steps](ios.md#building-it), and so has [its server](phone-server.md#trying-it-on-your-mac). With that server running, `OMUX_RELAY=ws://127.0.0.1:8799 swift test --filter PhoneTests` also goes through it.

### Measuring transcript and search performance

Set `OMUX_PROFILE` to a Claude JSONL fixture to time transcript loading and the longest interval between main-thread checks. The WebKit test also reports median and 95th-percentile render and layout times for 40 updates to a 600-message conversation with 12 agents.

```sh
OMUX_PROFILE=/path/to/fixture.jsonl swift test -c release -Xswiftc -enable-testing \
  --filter 'ProfileTests.testLoadOfALargeTranscript|TranscriptPageTests.testLargeConversationAgentUpdatesAndDeepLink'
```

To measure conversation search, opt in separately. This reads the current user’s local history and prints aggregate timings and counts. Run the test alone so the process memory high-water mark excludes earlier tests. The first search uses an empty omux cache. The operating system may already have cached the files.

```sh
OMUX_SEARCH_PROFILE=1 swift test -c release -Xswiftc -enable-testing --filter ProfileTests.testLocalHistorySearch
```
