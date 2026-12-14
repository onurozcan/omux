#!/bin/zsh
# Builds omux.app into ./build.
#   ./build.sh            builds and installs /Applications/omux.app, signed for development.
#   ./build.sh --beta     builds and installs "omux Beta" instead: a separate app with its own
#                         preferences and workspace, so you can try a branch next to the release build.
#   ./build.sh --dist     builds a distributable release: signed with the Developer ID certificate,
#                         hardened runtime, notarized and stapled; produces build/omux-<version>.dmg
#                         and build/omux-<version>.zip. Doesn't install anything.
#                         Needs a notarytool keychain profile (see NOTARY_PROFILE below).
#   ./build.sh --dist --no-notarize   same, but skips notarization (for checking the build).
set -e
# A failure anywhere in a pipeline counts; otherwise a failed swift build goes on to package
# and install the previous binary.
setopt pipe_fail
setopt null_glob
cd "$(dirname "$0")"

NAME=omux
BUNDLE_ID=net.pf1.omux
MODE=install
NOTARIZE=1
NOTARY_PROFILE=${NOTARY_PROFILE:-omux-notary}
for arg in "$@"; do
  case "$arg" in
    --beta) NAME="omux Beta"; BUNDLE_ID=net.pf1.omux.beta ;;
    --dist) MODE=dist ;;
    --no-notarize) NOTARIZE=0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

swift build -c release 2>&1 | grep -E "error|warning: unre|Compiling|Build complete" | tail -20
# The session host for other Macs is built here, not in a container: the build above made it
# for this Mac's processor, and this makes it for the other one.
case "$(uname -m)" in arm64) OTHER_ARCH=x86_64 ;; *) OTHER_ARCH=arm64 ;; esac
# In a build folder of its own: in .build it would take over .build/release, which the rest of
# this script copies from.
swift build -c release --product omux-host --triple "$OTHER_ARCH-apple-macosx" --scratch-path ".build-host-$OTHER_ARCH" 2>&1 | grep -E "error|Build of product" | tail -5

APP="build/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/omux "$APP/Contents/MacOS/omux"
# The `omux` command line tool, on the PATH of every session the app starts.
mkdir -p "$APP/Contents/Resources/bin"
cp .build/release/omux-cli "$APP/Contents/Resources/bin/omux"
cp Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" -c "Set :CFBundleName $NAME" \
  -c "Set :NSServices:0:NSMenuItem:default Open in $NAME" -c "Set :NSServices:0:NSPortName $NAME" "$APP/Contents/Info.plist"
cp Resources/omux.icns "$APP/Contents/Resources/"
# The Transcript tab's page: markdown and syntax highlighting rendered by WebKit, from local files only.
if command -v node >/dev/null; then node --check Resources/transcript/transcript.js; fi
cp -R Resources/transcript "$APP/Contents/Resources/transcript"
cp -R Resources/icons "$APP/Contents/Resources/icons"
# The session host for other machines, when scripts/build-host.sh has built it: omux
# installs it over SSH on a machine a project is set to run on.
# An array, not ls: under null_glob an unmatched pattern vanishes and a bare ls succeeds.
HOST_BUILDS=(build/host/omux-host-linux-*.tar.xz)
if (( ${#HOST_BUILDS} )); then
  mkdir -p "$APP/Contents/Resources/host"
  cp build/host/omux-host-linux-*.tar.xz build/host/omux-host-linux-*.sha256 "$APP/Contents/Resources/host/"
elif [[ "$MODE" == dist ]]; then
  echo "No host builds in build/host: a release without them can't set up other machines." >&2
  echo "Run scripts/fetch-host.sh (GitHub's builds for this commit) first." >&2
  exit 1
fi
# The host for another Mac: one file for Apple silicon and Intel, packed like the Linux ones,
# with the hash omux compares with the copy on a machine. Signed, since Apple silicon runs
# nothing unsigned, and hashed after: the signature is part of the file. $1 identity,
# remaining args extra codesign options.
pack_mac_host() {
  local identity=$1; shift
  local out="$APP/Contents/Resources/host"
  mkdir -p "$out"
  lipo -create .build/release/omux-host ".build-host-$OTHER_ARCH/release/omux-host" -output "$out/omux-host-darwin"
  strip "$out/omux-host-darwin" 2>/dev/null
  codesign --force --sign "$identity" --identifier "$BUNDLE_ID.host" "$@" "$out/omux-host-darwin" 2>&1 | without "replacing existing signature"
  shasum -a 256 "$out/omux-host-darwin" | cut -d' ' -f1 > "$out/omux-host-darwin.sha256"
  /usr/bin/tar -cJf "$out/omux-host-darwin.tar.xz" --options 'xz:compression-level=9' -C "$out" omux-host-darwin
  rm "$out/omux-host-darwin"
}
for bundle in .build/release/*.bundle; do
  [ -e "$bundle" ] && cp -R "$bundle" "$APP/Contents/Resources/"
done
# Sparkle, for updates. The binary looks for it in Contents/Frameworks (see Package.swift).
SPARKLE_DIR=.build/artifacts/sparkle/Sparkle
mkdir -p "$APP/Contents/Frameworks"
cp -R "$SPARKLE_DIR/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" "$APP/Contents/Frameworks/"

# Filters a command's output like grep -v, without failing when nothing is left to print.
without() { grep -v "$@" || true; }

# Signs Sparkle's nested helpers with our identity, inside out, so library validation and
# notarization accept them. $1 identity, remaining args extra codesign options.
sign_sparkle() {
  local identity=$1; shift
  local fw="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
  for item in "$fw/XPCServices/Installer.xpc" "$fw/XPCServices/Downloader.xpc" "$fw/Autoupdate" "$fw/Updater.app"; do
    codesign --force --sign "$identity" --preserve-metadata=entitlements "$@" "$item" 2>&1 | without "replacing existing signature"
  done
  codesign --force --sign "$identity" "$@" "$APP/Contents/Frameworks/Sparkle.framework" 2>&1 | without "replacing existing signature"
}
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")

if [[ "$MODE" == "install" ]]; then
  # A stable signing identity keeps macOS from re-asking permissions after each rebuild. The
  # Developer ID certificate is the one releases carry, so a dev build and an update can replace
  # each other in /Applications without Accessibility, Screen Recording and folder grants
  # starting over; without it, the Apple Development certificate, then an ad-hoc signature.
  IDENTITIES=$(security find-identity -v -p codesigning 2>/dev/null || true)
  # awk, not grep: a certificate that isn't there must fall through to the next, not fail under pipe_fail.
  IDENTITY=$(echo "$IDENTITIES" | awk '/Developer ID Application/ && !found { print $2; found = 1 }')
  [[ -z "$IDENTITY" ]] && IDENTITY=$(echo "$IDENTITIES" | awk '/Apple Development/ && !found { print $2; found = 1 }')
  sign_sparkle "${IDENTITY:--}"
  pack_mac_host "${IDENTITY:--}"
  codesign --force --sign "${IDENTITY:--}" "$APP/Contents/Resources/bin/omux" 2>&1 | without "replacing existing signature"
  codesign --force --sign "${IDENTITY:--}" "$APP" 2>&1 | without "replacing existing signature"
  # Install to /Applications so Finder's "Open in omux" service and Dock stay registered.
  rm -rf "/Applications/$NAME.app"
  cp -R "$APP" "/Applications/$NAME.app"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "/Applications/$NAME.app"
  /System/Library/CoreServices/pbs -flush 2>/dev/null || true
  /System/Library/CoreServices/pbs -update 2>/dev/null || true
  echo "Built and installed /Applications/$NAME.app ($(du -sh "$APP" | cut -f1))"
  exit 0
fi

# --- Distribution build ---
IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | grep "Developer ID Application" | head -1 | awk '{print $2}' || true)
if [[ -z "$IDENTITY" ]]; then
  echo "No 'Developer ID Application' certificate in the keychain. Create one in Xcode › Settings › Accounts › Manage Certificates." >&2
  exit 1
fi
if [[ "$NOTARIZE" == 1 ]] && ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
  cat >&2 <<MSG
No notarytool credentials stored as '$NOTARY_PROFILE'. Store them once (asks for an app-specific
password from account.apple.com › Sign-In and Security › App-Specific Passwords):

  xcrun notarytool store-credentials $NOTARY_PROFILE --apple-id <your Apple ID> --team-id L3DA4MMSS3

Or run with --no-notarize to only sign.
MSG
  exit 1
fi

# Hardened runtime and a secure timestamp are required for notarization.
sign_sparkle "$IDENTITY" --options runtime --timestamp
pack_mac_host "$IDENTITY" --options runtime --timestamp
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP/Contents/Resources/bin/omux"
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
codesign --verify --strict --deep "$APP"

ARTIFACT="build/${NAME// /-}-$VERSION"
ZIP="$ARTIFACT.zip"
DMG="$ARTIFACT.dmg"
rm -f "$ZIP" "$DMG"

notarize() {
  echo "Notarizing $1…"
  xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1 | grep -E "status:|id:" | tail -2
}

if [[ "$NOTARIZE" == 1 ]]; then
  ditto -c -k --keepParent "$APP" "$ZIP"
  notarize "$ZIP"
  xcrun stapler staple "$APP" >/dev/null
  rm -f "$ZIP"
fi
# The zip carries the stapled app, so it works offline too.
ditto -c -k --keepParent "$APP" "$ZIP"

# DMG: the app next to an Applications shortcut, so users drag one onto the other.
STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "$NAME $VERSION" -srcfolder "$STAGE" -ov -format UDZO -quiet "$DMG"
rm -rf "$STAGE"
codesign --force --timestamp --sign "$IDENTITY" "$DMG"
if [[ "$NOTARIZE" == 1 ]]; then
  notarize "$DMG"
  xcrun stapler staple "$DMG" >/dev/null
fi

# Appcast for Sparkle: the release notes come from this version's CHANGELOG section, embedded.
# generate_appcast signs the zip with the EdDSA key in the Keychain and merges into site/appcast.xml.
if [[ "$NAME" == omux ]]; then
  STAGE=$(mktemp -d)
  cp "$ZIP" "$STAGE/"
  python3 - "$VERSION" > "$STAGE/omux-$VERSION.html" <<'PY'
import html, re, sys
version = sys.argv[1]
text = open("CHANGELOG.md").read()
start = text.find(f"## [{version}]")
end = text.find("\n## [", start + 1)
section = text[start:end if end > 0 else None].split("\n", 1)[1]
def inline(t):
    t = html.escape(t, quote=False)
    t = re.sub(r"`([^`]+)`", r"<code>\1</code>", t)
    t = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", t)
    return re.sub(r"\[([^\]]+)\]\((https?://[^)]+)\)", r'<a href="\2">\1</a>', t)
out = []
for line in section.splitlines():
    if line.startswith("### "): out.append(f"<h3>{html.escape(line[4:])}</h3>")
    elif line.startswith("- "): out.append(f"<li>{inline(line[2:])}</li>")
    elif line.strip(): out.append(f"<p>{inline(line.strip())}</p>")
body = "\n".join(out).replace("</h3>\n<li>", "</h3>\n<ul>\n<li>").replace("</li>\n<h3>", "</li>\n</ul>\n<h3>")
if body.endswith("</li>"): body += "\n</ul>"
print(f"<html><body style=\"font: 13px -apple-system, sans-serif\">\n{body}\n</body></html>")
PY
  "$SPARKLE_DIR/bin/generate_appcast" --embed-release-notes --link https://omux.app \
    --download-url-prefix "https://github.com/onurozcan/omux/releases/download/v$VERSION/" \
    -o site/appcast.xml "$STAGE" | without -E "^\s*$"
  rm -rf "$STAGE"
  echo "Updated site/appcast.xml (deploy the site to publish the update)"
fi

echo "Built $DMG ($(du -h "$DMG" | cut -f1)) and $ZIP ($(du -h "$ZIP" | cut -f1))"
[[ "$NOTARIZE" == 1 ]] && spctl --assess --type open --context context:primary-signature -v "$DMG" 2>&1 | tail -1 || true
