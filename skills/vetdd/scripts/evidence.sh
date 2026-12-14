#!/usr/bin/env bash
# Record one oracle run as evidence for a slice.
# Usage: evidence.sh <slice-id> <kind> [--outcome <o>] [--infra-exit <code>]... [--seam <s>]
#                    [--oracle-version <v>] [--oracle-file <path>]... [--test-report jest-json:<path>]
#                    [--audit undefined-imports | --audit mutation --mutation-report stryker-json:<path>]
#                    -- <command...>
#        (--planted <patch> is calibrate.sh planted's own; see below)
#        evidence.sh <slice-id> integrated --rerun [--test-report jest-json:<path>]
#          runs the unit's command the swarm parent gave `worktree.sh add <slice> -- <command>`
#          (recorded in the git directory at $GIT_COMMON_DIR/vetdd-swarm/<slice>.cmd, outside any
#          working tree, never read from a worker's evidence), from the repository root; it prints the command, and needs --test-report when
#          an accepted after run of the slice recorded a test report (rule 9b compares them)
# kind: calibration | before | after | integrated
# outcome: pass | target_failure | infrastructure_error | inconclusive
#   default: exit 0 -> pass, 126/127 (not runnable) -> infrastructure_error, else target_failure
#   --infra-exit <code> declares another exit code that means "could not observe" (for example a
#   verify script's exit 2), so it is recorded as infrastructure_error and never counts as red
# --test-report: the runner's JSON report at <path> (under .vetdd/reports/) is deleted before
#   the run and read after it; its counts go on the run as `tests`. It never changes the outcome.
# --outcome: when it differs from what the exit code says (with the --infra-exit codes), the run also
#   records outcome_forced: true and infra_exits: [the codes declared with --infra-exit], so check-evidence
#   never counts a forced red (rule 8, rule 10b) and fails a forced green (rule 3) without guessing from
#   the exit code. A run without outcome_forced ended as its exit code says.
# --audit undefined-imports: an internal option of `calibrate.sh stub` (calibration runs only): the run
#   is recorded with audit: {"kind": "undefined-imports", "files": [{path, sha256}]}, meaning every product
#   file the oracle imports was replaced by a stub whose exports are all undefined for this run; files are
#   the stubbed files (repository paths) with the sha256 each had when the command started, which
#   check-evidence rule 10b compares with the stubs calibrate.sh writes. It is taken only while that
#   slice's stub run is going (its state in stub mode, its pid file naming the process that runs
#   evidence.sh), as --planted is: a tripwire, not a boundary. check-evidence rule 10 reads the mark, and a
#   marked run is never counted as a red (the product was stubbed, not defective). It is validated before
#   the command runs.
# --audit mutation --mutation-report stryker-json:<path> (calibration runs only, always together): the
#   command is a mutation testing run (StrykerJS with the json reporter, mutating the lines the slice
#   changed). The report at <path> (under .vetdd/reports/, the --test-report rules) is deleted before
#   the run and read after it; the run gets audit: {"kind": "mutation", "report": {...}} with the
#   counts by mutant status, the sha256 of each mutated file's source, and a copy of the report in
#   runs/<seq>-mutation.json (normalized: config.mutate, config.testRunner, config.command when the
#   command runner ran,
#   and each file's source and mutants). A marked
#   run is never a red. It never changes the outcome. A report that is not usable is recorded invalid,
#   with a warning that says why (lib/mutation-report.sh: a report over 64 MiB, one with another hard
#   link, a runner that is not one of Stryker's, a --mutate entry that is not <file>:<first>-<last>, ...).
# --planted <patch>: an internal option of `calibrate.sh planted` (calibration runs only, not with
#   --audit): the patch must be <git dir>/vetdd-calib/<slice>/planted.patch while that slice's planted
#   run is going (its state in plant mode, the run claimed, and its pid file naming the process that
#   runs evidence.sh), so no other caller sets it by accident: a tripwire, not a boundary (anyone who
#   can write the git dir or meta.json can forge either). The patch
#   (what was planted: the diff from the saved originals to the planted files) is copied to
#   runs/<seq>-planted.patch before the command runs, and the run gets planted: {patch, sha256, files},
#   the copy's path in the slice directory, its sha256, and the repository paths the patch changes
#   (check-evidence rule 12 checks the copy). It is validated before the command runs.
# One writer of a slice's meta.json at a time: the run holds the slice's lock in the git dir
# (<git dir>/vetdd-lock/<slice>, lib/meta.sh, so the git dir must be writable) from its first read to its
# last write, the command included; a slice another script is recording is refused (exit 2).
# A slice marked abandoned (.vetdd/evidence/<slice>/abandoned, lib/common.sh) is refused (exit 2).
# The log and the run entry are always written. Exit 1 when the run violates its kind
# (before must be target_failure; after/integrated must be pass), 2 on usage errors.
set -u

die() { printf 'evidence.sh: %s\n' "$1" >&2; exit 2; }

unset CDPATH  # `cd dir` must never resolve through CDPATH or print a path
. "${BASH_SOURCE[0]%/*}/lib/common.sh"
vetdd_require_jq evidence.sh
. "${BASH_SOURCE[0]%/*}/lib/tree-hash.sh"
. "${BASH_SOURCE[0]%/*}/lib/test-report.sh"
. "${BASH_SOURCE[0]%/*}/lib/mutation-report.sh"
. "${BASH_SOURCE[0]%/*}/lib/meta.sh"
. "${BASH_SOURCE[0]%/*}/lib/stub.sh"

[ $# -ge 2 ] || die "usage: evidence.sh <slice-id> <kind> [options] -- <command...>"
slice="$1"; kind="$2"; shift 2
vetdd_is_slice_id "$slice" || die "invalid slice id '$slice' (letters, digits, . _ -; starting with a letter or digit)"
case "$kind" in
  calibration|before|after|integrated) ;;
  *) die "invalid kind '$kind' (calibration|before|after|integrated)" ;;
esac

outcome_opt=""; seam_opt=""; seam_set=0; version_opt=""; version_set=0; infra_exits=" 126 127 "; declared_exits=""
oracle_files=(); report_opt=""; audit_opt=""; mreport_opt=""; mreport_set=0; rerun=0; planted_opt=""; planted_set=0
while [ $# -gt 0 ]; do
  case "$1" in
    --outcome) [ $# -ge 2 ] || die "--outcome needs a value"; outcome_opt="$2"; shift 2 ;;
    --infra-exit) [ $# -ge 2 ] || die "--infra-exit needs an exit code"
      case "$2" in [1-9]|[1-9][0-9]|1[0-9][0-9]|2[0-4][0-9]|25[0-5]) ;; *) die "--infra-exit takes an exit code from 1 to 255, got '$2'" ;; esac
      infra_exits="$infra_exits$2 "; declared_exits="$declared_exits $2"; shift 2 ;;
    --seam) [ $# -ge 2 ] || die "--seam needs a value"; seam_opt="$2"; seam_set=1; shift 2 ;;
    --oracle-version) [ $# -ge 2 ] || die "--oracle-version needs a value"
      # The version is printed by check-evidence: letters, digits, . _ - only.
      vetdd_is_slice_id "$2" || die "--oracle-version takes letters, digits, and . _ - (got an unsupported value)"
      version_opt="$2"; version_set=1; shift 2 ;;
    --oracle-file) [ $# -ge 2 ] || die "--oracle-file needs a value"; oracle_files+=("$2"); shift 2 ;;
    --test-report) [ $# -ge 2 ] || die "--test-report needs jest-json:<path>"
      case "$2" in jest-json:?*) report_opt="${2#jest-json:}" ;; *) die "--test-report takes jest-json:<path>" ;; esac
      shift 2 ;;
    --audit) [ $# -ge 2 ] || die "--audit needs undefined-imports or mutation"
      case "$2" in undefined-imports|mutation) audit_opt="$2" ;; *) die "--audit takes undefined-imports or mutation" ;; esac
      shift 2 ;;
    --mutation-report) [ $# -ge 2 ] || die "--mutation-report needs stryker-json:<path>"
      case "$2" in stryker-json:?*) mreport_opt="${2#stryker-json:}"; mreport_set=1 ;; *) die "--mutation-report takes stryker-json:<path>" ;; esac
      shift 2 ;;
    --planted) [ $# -ge 2 ] || die "--planted needs the patch calibrate.sh planted made (an internal option of calibrate.sh)"
      planted_opt="$2"; planted_set=1; shift 2 ;;
    --rerun) rerun=1; shift ;;
    --) shift; break ;;
    *) die "unexpected argument '$1' (put the command after --)$(vetdd_split_hint "$1")" ;;
  esac
done
if [ "$rerun" -eq 1 ]; then
  [ $# -eq 0 ] || die "--rerun takes no command: it runs the slice's recorded one"
  [ "$kind" = integrated ] || die "--rerun goes with an integrated run only"
else
  [ $# -ge 1 ] || die "no command given after --"
fi
[ -z "$audit_opt" ] || [ "$kind" = calibration ] || die "--audit goes with a calibration run only"
if [ "$audit_opt" = mutation ]; then
  [ "$mreport_set" -eq 1 ] || die "--audit mutation needs --mutation-report stryker-json:<path>"
elif [ "$mreport_set" -eq 1 ]; then
  die "--mutation-report goes with --audit mutation only"
fi
if [ "$planted_set" -eq 1 ]; then
  [ "$kind" = calibration ] || die "--planted goes with a calibration run only (it is calibrate.sh planted's)"
  [ -z "$audit_opt" ] || die "--planted does not go with --audit"
fi
case "$outcome_opt" in
  ""|pass|target_failure|infrastructure_error|inconclusive) ;;
  *) die "invalid outcome '$outcome_opt' (pass|target_failure|infrastructure_error|inconclusive)" ;;
esac

root="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not inside a git repository"
root="$(cd "$root" && pwd -P)"
# A slice marked abandoned (by an older vetdd, lib/common.sh) takes no more runs: its redesign has its own id.
! vetdd_abandoned "$root" "$slice" \
  || die "slice $slice is abandoned (.vetdd/evidence/$slice/abandoned): an older vetdd wrote that mark, and nothing writes it now; record its redesign under a new slice id, or remove the mark to record more runs of it (the slice is then checked under every rule again; modes/test.md, \"Abandoned slices\")"
prefix="$(git rev-parse --show-prefix)"
cwd_rel="${prefix%/}"; [ -n "$cwd_rel" ] || cwd_rel="."

if [ "$rerun" -eq 1 ]; then
  gcommon="$(cd "$root" && cd "$(git rev-parse --git-common-dir)" && pwd -P)" || die "--rerun: cannot find the git directory"
  rfile="$gcommon/vetdd-swarm/$slice.cmd"
  [ -f "$rfile" ] && [ ! -L "$rfile" ] \
    || die "--rerun: no command recorded for slice $slice; the swarm parent records it with worktree.sh add $slice -- <command>"
  [ "$cwd_rel" = "." ] || die "--rerun runs from the repository root, not from $cwd_rel"
  rcmd=()
  while IFS= read -r -d '' a; do rcmd+=("$a"); done < "$rfile"
  [ ${#rcmd[@]} -gt 0 ] || die "--rerun: the command recorded for slice $slice is empty"
  rmeta="$root/.vetdd/evidence/$slice/meta.json"
  if [ -z "$report_opt" ] && [ -f "$rmeta" ] \
     && jq -e '[.runs[]? | select(.accepted != false and .kind == "after" and has("tests"))] | length > 0' "$rmeta" >/dev/null 2>&1; then
    die "--rerun: the slice's after run recorded a test report; pass --test-report jest-json:<its report path> too (rule 9b compares them)"
  fi
  { printf 'evidence.sh: --rerun runs:'; printf ' %q' "${rcmd[@]}"; printf '\n'; } | vetdd_printable >&2
  set -- "${rcmd[@]}"
fi

# Resolve oracle files to repo-relative paths before running anything.
rel_files=()
for f in ${oracle_files[@]+"${oracle_files[@]}"}; do
  case "$f" in -*) f="./$f" ;; esac  # dirname would read it as an option
  [ -f "$f" ] || die "oracle file not found: $f$(vetdd_split_hint "$f")"
  fdir="$(cd "$(dirname "$f")" && pwd -P)"
  # The on-disk spelling: an oracle is identified by its paths (check-evidence rule 8).
  abs="$fdir/$(vetdd_disk_name "$fdir" "$f")"
  case "$abs" in
    "$root"/*) rel="$(vetdd_disk_path "$root" "${abs#"$root"/}")" ;;
    *) die "oracle file is a symbolic link or outside the repository: $f" ;;
  esac
  vetdd_inside_repo "$root" "$rel" || die "oracle file is a symbolic link or outside the repository: $f"
  rel_files+=("$rel")
done
# One entry per file: a file named twice (test.sh and ./test.sh) is still one oracle file.
if [ ${#rel_files[@]} -gt 1 ]; then
  deduped=()
  while IFS= read -r f; do deduped+=("$f"); done < <(printf '%s\n' "${rel_files[@]}" | awk '!seen[$0]++')
  rel_files=("${deduped[@]}")
fi

report_rel=""
if [ -n "$report_opt" ]; then
  report_rel="$(vetdd_report_rel "$root" "$report_opt")" \
    || die "--test-report path is not a usable path inside the repository (a symbolic link, outside, through a file, or unreadable): $report_opt"
  vetdd_report_allowed "$root" "$report_rel" \
    || die "--test-report path must be an untracked file under .vetdd/reports/ (resolved to $report_rel)"
fi
mreport_rel=""
if [ -n "$mreport_opt" ]; then
  mreport_rel="$(vetdd_report_rel "$root" "$mreport_opt")" \
    || die "--mutation-report path is not a usable path inside the repository (a symbolic link, outside, through a file, or unreadable): $mreport_opt"
  vetdd_report_allowed "$root" "$mreport_rel" \
    || die "--mutation-report path must be an untracked file under .vetdd/reports/ (resolved to $mreport_rel)"
  # Compared ignoring letter case: on a case-insensitive file system M.json and m.json are one file.
  [ "$(printf '%s' "$mreport_rel" | LC_ALL=C tr 'A-Z' 'a-z')" != "$(printf '%s' "$report_rel" | LC_ALL=C tr 'A-Z' 'a-z')" ] \
    || die "--mutation-report and --test-report must be different files (compared ignoring letter case)"
fi
# planted_files <patch>: the repository paths the patch changes, as a JSON array, as git reads it.
# Returns 1 when git cannot read it, 2 when it names no file or one with a control character.
planted_files() {
  local out
  out="$(git -C "$root" -c apply.whitespace=nowarn apply --numstat -z -- "$1" 2>/dev/null \
    | jq -cRs 'split("\u0000") | .[:-1] | map(sub("^[^\t]*\t[^\t]*\t"; ""))
      | if length > 0 and all(.[]; length > 0 and (explode | all(. > 31 and (. < 127 or . > 159)))) then . else error("names") end' 2>/dev/null
    st=("${PIPESTATUS[@]}"); [ "${st[0]}" -eq 0 ] || exit 1; [ "${st[1]}" -eq 0 ] || exit 2)" || return $?
  printf '%s\n' "$out"
}
# --planted: only the patch of this slice's planted run that is going now (calibrate.sh planted holds
# its state in plant mode and has claimed the run), read as git reads it, naming repository paths.
planted_files_json=""
if [ "$planted_set" -eq 1 ]; then
  pnot="--planted takes only the patch calibrate.sh planted makes for slice $slice while its run is going"
  gdir="$(git rev-parse --absolute-git-dir 2>/dev/null)" && [ -n "$gdir" ] || die "$pnot (cannot locate the git dir)"
  pstate="$(cd "$gdir/vetdd-calib/$slice" 2>/dev/null && pwd -P)" || die "$pnot"
  case "$planted_opt" in */*) pdir="${planted_opt%/*}" ;; *) pdir=. ;; esac
  pdir="$(cd "${pdir:-/}" 2>/dev/null && pwd -P)" || die "$pnot"
  [ "$pdir" = "$pstate" ] && [ "${planted_opt##*/}" = planted.patch ] || die "$pnot"
  [ "$(cat "$pstate/mode" 2>/dev/null)" = plant ] && [ -d "$pstate/run.lock" ] && [ ! -L "$pstate/run.lock" ] || die "$pnot"
  # calibrate.sh planted writes its pid there and runs this script itself.
  [ "$(cat "$pstate/pid" 2>/dev/null)" = "$PPID" ] || die "$pnot (it is not the process running this one)"
  ppatch="$pstate/planted.patch"
  [ -f "$ppatch" ] && [ ! -L "$ppatch" ] && [ -s "$ppatch" ] || die "$pnot (it is missing, empty, or a link)"
  rc=0; planted_files_json="$(planted_files "$ppatch")" || rc=$?
  case "$rc" in
    0) ;;
    1) die "$pnot (git cannot read it as a patch)" ;;
    *) die "$pnot (it names no file, or a file name with a control character)" ;;
  esac
fi
# --audit undefined-imports: only from this slice's stub run that is going now (calibrate.sh stub holds its
# state in stub mode and runs this script itself); the stubbed files it lists are hashed before the command.
stub_files_json=""
if [ "$audit_opt" = undefined-imports ]; then
  snot="--audit undefined-imports is calibrate.sh stub's own: it is taken only while that slice's stub run is going (run calibrate.sh stub $slice --file <product files> --oracle-file <test files> -- <command>)"
  gdir="$(git rev-parse --absolute-git-dir 2>/dev/null)" && [ -n "$gdir" ] || die "$snot (cannot locate the git dir)"
  sstate="$(cd "$gdir/vetdd-calib/$slice" 2>/dev/null && pwd -P)" || die "$snot"
  [ "$(cat "$sstate/mode" 2>/dev/null)" = stub ] || die "$snot"
  [ "$(cat "$sstate/pid" 2>/dev/null)" = "$PPID" ] || die "$snot (it is not the process running this one)"
  [ -f "$sstate/files" ] && [ ! -L "$sstate/files" ] && [ -s "$sstate/files" ] || die "$snot (its list of stubbed files is missing)"
  # is_stub <path> <sha256>: the sha256 is that of a stub lib/stub.sh writes for the path's extension
  # (rule 10b checks the same): checked here, before anything is written, and again when the command starts.
  is_stub() {
    local k
    for k in $(vetdd_stub_kinds "$1"); do
      [ "$(vetdd_stub_text "$k" | vetdd_sha256 /dev/stdin)" != "$2" ] || return 0
    done
    return 1
  }
  sf=()
  while IFS= read -r f; do
    vetdd_inside_repo "$root" "$f" && [ -f "$root/$f" ] || die "$snot (a stubbed file is not a regular file in the repository: $(printf '%s' "$f" | vetdd_printable))"
    is_stub "$f" "$(vetdd_sha256 "$root/$f")" || die "$snot ($(printf '%s' "$f" | vetdd_printable) is not a stub calibrate.sh stub writes)"
    sf+=("$f")
  done < "$sstate/files"
fi
dir="$root/.vetdd/evidence/$slice"
meta="$dir/meta.json"
# Every directory on the way is the repository's own: a link would send the record (and the parent's
# writes, in a swarm) somewhere else.
for d in "$root/.vetdd" "$root/.vetdd/evidence" "$dir" "$dir/runs"; do
  [ ! -L "$d" ] || die "${d#"$root"/} is a symbolic link; evidence is written only inside the repository"
done
# One writer of the slice's meta.json at a time, from its first read to its last write (lib/meta.sh).
vetdd_slice_lock "$slice" || die "$VETDD_SLICE_LOCK_ERR"
trap 'vetdd_slice_unlock' EXIT
# Again under the lock (the removed worktree.sh abandon took it too): a mark written since the first look counts.
! vetdd_abandoned "$root" "$slice" \
  || die "slice $slice is abandoned (.vetdd/evidence/$slice/abandoned): an older vetdd wrote that mark, and nothing writes it now; record its redesign under a new slice id, or remove the mark to record more runs of it (the slice is then checked under every rule again; modes/test.md, \"Abandoned slices\")"
mkdir -p "$dir/runs" || die "cannot create $dir"
if [ ! -f "$meta" ]; then
  # The skeleton every writer starts a slice with, under a name nobody can predict, then renamed.
  tmp_meta="$(mktemp "$dir/meta.json.XXXXXX")" || die "cannot create a temporary file in $dir"
  vetdd_meta_skeleton "$slice" > "$tmp_meta" && chmod "$(vetdd_file_mode)" "$tmp_meta" && mv "$tmp_meta" "$meta" \
    || { rm -f "$tmp_meta"; die "could not create $meta"; }
fi

# Inherited paths come from meta.json: check them before the command runs, as for --oracle-file.
if [ ${#rel_files[@]} -eq 0 ]; then
  jq -e 'all(.oracle.files[]?; (.path | type) == "string" and (.path | explode | all(. > 31 and (. < 127 or . > 159))))' \
    "$meta" >/dev/null 2>&1 || die "an inherited oracle path in $meta is malformed"
  while IFS= read -r p; do
    vetdd_inside_repo "$root" "$p" || die "inherited oracle file is a symbolic link or outside the repository: $p"
  done < <(jq -r '.oracle.files[]?.path' "$meta")
fi

seq=$(( $(jq '[.runs[].seq] | max // 0' "$meta") + 1 ))
log_rel="runs/$(printf '%03d' "$seq")-$kind.log"
head_sha="$(git rev-parse --verify -q HEAD || true)"
tree_hash="$(vetdd_tree_hash "$root")" || die "could not hash the working tree"
node_version=""
if command -v node >/dev/null 2>&1; then node_version="$(node --version 2>/dev/null || true)"; fi

# A stale report from an earlier run must never be read as this run's. Removed only now, after
# every check that can stop the run, so a usage error leaves the earlier report in place. Its
# directory is made here too: jest does not create it.
if [ -n "$report_rel" ]; then
  rm -f -- "$root/$report_rel" || die "cannot remove the stale test report $report_rel"
  mkdir -p -- "$(dirname -- "$root/$report_rel")" || die "cannot create the directory for $report_rel"
fi
if [ -n "$mreport_rel" ]; then
  rm -f -- "$root/$mreport_rel" || die "cannot remove the stale mutation report $mreport_rel"
  mkdir -p -- "$(dirname -- "$root/$mreport_rel")" || die "cannot create the directory for $mreport_rel"
fi
# The planted patch goes next to the log before the command runs; its sha256 is taken now, so a
# command that changes the copy leaves a record check-evidence fails (rule 12).
planted_json=null
if [ "$planted_set" -eq 1 ]; then
  prel="runs/$(printf '%03d' "$seq")-planted.patch"
  # Read once, into a name nobody can predict: the record (files, sha256) is made from that copy, and the
  # source must still be the regular file it was. Then whatever is at the target (a link, to a file or
  # a directory, which mv would move the copy into) is removed first, so nothing is written through it.
  ptmp="$(mktemp "$dir/runs/planted.XXXXXX")" || die "cannot create a temporary file in $dir/runs"
  if ! { cp -- "$ppatch" "$ptmp" && [ -f "$ppatch" ] && [ ! -L "$ppatch" ] && cmp -s "$ppatch" "$ptmp" \
         && [ "$(planted_files "$ptmp")" = "$planted_files_json" ] && psum="$(vetdd_sha256 "$ptmp")" \
         && chmod "$(vetdd_file_mode)" "$ptmp" && rm -f -- "$dir/$prel" && [ ! -e "$dir/$prel" ] && [ ! -L "$dir/$prel" ] \
         && mv -f -- "$ptmp" "$dir/$prel" && [ -f "$dir/$prel" ] && [ ! -L "$dir/$prel" ]; }; then
    rm -f -- "$ptmp"; die "could not copy the planted patch to $prel (the patch changed, or $prel could not be replaced)"
  fi
  planted_json="$(jq -cn --arg p "$prel" --arg s "$psum" --argjson f "$planted_files_json" '{patch: $p, sha256: $s, files: $f}')"
fi
# The stubs as the command meets them: hashed now, with the stubs in place.
if [ "$audit_opt" = undefined-imports ]; then
  stub_files_json='[]'
  for f in "${sf[@]}"; do
    sum="$(vetdd_sha256 "$root/$f")" || die "could not hash the stubbed file $(printf '%s' "$f" | vetdd_printable)"
    is_stub "$f" "$sum" || die "$snot ($(printf '%s' "$f" | vetdd_printable) is not a stub calibrate.sh stub writes)"
    stub_files_json="$(printf '%s' "$stub_files_json" | jq -c --arg p "$f" --arg s "$sum" '. + [{path: $p, sha256: $s}]')" \
      || die "could not record the stubbed files"
  done
fi
started_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
"$@" 2>&1 | tee "$dir/$log_rel"
exit_code=${PIPESTATUS[0]}
# A one-word command with a space that was not found: zsh passed "$CMD" unsplit (#62). The record is as is.
if [ "$exit_code" -eq 127 ] && [ $# -eq 1 ] && [ -n "$(vetdd_split_hint "$1")" ] \
  && ! command -v -- "$1" >/dev/null 2>&1; then
  printf 'evidence.sh: command not found: %s%s\n' "$1" "$(vetdd_split_hint "$1")" | vetdd_printable >&2
fi
ended_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# What the exit code says, and the outcome recorded: --outcome, when given, wins. A forced outcome (one
# that differs from what the exit code says) is recorded as such, with the codes declared with --infra-exit.
case "$exit_code" in
  0) natural=pass ;;
  *) case "$infra_exits" in *" $exit_code "*) natural=infrastructure_error ;; *) natural=target_failure ;; esac ;;
esac
outcome="${outcome_opt:-$natural}"
forced_json=null
if [ "$outcome" != "$natural" ]; then
  forced_json="$(jq -cn --arg d "$declared_exits" '{outcome_forced: true, infra_exits: ($d | split(" ") | map(select(. != "") | tonumber) | unique)}')"
fi

required=""
case "$kind" in
  before) required=target_failure ;;
  after|integrated) required=pass ;;
esac
accepted=true
tests_json=null
if [ -n "$report_rel" ]; then
  tests_json="$(vetdd_test_report_import "$root" "$report_rel" "$dir/${log_rel%.log}.tests.json")" \
    || tests_json='{"format": "jest-json", "status": "invalid"}'  # the run is recorded regardless
  printf '%s' "$tests_json" | jq -e 'type == "object"' >/dev/null 2>&1 \
    || tests_json='{"format": "jest-json", "status": "invalid"}'
fi
audit_json=null
if [ "$audit_opt" = undefined-imports ]; then audit_json="$(jq -cn --argjson f "$stub_files_json" '{kind: "undefined-imports", files: $f}')"
elif [ "$audit_opt" = mutation ]; then
  # Two names the letter-case check passed can still be one file (NFC and NFD on APFS): never read as both.
  if [ -n "$report_rel" ] && [ -e "$root/$mreport_rel" ] && [ "$root/$mreport_rel" -ef "$root/$report_rel" ]; then
    printf 'evidence.sh: warning: mutation report %s is invalid (it is the same file as the test report %s); recorded audit.report.status=invalid (the outcome still comes from the exit code)\n' \
      "$mreport_rel" "$report_rel" | vetdd_printable >&2
    mreport_json=""
  else
    mreport_json="$(vetdd_mutation_report_import "$root" "$mreport_rel" "$dir/runs/$(printf '%03d' "$seq")-mutation.json" \
      "runs/$(printf '%03d' "$seq")-mutation.json")" || mreport_json=""
  fi
  printf '%s' "$mreport_json" | jq -e 'type == "object"' >/dev/null 2>&1 \
    || mreport_json="$(jq -n --arg p "$mreport_rel" '{format: "stryker-json", path: $p, status: "invalid"}')"
  audit_json="$(printf '%s' "$mreport_json" | jq -c '{kind: "mutation", report: .}')"
fi
if [ -n "$required" ] && [ "$outcome" != "$required" ]; then accepted=false; fi

# hash_files: repo-relative paths on stdin -> JSON [{path, sha256}] (sha256 null if missing)
hash_files() {
  local p sum
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    # Checked again here: the command that just ran could have swapped the file for a link.
    sum=""; vetdd_inside_repo "$root" "$p" && [ -f "$root/$p" ] && sum="$(vetdd_sha256 "$root/$p")"
    jq -n --arg p "$p" --arg s "$sum" '{path: $p, sha256: (if $s == "" then null else $s end)}'
  done | jq -s '.'
}

# Oracle: options override, anything unspecified is inherited; files are hashed now.
if [ ${#rel_files[@]} -gt 0 ]; then
  files_json="$(printf '%s\n' "${rel_files[@]}" | hash_files)"
else
  files_json="$(jq -r '.oracle.files[].path' "$meta" | hash_files)"
fi

# NUL-split the argv so that arguments like --prefix never reach jq's option parser.
cmd_json="$(printf '%s\0' "$@" | jq -Rs 'split("\u0000") | .[:-1]')"
# A name nobody can predict, made with O_EXCL: a planted link at a guessed name is never followed.
tmp_meta="$(mktemp "$dir/meta.json.XXXXXX")" || die "cannot create a temporary file in $dir"
jq --argjson seq "$seq" --arg kind "$kind" --argjson exit_code "$exit_code" \
  --arg outcome "$outcome" --argjson accepted "$accepted" \
  --arg started_at "$started_at" --arg ended_at "$ended_at" --arg log "$log_rel" \
  --arg head_sha "$head_sha" --arg tree_hash "$tree_hash" \
  --arg cwd "$cwd_rel" --arg node_version "$node_version" \
  --argjson audit "$audit_json" --argjson planted "$planted_json" --argjson forced "$forced_json" \
  --argjson seam_set "$seam_set" --arg seam "$seam_opt" \
  --argjson version_set "$version_set" --arg version "$version_opt" \
  --argjson files "$files_json" --argjson tests "$tests_json" '
  (.oracle
    | (if $seam_set == 1 then .seam = $seam else . end)
    | (if $version_set == 1 then .version = $version else . end)
    | .files = $files) as $oracle
  # A rejected run keeps its own record but never becomes the oracle later runs inherit.
  | (if $accepted then .oracle = $oracle else . end)
  | .runs += [{
      seq: $seq, kind: $kind, cmd: $cmd,
      exit_code: $exit_code, outcome: $outcome, accepted: $accepted,
      started_at: $started_at, ended_at: $ended_at, log: $log,
      tree: {head_sha: (if $head_sha == "" then null else $head_sha end), tree_hash: $tree_hash},
      conditions: {
        cwd: $cwd,
        node_version: (if $node_version == "" then null else $node_version end),
        env_keys: (env | keys | map(select(startswith("VETDD_"))) | sort)
      },
      oracle: $oracle
    } + (if $forced == null then {} else $forced end)
      + (if $tests == null then {} else {tests: $tests} end)
      + (if $audit == null then {} else {audit: $audit} end)
      + (if $planted == null then {} else {planted: $planted} end)]' --argjson cmd "$cmd_json" < "$meta" > "$tmp_meta" && chmod "$(vetdd_file_mode)" "$tmp_meta" && mv "$tmp_meta" "$meta" || {
  rm -f "$tmp_meta"; die "could not update $meta"
}

if [ "$accepted" = false ]; then
  printf 'evidence.sh: %s run must end %s, got %s (exit %s); recorded as run %s with accepted=false\n' \
    "$kind" "$required" "$outcome" "$exit_code" "$seq" >&2
  exit 1
fi
printf 'evidence.sh: recorded %s run %s for %s: %s\n' "$kind" "$seq" "$slice" "$outcome" >&2
exit 0
