#!/bin/bash
# Exercise a stripped Linux release binary over its own socket before packaging it.
set -euo pipefail
binary="${1:?pass the path to omux-host}"
work=$(mktemp -d)
host() { "$binary" --socket "$work/host.sock" "$@"; }
cleanup() {
  host shutdown || true
  rm -r -- "$work"
}
trap cleanup EXIT

host version
id=$(host new --name reconnect -- /bin/sh -c 'set -e; test -t 0; : </dev/tty; echo ready; read line; echo "received-$line"')
# EOF detaches a noninteractive client. The session must stay alive waiting for input.
host attach "$id" </dev/null >"$work/first"
grep -q '^ready' "$work/first"
host list | grep -q "^$id  running"
printf 'after-drop\n' | host attach "$id" >"$work/second"
for _ in {1..30}; do
  if host list | grep -q "^$id  ended 0"; then break; fi
  sleep 0.1
done
host list | grep -q "^$id  ended 0"
host attach "$id" </dev/null >"$work/replay"
test "$(grep -c '^ready' "$work/replay")" -eq 1
test "$(grep -c '^received-after-drop' "$work/replay")" -eq 1
host close "$id"
test "$(host list)" = "No sessions."
echo "Session survived disconnect, accepted input and replayed the result."
