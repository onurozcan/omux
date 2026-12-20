#!/usr/bin/env python3
"""Prepare the shell installer, npm tarball and Homebrew cask for a published release."""
import hashlib
import json
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
out = root / "build/installers"
version = plistlib.loads((root / "Info.plist").read_bytes())["CFBundleShortVersionString"]
repo = "onurozcan/omux"
release = json.loads(subprocess.check_output([
    "gh", "release", "view", "v" + version, "--repo", repo, "--json", "isDraft,isPrerelease,assets"
]))
if release["isDraft"] or release["isPrerelease"]:
    raise SystemExit("Use a published stable release.")


def digest(ext):
    filename = f"omux-{version}.{ext}"
    asset = next((a for a in release["assets"] if a["name"] == filename), None)
    if not asset or asset["state"] != "uploaded" or not re.fullmatch(r"sha256:[0-9a-f]{64}", asset.get("digest") or ""):
        raise SystemExit(f"Missing published asset or SHA-256 digest for {filename}")
    sha = asset["digest"].split(":")[1]
    local = root / "build" / filename
    if local.exists() and hashlib.sha256(local.read_bytes()).hexdigest() != sha:
        raise SystemExit(f"Local {filename} differs from GitHub.")
    return sha


archive, disk_image = digest("zip"), digest("dmg")
script = root / "site/install"
source, count = re.subn(r"(?m)^    version=\S+\n    sha256=\S+$",
                        f"    version={version}\n    sha256={archive}", script.read_text())
if count != 1:
    raise SystemExit("Expected one release version and checksum in site/install.")
script.write_text(source)
subprocess.run(["sh", "-n", script], check=True)

out.mkdir(parents=True, exist_ok=True)
cask = out / "Casks/omux.rb"
cask.parent.mkdir(exist_ok=True)
cask.write_text(f'''cask "omux" do
  version "{version}"
  sha256 "{disk_image}"

  url "https://github.com/{repo}/releases/download/v#{{version}}/omux-#{{version}}.dmg"
  name "omux"
  desc "Workspace for Claude Code, Codex, Gemini and terminal sessions"
  homepage "https://omux.app/"

  auto_updates true
  depends_on macos: :sonoma
  depends_on arch: :arm64

  app "omux.app"
end
''')
print(cask)

# Stage only public files. The one bin uses the same script as the website and
# has a distinct name so it cannot shadow the app's session command.
package = {
    "name": "@oozn/omux",
    "version": version,
    "description": "Install the signed omux desktop app for Claude Code, Codex, Gemini and terminal sessions on macOS.",
    "license": "MIT",
    "homepage": "https://omux.app/",
    "repository": {"type": "git", "url": f"git+https://github.com/{repo}.git"},
    "bugs": {"url": f"https://github.com/{repo}/issues"},
    "keywords": ["macos", "omux", "claude-code", "codex", "gemini", "terminal"],
    "os": ["darwin"],
    "bin": {"omux-installer": "install"},
    "files": ["install"],
}
with tempfile.TemporaryDirectory() as tmp:
    stage = Path(tmp)
    (stage / "package.json").write_text(json.dumps(package, indent=2) + "\n")
    shutil.copy(script, stage / "install")
    (stage / "install").chmod(0o755)
    shutil.copy(root / "docs/install.md", stage / "README.md")
    shutil.copy(root / "LICENSE", stage)
    subprocess.run(["npm", "pack", "--ignore-scripts", "--pack-destination", out], cwd=stage, check=True)
