#!/usr/bin/env bash
# npm test: run the suite with TMPDIR in a fresh directory that only the user can write, up to the
# root. judge.sh does not start devin below a directory others can write (a shared /tmp, as on a
# Linux runner with no TMPDIR), so the tests that expect the Devin judge need one. The base is the
# first that passes the check: the caller's TMPDIR, the user's own temporary directory on macOS,
# XDG_RUNTIME_DIR, else ~/.cache/vetdd-test.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/helpers/private-tmp.bash"
darwin=""; [ "$(uname -s)" != Darwin ] || darwin="$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null)"
base=""; why=""
for c in "${TMPDIR:-}" "$darwin" "${XDG_RUNTIME_DIR:-}" cache; do
  [ -n "$c" ] || continue
  if [ "$c" = cache ]; then c="${HOME:?}/.cache/vetdd-test"; mkdir -p "$c" && chmod 700 "$c" || continue; fi
  [ -d "$c" ] || continue
  c="$(cd "$c" && pwd -P)" || continue
  if w="$(vetdd_private_ancestors "$c")"; then base="$c"; break; fi
  why="$why${why:+; }$w"
done
[ -n "$base" ] || { printf 'tests/run-bats.sh: no private temporary directory: %s\n' "$why" >&2; exit 1; }
# VETDD_RUN_BATS_DRY=1: print the base it chose and stop (its own tests).
[ -z "${VETDD_RUN_BATS_DRY:-}" ] || { printf '%s\n' "$base"; exit 0; }
t="$(mktemp -d "$base/vetdd-bats.XXXXXX")" || exit 1
TMPDIR="$t" "$here/../node_modules/.bin/bats" "$here" "$@"
rc=$?
rm -rf "$t"
exit "$rc"
