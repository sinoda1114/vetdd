#!/usr/bin/env bash
# npm test: run the suite with TMPDIR in a fresh directory that only the user can write, up to the
# root. judge.sh does not start devin below a directory others can write (a shared /tmp, as on a
# Linux runner with no TMPDIR), so the tests that expect the Devin judge need one. The base is the
# first that passes the check: the caller's TMPDIR, the user's own temporary directory on macOS,
# XDG_RUNTIME_DIR, else ~/.cache/vetdd-test. With none, the suite still runs in the caller's TMPDIR
# (or /tmp), and VETDD_NO_PRIVATE_TMP (the reason) tells the tests that need the Devin judge to skip.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/helpers/private-tmp.bash"
darwin=""; [ "$(uname -s)" != Darwin ] || darwin="$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null)"
# VETDD_RUN_BATS_SKIP_DARWIN=1 (with VETDD_RUN_BATS_DRY=1, for its own tests): pass over the macOS one.
[ -z "${VETDD_RUN_BATS_DRY:-}" ] || [ -z "${VETDD_RUN_BATS_SKIP_DARWIN:-}" ] || darwin=""
# The user's real home (the password database's): judge.sh does not use a devin under it, and the
# tests' fake devin lives under TMPDIR, so a base there is not taken either.
# VETDD_RUN_BATS_PWHOME (with VETDD_RUN_BATS_DRY=1, for its own tests) stands in for it.
pwhome="$(perl -e 'print((getpwuid($<))[7] // "")')"
[ -z "${VETDD_RUN_BATS_DRY:-}" ] || [ -z "${VETDD_RUN_BATS_PWHOME:-}" ] || pwhome="$VETDD_RUN_BATS_PWHOME"
[ -z "$pwhome" ] || pwhome="$(cd "$pwhome" 2>/dev/null && pwd -P)" || pwhome=""
[ "$pwhome" != / ] || pwhome=""
base=""; why=""
for c in "${TMPDIR:-}" "$darwin" "${XDG_RUNTIME_DIR:-}" cache; do
  [ -n "$c" ] || continue
  if [ "$c" = cache ]; then c="${HOME:?}/.cache/vetdd-test"; mkdir -p "$c" && chmod 700 "$c" || continue; fi
  [ -d "$c" ] || continue
  c="$(cd "$c" && pwd -P)" || continue
  case "$c/" in "${pwhome:-/nonexistent}"/*) why="$why${why:+; }$c is under your home directory"; continue ;; esac
  if w="$(vetdd_private_ancestors "$c")"; then base="$c"; break; fi
  why="$why${why:+; }$w"
done
if [ -z "$base" ]; then
  base="$(cd "${TMPDIR:-/tmp}" && pwd -P)" || { printf 'tests/run-bats.sh: cannot enter %s\n' "${TMPDIR:-/tmp}" >&2; exit 1; }
  export VETDD_NO_PRIVATE_TMP="no private temporary directory: ${why:-none found}"
  printf 'tests/run-bats.sh: WARN: %s; the tests that need the Devin judge are skipped\n' "$VETDD_NO_PRIVATE_TMP" >&2
fi
# VETDD_RUN_BATS_DRY=1: print the base it chose (and VETDD_NO_PRIVATE_TMP when set) and stop.
if [ -n "${VETDD_RUN_BATS_DRY:-}" ]; then
  printf '%s\n' "$base"
  [ -z "${VETDD_NO_PRIVATE_TMP:-}" ] || printf 'VETDD_NO_PRIVATE_TMP=%s\n' "$VETDD_NO_PRIVATE_TMP"
  exit 0
fi
t="$(mktemp -d "$base/vetdd-bats.XXXXXX")" || exit 1
TMPDIR="$t" "$here/../node_modules/.bin/bats" "$here" "$@"
rc=$?
rm -rf "$t"
exit "$rc"
