#!/usr/bin/env bash
# Lay out an arena's lanes for the judge (parallel/arena.md): each lane is a runner's branch
# vetdd/<lane>, already checked (worktree.sh check) and brought back (worktree.sh remove <lane>
# --keep-branch), with its design note at .vetdd/notes/<lane>-design.md.
# Usage: arena-layout.sh --out <new dir> --base <ref> [--allow-secrets <glob>[:<kind>,...]]...
#                        [--allow-binary <path>]... [--allow-words <glob>:<word>[,<word>]...]... <lane>...
#   For each lane: worktree.sh check again, then, in a worktree the parent makes at the commit check
#   passed (worktree.sh review --at, never the runner's own), check-evidence.sh --before-close <lane> is the gate (exit 1: the lane is
#   not green and stays out, named in <out>/gate.txt, which names the commit check passed for each green
#   lane; a branch that moves before its lane is laid out stops the build; any other failure stops it too); a green lane
#   gets judge-layout.sh --before-close with its design note as the reply (--allow-secrets,
#   --allow-binary, and --allow-words go to it: write a secret or a word glob as c*/..., since each
#   lane is checked as c1 and then judged as c<k>; one written for a label (c1/...) is a usage
#   error; the printed judge.sh command repeats them). The green lanes
#   go side by side as <out>/candidates/c1..cN in an order drawn from /dev/urandom, sent as recorded;
#   <out>/variants.json keeps the map ({"c1": "<lane>", ...}). A lane id ends in a random suffix
#   (<slice>-<6 or more hex digits>, parallel/arena.md step 1): the id the candidate carries says
#   nothing about the runner or the order they ran in, so nothing inside it is rewritten. The review worktrees are removed again (also when the build stops); the
#   lanes' branches stay for the merge and the grafts. Every lane id has the same first half (<slice>).
#   <out> must be outside the repository or under its .vetdd/.
# Exit 0 built (it prints the judge.sh command with references/arena-rubric.md), or exactly one lane
# is green (it is chosen without a comparison, named in <out>/chosen; no judge command is printed); 1 a local step
# failed; 2 usage error, or a lane marked abandoned (worktree.sh abandon) (nothing is written); 4 a lane's layout is not blind; 5 no lane is green
# (a stall: no candidates are written).
set -u
unset CDPATH
umask 077

# Every message may carry a value from the command line: strip control characters (vetdd_printable,
# lib/common.sh, once it is loaded).
die() {
  if declare -F vetdd_printable >/dev/null; then printf 'arena-layout.sh: %s\n' "$1" | vetdd_printable >&2
  else printf 'arena-layout.sh: %s\n' "$1" >&2; fi
  exit "${2:-2}"
}

here="$(cd "${BASH_SOURCE[0]%/*}" && pwd)"
. "$here/lib/common.sh"
vetdd_require_jq arena-layout.sh
p() { printf '%s' "$1" | vetdd_printable; }

out=""; base=""; lanes=(); jl_args=(); allow=(); awords=()
# one_label_glob <flag> <value>: refuse a glob written for one label (c1/..., c12/...): each lane is
# checked as c1 and judged as c<k>, so it would pass the lane checks and then cover one label only.
one_label_glob() {
  local g="${2%:*}"
  case "$2" in *:*) ;; *) g="$2" ;; esac
  case "${g%%/*}" in
    c|c*[!0-9]*) return 0 ;;
    c*) die "$1 $(p "$2"): write the glob as c*/..., not for one label: each lane is checked as c1 and judged as c<k> (parallel/arena.md)" ;;
  esac
}
while [ $# -gt 0 ]; do
  case "$1" in
    --out) [ $# -ge 2 ] || die "--out needs a directory"; out="$2"; shift 2 ;;
    --base) [ $# -ge 2 ] || die "--base needs a git ref"; base="$2"; shift 2 ;;
    --allow-secrets) [ $# -ge 2 ] || die "--allow-secrets needs <glob>[:<kind>,...]"; one_label_glob "$1" "$2"
      allow+=("$2"); jl_args+=(--allow-secrets "$2"); shift 2 ;;
    --allow-binary) [ $# -ge 2 ] || die "--allow-binary needs a repository path"; jl_args+=(--allow-binary "$2"); shift 2 ;;
    --allow-words) [ $# -ge 2 ] || die "--allow-words needs <glob>:<word>,..."
      . "$here/lib/blind-words.sh"; err="$(vetdd_allow_words_error "$2")" || die "$err"
      one_label_glob "$1" "$2"
      jl_args+=(--allow-words "$2"); awords+=("$2"); shift 2 ;;
    -*) die "unknown option: $(p "$1")" ;;
    *) lanes+=("$1"); shift ;;
  esac
done
[ -n "$out" ] && [ -n "$base" ] && [ ${#lanes[@]} -gt 0 ] \
  || die "usage: arena-layout.sh --out <new dir> --base <ref> [--allow-secrets <glob>[:<kind>,...]]... [--allow-binary <path>]... [--allow-words <glob>:<word>[,<word>]...]... <lane>..."
# The providers judge.sh will read (SKILL.md Q4): checked before anything is built, and put in front
# of the printed judge.sh command. An invalid value builds nothing and prints no command.
providers_now="$(vetdd_judge_providers_now "$here")" \
  || die "VETDD_JUDGE_PROVIDERS must be cognition, openai, or cognition,openai (or unset, for openai); nothing was built"
# out/ is the directory out names, not its parent.
while [ "${out%/}" != "$out" ] && [ "${out%/}" != "" ]; do out="${out%/}"; done
[ ! -e "$out" ] && [ ! -L "$out" ] || die "--out $(p "$out") exists; give a new directory"
root="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not inside a git repository"
root="$(cd "$root" && pwd -P)"
wtroot="${root%/*}/${root##*/}.vetdd-wt"
od="$(cd -P -- "$(dirname -- "$out")" 2>/dev/null && pwd -P)" || die "--out: its parent directory does not exist"
abs="${od%/}/${out##*/}"
case "$abs/" in
  "$root"/.vetdd/*) ;;
  "$root"/*) die "--out must be outside the repository or under its .vetdd/: the next layout would take the candidates in as new files" ;;
esac
# Resolved once here: each lane's review worktree would read a relative ref (HEAD) as its own commit.
base="$(git -C "$root" rev-parse -q --verify "$base^{commit}")" || die "--base is not a commit: $(p "$base")"
seen=" "; half=""
for l in "${lanes[@]}"; do
  vetdd_is_slice_id "$l" || die "invalid lane id: $(p "$l")"
  printf '%s' "$l" | grep -Eq -- '-[0-9a-f]{6,}$' \
    || die "lane $(p "$l") has no random suffix; name each lane <slice>-\$(od -An -N3 -tx1 /dev/urandom | tr -d ' \\n') (parallel/arena.md), so its id says nothing about its runner"
  # The first half too says nothing about the runner: every lane is <slice>-<random> of one slice.
  [ -z "$half" ] || [ "${l%-*}" = "$half" ] \
    || die "lane $(p "$l") does not start as $(p "${lanes[0]}") does ($(p "$half")-...): name every lane <slice>-<random> with the same slice (parallel/arena.md step 1), so no lane's name says anything about its runner"
  half="${l%-*}"
  case "$seen" in *" $l "*) die "lane $(p "$l") is named twice" ;; esac
  seen="$seen$l "
  git -C "$root" rev-parse -q --verify "refs/heads/vetdd/$l" >/dev/null || die "no branch vetdd/$(p "$l")"
  ! vetdd_abandoned "$root" "$l" \
    || die "lane $(p "$l") is abandoned (.vetdd/evidence/$(p "$l")/abandoned, worktree.sh abandon); leave it out of the arena"
  [ ! -e "$wtroot/$l" ] && [ ! -L "$wtroot/$l" ] \
    || die "lane $(p "$l") is still in a worktree; check it and bring it back first (worktree.sh check $(p "$l"), then remove $(p "$l") --keep-branch)"
  [ -f "$root/.vetdd/notes/$l-design.md" ] && [ ! -L "$root/.vetdd/notes/$l-design.md" ] \
    || die "lane $(p "$l") has no design note (.vetdd/notes/$(p "$l")-design.md)"
done

mkdir -m 700 -- "$abs" || die "cannot create $(p "$abs")" 1
out="$abs"
mkdir -m 700 -- "$out/lanes" "$out/errs" || die "cannot create the work directories in $(p "$out")" 1
# A review worktree left by a stop is removed on the way out.
cur=""
# It holds only copies: when remove refuses it (a runner rewrote its branch meanwhile), it goes by force.
trap 'if [ -n "$cur" ]; then "$here/worktree.sh" remove "$cur" --keep-branch >/dev/null 2>&1 \
  || git -c core.hooksPath=/dev/null -c core.fsmonitor= -C "$root" worktree remove --force "$wtroot/$cur" >/dev/null 2>&1; fi' EXIT

: > "$out/gate.txt"
green=()
for l in "${lanes[@]}"; do
  # A lane check refuses stays out, as in step 3; the others go on.
  if ! ck="$("$here/worktree.sh" check "$l" 2>"$out/errs/$l.check")"; then
    printf '%s: refused by worktree.sh check\n' "$l" >> "$out/gate.txt"
    vetdd_printable < "$out/errs/$l.check" | sed 's/^/  /' >> "$out/gate.txt"
    continue
  fi
  # The commit check passed: the lane is gated and laid out at it, and merged at it (gate.txt names it).
  sha="${ck##* }"
  printf '%s' "$sha" | grep -Eq '^[0-9a-f]{40}([0-9a-f]{24})?$' || die "worktree.sh check $(p "$l") named no commit" 1
  rv="$("$here/worktree.sh" review "$l" --at "$sha" 2>"$out/errs/$l.review")" \
    || { vetdd_printable < "$out/errs/$l.review" >&2; die "cannot make a review worktree for $(p "$l")" 1; }
  cur="$l"
  grc=0
  gate="$(cd "$rv" && "$here/check-evidence.sh" --before-close "$l" 2>&1)" || grc=$?
  case "$grc" in
    0)
      printf '%s: green at %s\n' "$l" "$sha" >> "$out/gate.txt"
      jl_rc=0
      (cd "$rv" && "$here/judge-layout.sh" --before-close --lane ${jl_args[@]+"${jl_args[@]}"} --out "$out/lanes/$l" \
        --reply "$rv/.vetdd/notes/$l-design.md" --base "$base" "$l") >/dev/null 2>"$out/errs/$l.layout" || jl_rc=$?
      if [ "$jl_rc" -ne 0 ]; then
        vetdd_printable < "$out/errs/$l.layout" >&2
        [ "$jl_rc" -eq 4 ] && die "the layout of lane $(p "$l") is not blind (above)" 4
        die "judge-layout.sh failed for lane $(p "$l") (exit $jl_rc)" 1
      fi
      green+=("$l") ;;
    1)
      printf '%s: not green\n' "$l" >> "$out/gate.txt"
      printf '%s\n' "$gate" | vetdd_printable | sed 's/^/  /' >> "$out/gate.txt" ;;
    *)
      printf '%s\n' "$gate" | vetdd_printable >&2
      die "check-evidence.sh could not judge lane $(p "$l") (exit $grc)" 1 ;;
  esac
  # A branch that moved since check (a runner still at work) was not the one checked, gated, and laid
  # out. Its review worktree may no longer match its branch, so it goes by force: it holds only copies.
  now="$(git -C "$root" rev-parse -q --verify "refs/heads/vetdd/$l^{commit}")" || now=""
  if [ "$now" != "$sha" ]; then
    git -c core.hooksPath=/dev/null -c core.fsmonitor= -C "$root" worktree remove --force "$rv" >/dev/null 2>&1
    cur=""
    die "vetdd/$(p "$l") moved while it was checked and laid out (from $sha to ${now:-nothing}): a runner may still be at work; stop it, then run arena-layout.sh again with a new --out" 1
  fi
  "$here/worktree.sh" remove "$l" --keep-branch >/dev/null || die "cannot remove the review worktree of $(p "$l")" 1
  cur=""
done

if [ ${#green[@]} -eq 0 ]; then
  rm -rf -- "$out/lanes" "$out/errs"
  printf 'arena-layout.sh: no lane is green: a stall (gate: %s)\n' "$(p "$out/gate.txt")" >&2
  exit 5
fi


# An order drawn from /dev/urandom: the label says nothing about the lane, the runner, or the order
# they ran in.
mkdir -m 700 -- "$out/candidates" || die "cannot create $(p "$out")/candidates" 1
map='{}'; k=0
while IFS= read -r l; do
  [ -n "$l" ] || continue
  k=$((k + 1)); c="$out/lanes/$l/c1"
  mv -- "$c" "$out/candidates/c$k" || die "cannot place lane $(p "$l")" 1
  map="$(printf '%s' "$map" | jq --arg k "c$k" --arg l "$l" '. + {($k): $l}')"
done < <(for l in "${green[@]}"; do
           key="$(od -An -N4 -tu4 /dev/urandom 2>/dev/null | tr -d ' \n')"
           printf '%s' "$key" | grep -Eq '^[0-9]+$' || exit 1
           printf '%s\t%s\n' "$key" "$l"
         done | LC_ALL=C sort -n | cut -f2-)
[ "$k" -eq ${#green[@]} ] || die "cannot draw the order from /dev/urandom" 1
rm -rf -- "$out/lanes" "$out/errs"
printf '%s\n' "$map" > "$out/variants.json"

# One green lane is chosen without a comparison: the judge names no winner for a single label.
if [ ${#green[@]} -eq 1 ]; then
  printf '%s\n' "${green[0]}" > "$out/chosen"
  printf 'arena-layout.sh: only one lane is green: %s is chosen without a comparison (gate: %s)\n' "$(p "${green[0]}")" "$(p "$out/gate.txt")"
  exit 0
fi
printf 'arena-layout.sh: built %s (%d of %d lanes green; the label-to-lane map is variants.json)\n' "$(p "$out/candidates")" "${#green[@]}" "${#lanes[@]}"
# providers_now is one of cognition, openai, cognition,openai (checked above): no quoting is needed.
# VETDD_JUDGE_FALLBACK=none set now (Devin only, a Devin failure stops the run) is carried too, so the
# command run later in another shell does not fall back to codex; other values are left to judge.sh.
fallback_now=""; [ "${VETDD_JUDGE_FALLBACK:-}" != none ] || fallback_now=" VETDD_JUDGE_FALLBACK=none"
printf 'next: VETDD_JUDGE_PROVIDERS=%s%s %q --rubric %q --candidates %q --out <judge.json> --eval-id <id> --run-id <id> --rubric-version 1' \
  "$providers_now" "$fallback_now" "$here/judge.sh" "${here%/scripts}/references/arena-rubric.md" "$out/candidates"
for a in ${allow[@]+"${allow[@]}"}; do printf ' --allow-secrets %q' "$a"; done
for a in ${awords[@]+"${awords[@]}"}; do printf ' --allow-words %q' "$a"; done
printf '\n'
vetdd_judge_choices "$here" arena-layout.sh
