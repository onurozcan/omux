#!/bin/zsh
# Builds what runs on Linux, the core and the session host, and runs their tests there, in a container, before a push does it in CI.
# Needs a Docker runtime: `brew install colima docker`. Starts Colima if it isn't running.
#
#   scripts/linux-test.sh            build the core and run its tests
#   scripts/linux-test.sh build      build only
#   scripts/linux-test.sh shell      a shell in the container, in the repository
set -euo pipefail
cd "${0:A:h}/.."

if ! docker info >/dev/null 2>&1; then
  command -v colima >/dev/null || { echo "No Docker runtime. Install one: brew install colima docker" >&2; exit 1; }
  echo "Starting Colima…"
  colima start --cpu 4 --memory 6 --disk 20 --vm-type vz --mount-type virtiofs >/dev/null
fi

# Linux SwiftPM removes Package.resolved. Only mount the source inputs and a separate cache
# so the Mac's lockfile, including any local edits, stays untouched.
run() {
  mkdir -p .build-linux
  docker run --rm ${TTY:+-it} -w /src \
    -v "$PWD/Package.swift:/src/Package.swift:ro" -v "$PWD/Sources:/src/Sources:ro" -v "$PWD/Tests:/src/Tests:ro" \
    -v "$PWD/.build-linux:/src/.build-linux" swift:6.2 "$@"
}
case "${1:-test}" in
  build) run swift build --scratch-path .build-linux ;;
  shell) TTY=1 run bash ;;
  test)  run bash -c 'swift build --scratch-path .build-linux && swift test --scratch-path .build-linux' ;;
  *) echo "usage: $0 [test|build|shell]" >&2; exit 2 ;;
esac
