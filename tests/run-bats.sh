#!/usr/bin/env bash
# npm test: run the suite with TMPDIR in a fresh directory that only the user can write, up to the
# root. judge.sh does not start devin below a directory others can write (a shared /tmp, as on a
# Linux runner with no TMPDIR), so the tests that expect the Devin judge need one. The base is the
# first that passes the check: the caller's TMPDIR, the user's own temporary directory on macOS, or
# XDG_RUNTIME_DIR; never one under the user's real home (judge.sh refuses a devin there, and the
# fake devin lives under TMPDIR), nor one inside a git repository (judge.sh refuses that too). With none, the suite still runs in the caller's TMPDIR (or /tmp),
# and RUNBATS_NO_PRIVATE_TMP (the reason) tells the tests that need the Devin judge to skip. Its
# name does not start with VETDD_: evidence.sh records every VETDD_ name it sees.
set -u
# With CDPATH set, cd prints the directory it found, and the paths below would hold two lines.
unset CDPATH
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
for c in "${TMPDIR:-}" "$darwin" "${XDG_RUNTIME_DIR:-}"; do
  [ -n "$c" ] || continue
  [ -d "$c" ] || continue
  c="$(cd "$c" && pwd -P)" || continue
  case "$c/" in "${pwhome:-/nonexistent}"/*) why="$why${why:+; }$c is under your home directory"; continue ;; esac
  # judge.sh refuses a temporary directory inside a git repository (or one git cannot tell about):
  # the same check, so such a TMPDIR is passed over.
  vetdd_outside_git_worktree "$c" || { why="$why${why:+; }$c is inside a git repository, or git cannot tell"; continue; }
  # The Devin sandbox profile refuses a path with a character outside printable ASCII, a quote, or a
  # backslash (vetdd_devin_sandbox_profile): the same test, so such a TMPDIR is passed over too.
  if perl -e 'exit($ARGV[0] =~ /[^\x20-\x7e]|["\\]/ ? 0 : 1)' "$c"; then
    why="$why${why:+; }$c holds a character the Devin sandbox profile refuses"; continue
  fi
  if w="$(vetdd_private_ancestors "$c")"; then base="$c"; break; fi
  why="$why${why:+; }$w"
done
if [ -z "$base" ]; then
  # The fallback is the caller's TMPDIR, else /tmp, but never one inside a git repository: judge.sh
  # refuses that for every judge, so the tests that start one without devin would fail there too.
  for c in "${TMPDIR:-}" /tmp; do
    [ -n "$c" ] && [ -d "$c" ] || continue
    c="$(cd "$c" && pwd -P)" || continue
    vetdd_outside_git_worktree "$c" || continue
    base="$c"; break
  done
  [ -n "$base" ] || { printf 'tests/run-bats.sh: no temporary directory outside a git repository (TMPDIR, /tmp)\n' >&2; exit 1; }
  export RUNBATS_NO_PRIVATE_TMP="no private temporary directory: ${why:-none found}"
  printf 'tests/run-bats.sh: WARN: %s; the tests that need the Devin judge are skipped\n' "$RUNBATS_NO_PRIVATE_TMP" >&2
fi
# VETDD_RUN_BATS_DRY=1: print the base it chose (and RUNBATS_NO_PRIVATE_TMP when set) and stop.
if [ -n "${VETDD_RUN_BATS_DRY:-}" ]; then
  printf '%s\n' "$base"
  [ -z "${RUNBATS_NO_PRIVATE_TMP:-}" ] || printf 'RUNBATS_NO_PRIVATE_TMP=%s\n' "$RUNBATS_NO_PRIVATE_TMP"
  exit 0
fi
t="$(mktemp -d "$base/vetdd-bats.XXXXXX")" || exit 1
# Removed on any exit (an interrupted run too); some tests leave read-only copies in it. Kept when
# bats is asked to keep its own (--no-tempdir-cleanup), so what it names can still be read.
keep=""
for a in "$@"; do [ "$a" != --no-tempdir-cleanup ] || keep=1; done
if [ -n "$keep" ]; then printf 'run-bats.sh: keeping %s\n' "$t" >&2
else trap 'chmod -R u+w "$t" 2>/dev/null; rm -rf "$t"' EXIT; fi
# bats runs in the background, in a process group of its own, and is waited for, so a signal to this
# script is handled at once (bash runs a trap only after a foreground child ends): it is passed on to
# that whole group (bats runs its suite and the tests as processes of their own), bats is waited for,
# and the script exits with the signal's own code (128 + its number), as judge.sh does; the EXIT trap
# then removes the directory. A background command of a script starts with INT and QUIT ignored, and
# what it runs inherits that (the tests that send Ctrl-C to a script would see nothing): perl puts
# them back to the default before it runs bats.
child=""
stop() {
  trap '' INT TERM HUP
  [ -z "$child" ] || { kill -s "$1" -- "-$child" 2>/dev/null || kill -s "$1" "$child" 2>/dev/null; wait "$child" 2>/dev/null; }
  exit "$2"
}
trap 'stop INT 130' INT; trap 'stop TERM 143' TERM; trap 'stop HUP 129' HUP
# Standard input is passed on as it is (a background command would read /dev/null).
TMPDIR="$t" perl -e 'setpgrp(0, 0); $SIG{INT} = $SIG{QUIT} = "DEFAULT"; exec { $ARGV[0] } @ARGV or exit 127' \
  "$here/../node_modules/.bin/bats" "$here" "$@" <&0 &
child=$!
rc=0; wait "$child" || rc=$?
exit "$rc"
