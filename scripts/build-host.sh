#!/bin/zsh
# Builds omux-host for Linux, in containers, into build/host/ where build.sh picks it up for
# the app bundle. One self-contained file per architecture: nothing to install beside it.
#
#   scripts/build-host.sh            the architecture of this Mac's containers
#   scripts/build-host.sh all        aarch64 and x86_64 (the other one emulated: slow)
set -euo pipefail
cd "${0:A:h}/.."

if ! docker info >/dev/null 2>&1; then
  command -v colima >/dev/null || { echo "No Docker runtime. Install one: brew install colima docker" >&2; exit 1; }
  colima start --cpu 4 --memory 6 --disk 20 --vm-type vz --mount-type virtiofs >/dev/null
fi
mkdir -p build/host

build() {  # docker platform, name suffix
  echo "Building omux-host for linux/$2…"
  mkdir -p ".build-al2-$2"
  # Built on Amazon Linux 2 for its old C library (2.26): a program runs on that version and
  # every later one, so this reaches Debian 10, Ubuntu 18.04, RHEL 8 and up. Built on a
  # current Ubuntu it asked for 2.38, and wouldn't start on Debian 12 or Ubuntu 22.04.
  # Keep the Mac's Package.resolved out of Linux SwiftPM's working directory.
  docker run --rm --platform "linux/$1" -w /src \
    -v "$PWD/Package.swift:/src/Package.swift:ro" -v "$PWD/Sources:/src/Sources:ro" -v "$PWD/Tests:/src/Tests:ro" \
    -v "$PWD/.build-al2-$2:/src/.build" -v "$PWD/build/host:/out" -v "$PWD/scripts/test-host.sh:/test-host.sh:ro" \
    swift:6.2-amazonlinux2 bash -ec "
      swift build -c release --product omux-host --static-swift-stdlib
      strip -o /out/omux-host-linux-$2 .build/release/omux-host
      timeout 30s bash /test-host.sh /out/omux-host-linux-$2"
  pack "build/host/omux-host-linux-$2"
}

# What the app carries: the program packed small, and the hash it compares with the copy on
# a machine to tell whether that copy is this build.
pack() {
  shasum -a 256 "$1" | cut -d' ' -f1 > "$1.sha256"
  /usr/bin/tar -cJf "$1.tar.xz" --options 'xz:compression-level=9' -C "${1:h}" "${1:t}"
  rm "$1"
  ls -lh "$1.tar.xz" | awk '{print "  " $5 "  " $9}'
}

native=$(docker info --format '{{.Architecture}}')
case "${1:-native}" in
  all) build arm64 aarch64; build amd64 x86_64 ;;
  native)
    case "$native" in
      aarch64|arm64) build arm64 aarch64 ;;
      x86_64|amd64) build amd64 x86_64 ;;
      *) echo "Unsupported Docker architecture: $native" >&2; exit 1 ;;
    esac ;;
  *) echo "usage: $0 [all]" >&2; exit 2 ;;
esac
