#!/usr/bin/env bash
# npm test: run the suite with TMPDIR in a fresh directory that only the user can write, up to the
# root. judge.sh does not start devin below a directory others can write (a shared /tmp, as on a
# Linux runner with no TMPDIR), so the tests that expect the Devin judge need one. The base is the
# user's own temporary directory on macOS, XDG_RUNTIME_DIR where it is set, else ~/.cache/vetdd-test.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/helpers/private-tmp.bash"
if [ "$(uname -s)" = Darwin ] && base="$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null)" && [ -d "$base" ]; then :
elif [ -n "${XDG_RUNTIME_DIR:-}" ] && [ -d "$XDG_RUNTIME_DIR" ]; then base="$XDG_RUNTIME_DIR"
else base="${HOME:?}/.cache/vetdd-test"; mkdir -p "$base" && chmod 700 "$base" || exit 1
fi
base="$(cd "$base" && pwd -P)" || exit 1
why="$(vetdd_private_ancestors "$base")" || { printf 'tests/run-bats.sh: %s\n' "$why" >&2; exit 1; }
t="$(mktemp -d "$base/vetdd-bats.XXXXXX")" || exit 1
TMPDIR="$t" "$here/../node_modules/.bin/bats" "$here" "$@"
rc=$?
rm -rf "$t"
exit "$rc"
