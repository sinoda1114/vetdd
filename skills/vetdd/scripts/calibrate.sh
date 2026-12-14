#!/usr/bin/env bash
# Record a calibration red without ever losing the uncommitted fix (modes/test.md, principle 2).
#
# Usage (run from the directory the oracle command runs in; paths are relative to it):
#   calibrate.sh unfix   <slice> --file <f>... --oracle-file <o>... [evidence options] -- <command...>
#       Take the fix in <f>... out (staged, unstaged, and new files), run the oracle on the
#       defect, then put every file and its index entry back byte for byte.
#   calibrate.sh plant   <slice> --file <f>... --oracle-file <o>...
#       Save <f>... and fingerprint the oracle and everything else, so a mutation can be planted.
#   calibrate.sh planted <slice> --oracle-file <o>... [evidence options] -- <command...>
#       Check the mutation is in <f>... only and the oracle is untouched, run the oracle, put the
#       saved files and their index entries back.
#   calibrate.sh stub    <slice> --file <product file>... --oracle-file <o>... [--oracle-version <v>]
#                        [--seam <s>] [--infra-exit <code>] -- <command...>
#       The undefined-imports audit (principle 4's quick check): replace every product file the oracle
#       imports with a stub whose exports are all undefined, run the command as a calibration marked
#       audit: {"kind": "undefined-imports", "files": [{path, sha256}]} (each stubbed file and the sha256 of
#       its stub, which check-evidence rule 10b compares with lib/stub.sh), then put the files back. It must end target_failure
#       (exit 0): a test that still passes (exit 1) observes nothing. Stubs: .ts .tsx .jsx .mjs .mts ->
#       `export {};` (.ts .tsx .jsx: the same guarded CommonJS module as .js when the nearest
#       package.json says "commonjs"); .cjs .cts -> `module.exports = {};`; .js -> by the nearest package.json "type"
#       (an empty CommonJS module, or `export {};` for "module"); .py -> a module __getattr__ returning
#       None; any other extension is a usage error before anything changes. Run it once the test is green; it is
#       also the rule 10b record (check-evidence), unless audit-note.sh says it does not apply.
#   calibrate.sh restore <slice>
#       Put back whatever an interrupted unfix, plant, or stub left saved.
#
# A planted run records what was planted: planted: {patch, sha256, files}, the diff from the saved
# originals to the planted files (only those that changed and that the evidence's tree holds, with
# repository paths), kept at the slice's runs/<seq>-planted.patch (evidence.sh --planted, its own option).
#
# Unfix, plant, and stub save a byte copy and the index entry of every <f> before anything changes,
# and restoring always writes those back, so neither line-ending conversion nor a staged edit can
# alter what returns (stub puts a new file in place, so a hard link never keeps the stub). --file and
# --oracle-file take regular files inside the repository (no directories, no symlinks, no newlines),
# compared as files (-ef), so the oracle is never parked under another spelling. --seam, --oracle-version,
# --infra-exit, --test-report, and --oracle-file pass through to evidence.sh <slice> calibration, each
# checked as evidence.sh does before anything is parked. State lives in <git dir>/vetdd-calib/<slice>/,
# survives a killed run, and its path is printed first. One calibration at a time changes a working
# tree: unfix, planted, stub, and restore hold <git dir>/vetdd-calib/.lock, a symbolic link naming the
# pid and slice, and it stays held from plant to its planted, so a second slice can never save the
# defect (or a mutation) as its "original" and write it back over the fix. A killed run leaves the lock
# to its own restore. Fingerprints detect accidental damage; they are not a
# security boundary (anyone who can write .git can already run hooks). The stub audit is a tripwire,
# not a boundary: it stubs only the files named with --file (a product file left out is still real, so
# name every one the oracle imports); a runner that fails on the stub while loading it (native ESM
# reports a missing named export as a link error) goes red for the wrong reason, so read the log.
# Exit: 0 the calibration ended target_failure; 1 it did not; 2 usage or refused (nothing
# changed; also a slice marked abandoned, except for restore); 3 the files could not be put back, or plant could not hand the lock to its hold (state kept).
set -u

unset CDPATH  # `cd dir` must never resolve through CDPATH or print a path
here="$(cd "${BASH_SOURCE[0]%/*}" && pwd)" && [ -n "$here" ] || { echo "calibrate.sh: cannot locate itself" >&2; exit 2; }
. "$here/lib/common.sh"
. "$here/lib/tree-hash.sh"
. "$here/lib/test-report.sh"
. "$here/lib/stub.sh"
vetdd_require_jq calibrate.sh

# A name in a message (a file the user named) can hold control characters: show it filtered.
die() { printf 'calibrate.sh: %s\n' "$(printf '%s' "$1" | vetdd_printable)" >&2; exit "${2:-2}"; }
warn() { printf 'calibrate.sh: %s\n' "$(printf '%s' "$1" | vetdd_printable)" >&2; }

cmd="${1:-}"; slice="${2:-}"
[ -n "$cmd" ] && [ -n "$slice" ] || die "usage: calibrate.sh unfix|plant|planted|stub|restore <slice> ..."
vetdd_is_slice_id "$slice" || die "invalid slice id: $slice"
shift 2
top="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not inside a git working tree"
top="$(cd "$top" && pwd -P)"
# evidence.sh refuses an abandoned slice (lib/common.sh) with exit 2: refused here, before anything
# is parked. restore still runs, so an interrupted calibration can always be put back.
[ "$cmd" = restore ] || ! vetdd_abandoned "$top" "$slice" \
  || die "slice $slice is abandoned (.vetdd/evidence/$slice/abandoned): an older vetdd wrote that mark, and nothing writes it now; record its redesign under a new slice id, or remove the mark to record more runs of it (the slice is then checked under every rule again; modes/test.md, \"Abandoned slices\")"
gitdir="$(git rev-parse --absolute-git-dir 2>/dev/null)" && [ -n "$gitdir" ] || die "cannot locate the git dir"
state="$gitdir/vetdd-calib/$slice"
# The restore command (recovery after an interruption) keeps any content it replaces here.
keep_replaced=0; replaced="$gitdir/vetdd-calib/$slice.replaced.$(date +%Y%m%d%H%M%S).$$"
# The working tree's lock (a slice id never starts with a dot, so no slice is named .lock).
lock="$gitdir/vetdd-calib/.lock"; have_lock=0; took_over=0

# Literal pathspecs (a path with [ ] * ? is a name, not a glob), unquoted names, and whitespace
# handling fixed, so neither the path nor the user's git config changes what is taken out.
g() { GIT_LITERAL_PATHSPECS=1 git -C "$top" -c core.quotePath=false -c apply.whitespace=nowarn "$@"; }
# A fixed diff format against HEAD (staged and unstaged together); only used to take the fix out.
fix_diff() {
  g diff HEAD --no-ext-diff --no-textconv --no-color --no-renames --unified=3 --binary \
    --src-prefix=a/ --dst-prefix=b/ -- "$@"
}

# rel <path>: the repository-relative real path of a regular file, or die.
rel() {
  local p="$1" d
  case "$p" in -*) p="./$p" ;; esac  # dirname and basename would read it as an option
  case "$p" in *$'\n'*) die "a file name containing a newline cannot be parked" ;; esac
  [ ! -L "$p" ] || die "$p is a symlink; pass the file it points to"
  [ -f "$p" ] || die "$p is not a regular file (directories are refused)$(vetdd_split_hint "$1")"
  d="$(cd "$(dirname -- "$p")" && pwd -P)" || die "cannot resolve $p"
  case "$d/" in "$top"/*) ;; *) die "$p is outside the repository" ;; esac
  # Use the name as it is on disk, so a different letter case on a case-insensitive file system is
  # neither missed by git nor written back under the wrong spelling.
  local name
  name="$(vetdd_disk_name "$d" "$p")"
  d="${d#"$top"}"; d="${d#/}"
  # Every component under its on-disk spelling, as evidence.sh records it.
  local path
  path="$(vetdd_disk_path "$top" "${d:+$d/}$name")"
  case "/$(printf '%s' "$path" | tr 'A-Z' 'a-z')/" in */.git/*) die "$p is .git or inside it" ;; esac
  printf '%s\n' "$path"
}

files=(); oracle=(); pass=(); argv=(); have_cmd=0; have_report=0
parse() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --file) [ $# -ge 2 ] || die "--file needs a path"; files+=("$(rel "$2")") || exit 2; shift 2 ;;
      --oracle-file) [ $# -ge 2 ] || die "--oracle-file needs a path"
        o="$(rel "$2")" || exit 2
        # evidence.sh refuses an oracle file name with a control character; refuse it before anything is parked.
        vetdd_inside_repo "$top" "$o" || die "an oracle file name with a control character cannot be used"
        # One entry per file: a file named twice is one oracle file (as evidence.sh records it).
        seen=0
        for x in ${oracle[@]+"${oracle[@]}"}; do [ "$x" = "$o" ] && seen=1; done
        [ "$seen" -eq 1 ] || oracle+=("$o")
        case "$2" in -*) pass+=("$1" "./$2") ;; *) pass+=("$1" "$2") ;; esac; shift 2 ;;
      --seam) [ $# -ge 2 ] || die "$1 needs a value"; pass+=("$1" "$2"); shift 2 ;;
      --infra-exit) [ $# -ge 2 ] || die "$1 needs an exit code"
        # A verify script's "could not observe" exit (2): recorded as infrastructure_error, never as red.
        # Checked here, before anything is parked, with evidence.sh's own range.
        case "$2" in [1-9]|[1-9][0-9]|1[0-9][0-9]|2[0-4][0-9]|25[0-5]) ;; *) die "--infra-exit takes an exit code from 1 to 255" ;; esac
        pass+=("$1" "$2"); shift 2 ;;
      --oracle-version) [ $# -ge 2 ] || die "$1 needs a value"
        # Checked here, before the fix is parked: evidence.sh refuses it with exit 2, which would
        # otherwise read as "the calibration did not go red" (exit 1).
        vetdd_is_slice_id "$2" || die "--oracle-version takes letters, digits, and . _ -"
        pass+=("$1" "$2"); shift 2 ;;
      --test-report) [ $# -ge 2 ] || die "--test-report needs jest-json:<path>"
        # evidence.sh's own checks, here before the fix is parked: its exit 2 would otherwise read as
        # "the calibration did not go red". The path stays relative to the current directory, as evidence.sh reads it.
        case "$2" in jest-json:?*) ;; *) die "--test-report takes jest-json:<path>" ;; esac
        r="$(vetdd_report_rel "$top" "${2#jest-json:}")" \
          || die "--test-report path is not a usable path inside the repository (a symbolic link, outside, through a file, or unreadable): ${2#jest-json:}"
        vetdd_report_allowed "$top" "$r" || die "--test-report path must be an untracked file under .vetdd/reports/ (resolved to $r)"
        have_report=1; pass+=("$1" "$2"); shift 2 ;;
      --) shift; argv=("$@"); have_cmd=1; return ;;
      *) die "unknown option: $1 (--file, --oracle-file, --seam, --oracle-version, --infra-exit, --test-report)$(vetdd_split_hint "$1")" ;;
    esac
  done
}

require_oracle() { [ ${#oracle[@]} -gt 0 ] || die "--oracle-file is required: the oracle must be named so it is never parked"; }
require_cmd() { [ "$have_cmd" -eq 1 ] && [ ${#argv[@]} -gt 0 ] || die "a command after -- is required"; }
require_files() {
  [ ${#files[@]} -gt 0 ] || die "at least one --file is required"
  local f o
  for f in "${files[@]}"; do
    for o in "${oracle[@]}"; do
      # -ef compares the files themselves, so letter case or a hard link cannot disguise the oracle.
      [ ! "$top/$f" -ef "$top/$o" ] || die "$f is the oracle file $o; the oracle must not be parked"
    done
  done
}

# fingerprint <path>: executable bit plus content digest, link target, or absence; "!" if unreadable.
fingerprint() {
  local p="$1" h
  if [ -L "$top/$p" ]; then printf 'link:%s' "$(readlink "$top/$p")"
  elif [ -f "$top/$p" ]; then
    h="$(vetdd_sha256 "$top/$p")" || { printf '!'; return; }
    if [ -x "$top/$p" ]; then printf 'x%s' "$h"; else printf -- '-%s' "$h"; fi
  else printf -- '-'; fi
}
# Both lists are saved by plant and compared by planted, which may run under another locale: each
# runs under LC_ALL=C, so neither the sort order nor printf %q depends on it (#50).
oracle_prints() (
  export LC_ALL=C
  for o in "${oracle[@]}"; do printf '%s %s\n' "$(fingerprint "$o")" "$o"; done | sort
)
# Every path that differs from HEAD or is untracked, minus the saved set, fingerprinted; names are
# printed with %q so a newline in a name stays one entry. Files ignored by git are not covered.
others() (
  export LC_ALL=C
  local p saved base names
  saved=$'\n'"$(cat "$state/files")"$'\n'
  base=HEAD; g rev-parse -q --verify HEAD >/dev/null || base="$(g hash-object -t tree /dev/null)"
  names="$(mktemp "$state/names.XXXXXX")" || { echo '! cannot list changed files'; return; }
  if ! { g diff "$base" --name-only --no-ext-diff --no-renames -z && g ls-files -z --others --exclude-standard; } > "$names"; then
    echo '! git could not list changed files'; rm -f "$names"; return
  fi
  while IFS= read -r -d '' p; do
    case "$saved" in *$'\n'"$p"$'\n'*) continue ;; esac
    printf '%s %q\n' "$(fingerprint "$p")" "$p"
  done < "$names" | sort
  rm -f "$names"
)
unreadable() { grep -q '^!' "$@"; }

# Save a byte copy, its digest, and the index entry of every file in $state/files.
# is_ita <path> <sha>: an intent-to-add entry holds the empty blob, is absent from HEAD, and is
# invisible to `diff --cached` (a staged empty new file is not).
is_ita() {
  [ "$2" = "$(g hash-object -t blob /dev/null)" ] || return 1
  ! g cat-file -e "HEAD:$1" 2>/dev/null || return 1
  g diff --cached --quiet -- "$1"
}

save_originals() {
  local f entry h meta path sha tag
  for f in "${files[@]}"; do
    tag="$(g ls-files -v -- "$f" | cut -c1)"
    case "$tag" in
      S) die "$f is marked skip-worktree; clear the flag (git update-index --no-skip-worktree) first" ;;
      # [[:lower:]], not [a-z]: bash 3.2 ranges follow the locale's collation, where [a-z] holds H too.
      [[:lower:]]) die "$f is marked assume-unchanged; clear the flag (git update-index --no-assume-unchanged) first" ;;
    esac
  done
  : > "$state/index" && : > "$state/ita" || die "cannot write $state"
  g ls-files -s -z -- "${files[@]}" > "$state/ls-files" || die "git ls-files failed; nothing was changed"
  while IFS= read -r -d '' entry; do
    meta="${entry%%$'\t'*}"; path="${entry#*$'\t'}"
    case "$meta" in *" 0") ;; *) die "$path has an unresolved merge conflict" ;; esac
    case "$meta" in "100644 "*|"100755 "*) ;; *) die "$path has an index mode calibrate.sh does not restore (${meta%% *})" ;; esac
    sha="${meta#* }"; sha="${sha%% *}"
    if is_ita "$path" "$sha"; then printf '%s\n' "$path" >> "$state/ita" || die "cannot write $state/ita"
    else printf '%s\t%s\0' "$meta" "$path" >> "$state/index" || die "cannot write $state/index"; fi
  done < "$state/ls-files"
  : > "$state/copies.sha"
  for f in "${files[@]}"; do
    mkdir -p "$state/copies/$(dirname -- "$f")" && cp -p "$top/$f" "$state/copies/$f" || die "cannot save $f"
    h="$(vetdd_sha256 "$state/copies/$f")" || die "cannot fingerprint the saved copy of $f; nothing was changed"
    printf '%s %s\n' "$h" "$f" >> "$state/copies.sha" || die "cannot write $state/copies.sha"
  done
  : > "$state/saved" || die "cannot write $state/saved"  # from here on the working tree may change, so restore must write the copies back
}

# drop_pyc <path>: a .py file's bytecode caches (__pycache__/<stem>.*.pyc), which Python validates by whole
# seconds and size, so a stub and the original of equal size could otherwise be mistaken for each other.
drop_pyc() {
  case "$(printf '%s' "$1" | LC_ALL=C tr 'A-Z' 'a-z')" in *.py) ;; *) return 0 ;; esac
  local dir stem
  dir="$(dirname -- "$top/$1")"; stem="$(basename -- "$1")"; stem="${stem%.*}"
  # A __pycache__ that is a link points somewhere this script has not checked: leave it alone.
  [ -d "$dir/__pycache__" ] && [ ! -L "$dir/__pycache__" ] || return 0
  rm -f "$dir/__pycache__/$stem".*.pyc 2>/dev/null
  return 0
}

# Put every saved file and index entry back, then remove the state atomically. Returns non-zero,
# keeping the state, if anything cannot be verified.
restore() {
  [ -d "$state" ] || return 0
  local f d tmp h meta
  case "$(cat "$state/mode" 2>/dev/null)" in unfix|plant|stub|"") ;; *) warn "$state has an unknown mode; inspect it by hand"; return 1 ;; esac
  if [ ! -f "$state/files" ]; then
    [ ! -e "$state/mode" ] || { warn "$state is incomplete (no file list); inspect it by hand"; return 1; }
  elif [ -f "$state/saved" ]; then
    while IFS= read -r f; do
      case "/$f/" in //|*/../*|*/./*) warn "$state/files holds an unsafe path: $f"; return 1 ;; esac
      h="$(vetdd_sha256 "$state/copies/$f")" && grep -qxF "$h $f" "$state/copies.sha" \
        || { warn "the saved copy of $f changed or is missing; it is in $state/copies"; return 1; }
      # The parent must resolve inside the repository; write an exclusive temp file beside the target
      # and rename over it, so a symlink put in the target's place is replaced, never followed.
      mkdir -p "$top/$(dirname -- "$f")" 2>/dev/null
      d="$(cd "$top/$(dirname -- "$f")" 2>/dev/null && pwd -P)"
      case "$d/" in "$top"/*) ;; *) warn "the directory of $f no longer resolves inside the repository"; return 1 ;; esac
      case "/$(printf '%s' "${d#"$top"}" | tr 'A-Z' 'a-z')/" in */.git/*) warn "the directory of $f now resolves into .git"; return 1 ;; esac
      if [ "$keep_replaced" -eq 1 ] && [ -e "$top/$f" ] && ! cmp -s "$state/copies/$f" "$top/$f"; then
        mkdir -p "$replaced/$(dirname -- "$f")" && cp -p "$top/$f" "$replaced/$f" \
          || { warn "could not keep the current $f before replacing it"; return 1; }
      fi
      # touch the temp file, not the target: the rename is then the last step and follows no link.
      tmp="$(mktemp "$top/$f.XXXXXX")" && cp -p "$state/copies/$f" "$tmp" && touch "$tmp" && mv -f "$tmp" "$top/$f" \
        && [ ! -L "$top/$f" ] && cmp -s "$state/copies/$f" "$top/$f" \
        || { rm -f "$tmp"; warn "could not put back $f; the copy is in $state/copies"; return 1; }
      drop_pyc "$f"
    done < "$state/files"
  fi
  if [ -f "$state/tmps" ]; then
    # Temp files a stub write was interrupted on: only paths inside the repository, never a directory.
    while IFS= read -r f; do
      case "$f" in "$top"/*) ;; *) continue ;; esac
      case "/$f/" in */../*|*/./*) continue ;; esac
      [ ! -d "$f" ] && rm -f -- "$f"
    done < "$state/tmps"
  fi
  if [ -f "$state/saved" ] && [ -f "$state/files" ]; then
    local rec path mode sha restored=$'\n'
    while IFS= read -r -d '' rec; do
      meta="${rec%%$'\t'*}"; path="${rec#*$'\t'}"
      mode="${meta%% *}"; sha="${meta#* }"; sha="${sha%% *}"
      case "$mode" in 100644|100755) ;; *) warn "$state/index holds an unexpected mode for $path"; return 1 ;; esac
      g update-index --add --cacheinfo "$mode,$sha,$path" || { warn "could not put back the index entry of $path"; return 1; }
      restored="$restored$path"$'\n'
    done < "$state/index"
    while IFS= read -r f; do
      case "$restored" in *$'\n'"$f"$'\n'*) continue ;; esac
      g rm -q --cached --ignore-unmatch -- "$f" >/dev/null || { warn "could not drop the index entry of $f"; return 1; }
      if grep -qxF -- "$f" "$state/ita"; then
        g add --intent-to-add -- "$f" || { warn "could not put back the intent-to-add entry of $f"; return 1; }
      fi
    done < "$state/files"
  fi
  [ ! -d "$replaced" ] || warn "kept the replaced content in $replaced"
  mv "$state" "$state.done.$$" 2>/dev/null && rm -rf "$state.done.$$" || { warn "could not remove $state"; return 1; }
}

# take_lock [planted|restore]: claim the working tree's lock or die naming the run that holds it. The
# link is made in one step (ln -s fails when the name exists), so its owner is never half written: <pid>:<slice>
# while a run goes, plant:<slice> from plant to planted (the agent plants with no process running, and
# no other slice may save or change the tree meanwhile). The slice's own planted takes over its plant
# hold; its restore takes over that or a lock its killed run left. Liveness is kill -0, so the pid
# namespace must be the one the lock was made in (a git dir shared with a container is not covered).
take_lock() {
  local how="${1:-}" owner opid oslice
  mkdir -p "$(dirname -- "$lock")" || die "cannot create $(dirname -- "$lock")"
  [ -L "$lock" ] || [ ! -e "$lock" ] || die "$lock is not a lock calibrate.sh made; inspect it and remove it by hand"
  trap 'release_lock' EXIT
  if ln -s "$$:$slice" "$lock" 2>/dev/null; then have_lock=1; return 0; fi
  owner="$(readlink "$lock" 2>/dev/null)"; opid="${owner%%:*}"; oslice="${owner#*:}"
  case "$opid" in plant) ;; ''|0*|*[!0-9]*) opid="" ;; esac
  if [ -z "$opid" ] || ! vetdd_is_slice_id "$oslice"; then
    die "the calibration lock $lock is unreadable; if no calibrate.sh is running in this working tree, remove it (rm $lock) and run again"
  fi
  if [ "$opid" = plant ]; then
    if [ -n "$how" ] && [ "$oslice" = "$slice" ]; then take_over "$owner"; return 0; fi
    die "slice $oslice has a mutation planted in this working tree, waiting for its run; run calibrate.sh planted $oslice (or calibrate.sh restore $oslice) first"
  fi
  if kill -0 "$opid" 2>/dev/null; then
    die "another calibration (slice $oslice, pid $opid) is running in this working tree; wait for it to end. If pid $opid is not calibrate.sh (check with: ps -p $opid), that run was killed and its pid reused: remove $lock and run: calibrate.sh restore $oslice"
  fi
  if [ "$oslice" = "$slice" ]; then
    if [ "$how" = restore ]; then take_over "$owner"; return 0; fi
    # A planted run killed during its checks, before it claimed the run: nothing changed yet. A planted
    # run or a restore that got further made run.lock, so the tree may be half put back.
    if [ "$how" = planted ] && [ ! -d "$state/run.lock" ]; then take_over "$owner"; return 0; fi
  fi
  die "a calibration of slice $oslice (pid $opid) was interrupted in this working tree and its files may still be parked; run: calibrate.sh restore $oslice"
}
# take_over <owner>: replace the lock read as <owner> with this run's. A guard link puts two takeovers
# one after the other, and the owner is read again under it, so neither replaces a lock the other made;
# the new owner goes in with one rename, so the lock never goes missing and no other run can claim it.
take_over() {
  ln -s "$$:$slice" "$lock.takeover" 2>/dev/null \
    || die "another calibrate.sh is taking over the lock $lock; run again (if none is running, remove $lock.takeover)"
  if [ "$(readlink "$lock" 2>/dev/null)" = "$1" ] && ln -s "$$:$slice" "$lock.new.$$" 2>/dev/null \
     && mv -f "$lock.new.$$" "$lock"; then
    have_lock=1; took_over=1; rm -f "$lock.takeover"; return 0
  fi
  rm -f "$lock.new.$$" "$lock.takeover"
  die "could not take over the lock $lock (another run claimed it); run again"
}
# release_lock: remove this run's lock, or, while hold=plant, hand it back to the plant hold (a
# planted run that stops before its oracle runs leaves the mutation in place). The new owner is put
# in place with one rename, so the lock never goes missing on the way; when that fails the lock stays
# under this (soon dead) pid, which this slice's planted or restore takes over, and it returns 1.
hold=""
release_lock() {
  [ "$have_lock" -eq 1 ] || return 0
  have_lock=0
  if [ "$hold" = plant ]; then
    ln -s "plant:$slice" "$lock.new.$$" 2>/dev/null && mv -f "$lock.new.$$" "$lock" && return 0
    rm -f "$lock.new.$$"
    warn "could not hand the lock $lock to the plant hold; it stays under pid $$, which calibrate.sh planted $slice or restore $slice takes over"
    return 1
  fi
  rm -f "$lock" || warn "could not remove the lock $lock; remove it by hand"
}
# on_exit: put the files back, then release the lock. When they cannot be put back, the lock stays for
# this slice's restore, so no other slice runs on a tree that still holds a parked fix.
on_exit() { restore || { have_lock=0; exit 3; }; hold=""; release_lock; }

new_state() {
  take_lock
  mkdir -p "$(dirname -- "$state")" || die "cannot create $(dirname -- "$state")"
  # mkdir without -p succeeds for exactly one caller, so it doubles as the lock for this slice.
  mkdir "$state" 2>/dev/null || die "a calibration for $slice is running or was interrupted; run: calibrate.sh restore $slice"
  trap 'on_exit' EXIT
  trap 'exit 130' INT TERM
  echo "calibrate.sh: saved state for $slice in $state"
  echo $$ > "$state/pid" && printf '%s\n' "${files[@]}" > "$state/files" || die "cannot write $state"
}

# stub_text <path>: the stub for the file's extension on standard output; non-zero when it has none.
# A .cjs or .cts is always CommonJS and a .mjs always an ES module. A .js is an ES module when the nearest
# package.json says "type": "module"; otherwise the stub is valid either way (an empty module in CommonJS,
# a module with no exports in ESM), so a stub never fails on its own syntax.
nearest_package_type() {
  local d="$top/$(dirname -- "$1")"
  while :; do
    if [ -f "$d/package.json" ]; then jq -r '.type // ""' "$d/package.json" 2>/dev/null; return 0; fi
    [ "$d" != "$top" ] && [ "$d" != / ] || break
    d="$(dirname -- "$d")"
  done
  return 0
}
# The texts are lib/stub.sh's, which check-evidence rule 10b compares the audit run's record with.
stub_text() {
  case "$(printf '%s' "$1" | LC_ALL=C tr 'A-Z' 'a-z')" in
    *.cjs|*.cts) vetdd_stub_text cjs ;;
    *.js)
      if [ "$(nearest_package_type "$1")" = module ]; then vetdd_stub_text esm
      else vetdd_stub_text guarded; fi ;;
    *.ts|*.tsx|*.jsx)
      if [ "$(nearest_package_type "$1")" = commonjs ]; then vetdd_stub_text guarded
      else vetdd_stub_text esm; fi ;;
    *.mjs|*.mts) vetdd_stub_text esm ;;
    *.py) vetdd_stub_text py ;;
    *) return 1 ;;
  esac
}
# mode_of <path>: permission bits in octal (GNU stat first: BSD stat has no -c, and GNU stat -f prints file system data).
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
# write_stub <path>: a new file in the place of the saved one (the temp file made beside it takes the
# old mode), so a hard link never keeps the stub and a symlink put there is replaced, not followed.
write_stub() {
  local f="$1" tmp
  # Write the stub before taking over the old mode: a read-only original would make the temp file unwritable.
  # The temp file is listed in the state before anything can interrupt the write; restore removes it.
  tmp="$(mktemp "$top/$f.XXXXXX")" && printf '%s\n' "$tmp" >> "$state/tmps" \
    && stub_text "$f" > "$tmp" && chmod "$(mode_of "$top/$f")" "$tmp" \
    && mv -f "$tmp" "$top/$f" && drop_pyc "$f" || { rm -f "$tmp"; return 1; }
}

# planted_patch: write $state/planted.patch, the diff from the originals plant saved to the files as
# planted now (content and executable bit), with repository paths (a/ and b/), as git would show it:
# each side is hashed with its path's attributes into a throwaway index of its own, and the two trees
# are compared. Only the saved files that changed are in it, and only those the evidence's tree holds:
# a file git ignores (or one under .vetdd/) is left out, named on stderr, as evidence.sh's tree hash
# leaves it out, and the modes are taken as that tree takes them. Returns 1 when it cannot be made, 2
# when nothing of the plant shows in that tree.
planted_patch() {
  local f side src mode h t0 t1 rc trustx=1
  # With core.fileMode false the evidence's tree takes every file as 100644 (git add into an empty index).
  [ "$(g config --bool core.fileMode 2>/dev/null)" != false ] || trustx=0
  rm -f "$state/planted.patch" "$state/planted.0" "$state/planted.1"
  while IFS= read -r f; do
    case "$f" in .vetdd/*) warn "$f is under .vetdd/, which the evidence's tree leaves out: not in the planted record"; continue ;; esac
    # Not through g: check-ignore refuses GIT_LITERAL_PATHSPECS; ./ keeps a leading : from reading as magic.
    rc=0; GIT_LITERAL_PATHSPECS=0 git -C "$top" check-ignore -q --no-index -- "./$f" || rc=$?
    case "$rc" in
      0) warn "$f is ignored by git, which the evidence's tree leaves out: not in the planted record"; continue ;;
      1) ;;
      *) return 1 ;;
    esac
    for side in 0 1; do
      if [ "$side" = 0 ]; then src="$state/copies/$f"; else src="$top/$f"; fi
      if [ "$trustx" -eq 1 ] && [ -x "$src" ]; then mode=100755; else mode=100644; fi
      h="$(g hash-object -w --path="$f" -- "$src")" && [ -n "$h" ] || return 1
      GIT_INDEX_FILE="$state/planted.$side" g update-index --add --cacheinfo "$mode,$h,$f" || return 1
    done
  done < "$state/files"
  [ -f "$state/planted.0" ] || return 2
  t0="$(GIT_INDEX_FILE="$state/planted.0" g write-tree)" && t1="$(GIT_INDEX_FILE="$state/planted.1" g write-tree)" || return 1
  rm -f "$state/planted.0" "$state/planted.1"
  g diff-tree -r -p --binary --full-index --no-renames --no-ext-diff --no-textconv --no-color \
    --src-prefix=a/ --dst-prefix=b/ "$t0" "$t1" > "$state/planted.patch" || return 1
  [ -s "$state/planted.patch" ] || return 2
}

audit=""  # undefined-imports while a stub run is going
planted=0  # 1 while a planted run is going: its patch goes to evidence.sh with --planted
run_oracle() {
  local meta="$top/.vetdd/evidence/$slice/meta.json" last rc outcome audit_opt=()
  # Python reads and writes bytecode only in an empty directory of its own while the stub is in place:
  # no cache of the original can be mistaken for the stub, and none of the stub outlives it (the state
  # directory goes with the run). PYTHONPYCACHEPREFIX redirects both, wherever the caller had put it.
  [ "$planted" -eq 0 ] || audit_opt=(--planted "$state/planted.patch")
  if [ -n "$audit" ]; then
    audit_opt=(--audit "$audit")
    mkdir -p "$state/pycache" || { warn "cannot create $state/pycache"; return 1; }
    export PYTHONPYCACHEPREFIX="$state/pycache" PYTHONDONTWRITEBYTECODE=1
  fi
  last="$(jq '[.runs[].seq] | max // 0' "$meta" 2>/dev/null || echo 0)"
  [ "${VETDD_TEST_HOOKS:-}" != 1 ] || export VETDD_CALIBRATE_PID=$$
  "$here/evidence.sh" "$slice" calibration ${pass[@]+"${pass[@]}"} ${audit_opt[@]+"${audit_opt[@]}"} -- "${argv[@]}"; rc=$?
  # Only a run this call added counts, and only if evidence.sh itself succeeded.
  outcome="$(jq -r --argjson last "${last:-0}" \
    '[.runs[] | select(.seq > $last and .kind == "calibration")] | last | .outcome // empty' "$meta" 2>/dev/null)"
  if [ "$rc" -ne 0 ] || [ -z "$outcome" ]; then
    warn "no new calibration run was recorded (evidence.sh exit $rc)"
    return 1
  fi
  if [ -n "$audit" ]; then
    if [ "$outcome" = target_failure ]; then
      echo "calibrate.sh: the oracle went red with every product file stubbed; read the log: the red must be the test's own assertion or a TypeError on an undefined export, not an import or syntax error"
      return 0
    fi
    if [ "$outcome" = pass ]; then
      warn "the oracle still passed with every named product file stubbed (all exports undefined): the test is vacuous, it observes nothing; make it call or check the product code, then run stub again"
    else
      warn "the stubbed run ended $outcome, not target_failure, so the audit proves nothing; read the log and run it again"
    fi
    return 1
  fi
  [ "$outcome" = target_failure ] && return 0
  warn "the calibration did not end target_failure (got $outcome); the oracle does not see the defect"
  return 1
}

finish() {
  local rc="$1"
  trap '' INT TERM  # restoring must not be cut short
  trap - EXIT
  restore || exit 3  # the lock stays for this slice's restore
  hold=""; release_lock
  exit "$rc"
}

case "$cmd" in
  unfix)
    parse "$@"; require_cmd; require_oracle; require_files
    new_files=()
    for f in "${files[@]}"; do
      if ! g ls-files --error-unmatch -- "$f" >/dev/null 2>&1; then
        # Not through g: check-ignore refuses GIT_LITERAL_PATHSPECS (exit 128). It takes paths, not
        # patterns, so a glob character is a name anyway; ./ keeps a leading : from reading as magic.
        rc=0; GIT_LITERAL_PATHSPECS=0 git -C "$top" check-ignore -q -- "./$f" || rc=$?
        case "$rc" in
          0) die "$f is ignored by git and cannot be parked; unignore it or leave it out" ;;
          1) ;;
          *) die "git check-ignore failed on $f (exit $rc); nothing was changed" ;;
        esac
        new_files+=("$f")
      fi
    done
    new_state
    save_originals
    echo unfix > "$state/mode"
    for f in ${new_files[@]+"${new_files[@]}"}; do
      g add --intent-to-add -- "$f" || die "could not mark $f with intent-to-add"
    done
    fix_diff "${files[@]}" > "$state/fix.patch" || die "git diff failed"
    [ -s "$state/fix.patch" ] || die "nothing to unfix: the files hold no change against HEAD (the fix may be in other files than --file names; when the fix is already committed, take the red with calibrate.sh plant and planted: modes/test.md)"
    g apply -R --whitespace=nowarn --binary "$state/fix.patch" || die "could not take the fix out; nothing was changed"
    run_oracle; finish $?
    ;;
  plant)
    parse "$@"; require_oracle; require_files
    # The planted record names each file (evidence.sh refuses a control character there): refuse it now,
    # before anything is saved, not after the mutation is planted.
    for f in "${files[@]}"; do
      vetdd_inside_repo "$top" "$f" || die "$f: a file name with a control character (a tab, say) cannot be planted; rename it"
    done
    [ "$have_cmd" -eq 0 ] || die "plant takes no command; plant the mutation, then run planted"
    new_state
    save_originals
    oracle_prints > "$state/oracle"
    others > "$state/others"
    # Marks lists made under LC_ALL=C: a plant saved before #50 sorted them under the locale.
    echo C > "$state/lists-locale" || die "cannot write $state"
    ! unreadable "$state/oracle" "$state/others" || die "a file could not be fingerprinted; nothing was changed"
    echo plant > "$state/mode" && rm -f "$state/pid" || die "cannot write $state"
    trap - EXIT
    hold=plant; release_lock || exit 3  # the tree stays held for this slice's planted (or restore)
    echo "calibrate.sh: plant the mutation in the saved files now, then run: calibrate.sh planted $slice --oracle-file ... -- <command>"
    ;;
  planted)
    parse "$@"; require_cmd; require_oracle
    [ ${#files[@]} -eq 0 ] || die "planted takes no --file; the saved set comes from plant"
    [ "$(cat "$state/mode" 2>/dev/null)" = plant ] || die "no planted state for $slice; run calibrate.sh plant first"
    # The lock first, so another slice's run cannot change the tree under the checks below; a refusal
    # from here until the oracle runs hands the tree back to the plant hold.
    hold=plant; take_lock planted  # hold first: a signal right after the claim hands it back, never drops it
    [ "$(cat "$state/lists-locale" 2>/dev/null)" = C ] \
      || die "the plant of $slice was saved by an older calibrate.sh, whose lists of files depend on the locale; run calibrate.sh restore $slice, then plant again"
    now_oracle="$(oracle_prints)"; now_others="$(others)"
    ! printf '%s\n%s\n' "$now_oracle" "$now_others" | grep -q '^!' || die "a file could not be fingerprinted"
    [ "$now_oracle" = "$(cat "$state/oracle")" ] \
      || die "the oracle changed since plant, or a different oracle was named; the mutation must be in product files only"
    [ "$now_others" = "$(cat "$state/others")" ] \
      || die "files outside the saved --file set changed since plant; plant the mutation in the saved files only"
    changed=0
    while IFS= read -r f; do
      [ ! -L "$top/$f" ] && [ -f "$top/$f" ] \
        || die "$f is no longer a regular file (a symlink or removed); run: calibrate.sh restore $slice"
      cmp -s "$state/copies/$f" "$top/$f" || changed=1
      if [ -x "$state/copies/$f" ]; then [ -x "$top/$f" ] || changed=1; else [ ! -x "$top/$f" ] || changed=1; fi
    done < "$state/files"
    [ "$changed" -eq 1 ] || die "no mutation was planted in the saved files"
    # What was planted goes on the record (planted: {patch, sha256, files}), so the judge and
    # mutate-ranges.sh can tell this red from the original defect's.
    rc=0; planted_patch || rc=$?
    case "$rc" in
      0) planted=1 ;;
      2) warn "nothing planted shows in the tree the evidence records (only files git ignores or under .vetdd/ changed, or git's conversion of the files, line endings or a filter or core.fileMode false, takes the change out): the run gets no planted record" ;;
      *) die "could not make the patch of what was planted" ;;
    esac
    # mkdir succeeds for exactly one caller, so two planted runs of one slice cannot both start.
    mkdir "$state/run.lock" 2>/dev/null || die "another planted run of $slice is running or was interrupted; run: calibrate.sh restore $slice"
    echo $$ > "$state/pid" || die "cannot claim $state"
    echo "calibrate.sh: saved state for $slice in $state"
    trap 'on_exit' EXIT
    trap 'exit 130' INT TERM
    run_oracle; finish $?
    ;;
  stub)
    parse "$@"; require_cmd; require_oracle; require_files
    [ "$have_report" -eq 0 ] || die "stub takes no --test-report: the audit stubs the product, so its counts say nothing about the slice's tests"
    # Every extension is checked before anything is parked: a file with no stub changes nothing.
    for f in "${files[@]}"; do
      stub_text "$f" >/dev/null || die "$f has no stub for its extension (.ts .tsx .js .jsx .mjs .cjs .mts .cts, .py); nothing was changed"
      # The audit run records each stubbed file (evidence.sh refuses a control character there): refuse it now.
      vetdd_inside_repo "$top" "$f" || die "$f: a file name with a control character (a tab, say) cannot be stubbed; rename it"
    done
    new_state
    save_originals
    echo stub > "$state/mode"
    for f in "${files[@]}"; do
      write_stub "$f" || die "could not write the stub over $f; the original is put back when this script exits"
    done
    audit=undefined-imports
    run_oracle; finish $?
    ;;
  restore)
    pid="$(cat "$state/pid" 2>/dev/null)"
    if [ -n "$pid" ] && [ "$pid" != "$$" ] && kill -0 "$pid" 2>/dev/null; then
      # The pid may have been reused after a killed run: never ask to stop a process this script did not check.
      die "the calibration that owns $slice is still running (pid $pid); wait for it to end. If pid $pid is not calibrate.sh (check with: ps -p $pid), that run was killed and its pid reused: remove $state/pid and run restore again"
    fi
    take_lock restore
    trap '' INT TERM  # restoring must not be cut short (an exit would release the lock mid-way)
    if [ ! -d "$state" ]; then
      [ "$took_over" -eq 1 ] || die "nothing saved for $slice"
      release_lock
      echo "calibrate.sh: nothing saved for $slice; removed the lock its interrupted run left"
      exit 0
    fi
    # Marks a restore under way: if it stops half way, planted refuses to run on the half-restored tree.
    mkdir -p "$state/run.lock" || die "cannot write $state"
    keep_replaced=1
    restore || { have_lock=0; exit 3; }
    release_lock
    echo "calibrate.sh: restored $slice"
    ;;
  *) die "unknown command: $cmd (unfix, plant, planted, stub, restore)" ;;
esac
