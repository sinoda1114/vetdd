#!/usr/bin/env bats
# PR8: the audits verify and eval modes can run (owner decision 2026-10-03: in modes with nothing to
# plant a defect into, as far as each can). Docs only; the measured facts behind them are in the PR.

load test_helper

VERIFY="$BATS_TEST_DIRNAME/../skills/vetdd/modes/verify.md"

@test "verify mode has an Audits step: a dead surface must not pass" {
  sed -n '/^### B\./,/^### C\./p' "$VERIFY" | grep -q 'Dead surface'
  grep -q 'with the app stopped' "$VERIFY"
  grep -q 'must not end `pass`' "$VERIFY"
}

@test "verify mode runs the mutation audit through Stryker's command runner when the script starts the program itself" {
  grep -q '"testRunner": "command"' "$VERIFY"
  grep -q 'commandRunner' "$VERIFY"
  grep -q -- '--audit mutation' "$VERIFY"
  # A server the script only connects to keeps serving the unmutated code.
  grep -q 'connects to a server' "$VERIFY"
}

@test "verify mode plants one agreed defect with calibrate.sh plant when Stryker cannot run" {
  grep -q 'calibrate.sh plant' "$VERIFY"
  grep -q 'calibrate.sh planted' "$VERIFY"
  grep -q 'principle 1a' "$VERIFY"
  grep -q -- '--kind mutation --not-applicable' "$VERIFY"
}

@test "verify mode still records why the undefined-imports audit does not apply" {
  grep -q -- '--kind undefined-imports --not-applicable' "$VERIFY"
}

@test "verify mode asks the judge to check the artifacts show the agreed surface was driven" {
  grep -q 'agreed surface' "$VERIFY"
}



# --- review round 1 ------------------------------------------------------------------------------

@test "the planted defect restarts the app on the planted code and checks the doctor, and the log shows a mismatch (M2)" {
  local p; p="$(grep 'Planted defect' "$VERIFY")"
  [[ "$p" == *"restart the app"* ]]
  [[ "$p" == *"doctor.sh"* ]]
  [[ "$p" == *"not a connection error"* ]]
}

@test "the dead surface audit is for a script that connects to a running app, and runs last (M2)" {
  local d; d="$(grep 'Dead surface' "$VERIFY")"
  [[ "$d" == *"connects to an app already running"* ]]
  [[ "$d" == *"last"* ]]
}

@test "the command runner: exit 2 counted as survived, one at a time on a fixed port, a path relative to the project root (M3, M4)" {
  local m; m="$(grep -- '- \*\*Mutation\.\*\*' "$VERIFY")"
  [[ "$m" == *"turns its exit 2 into 0"* ]]
  [[ "$m" == *'"concurrency": 1'* ]]
  [[ "$m" == *"sh .claude/skills/verify-<app>/scripts/"* ]]
  [[ "$m" == *"an absolute path runs the original"* ]]
}



# --- review round 2 ------------------------------------------------------------------------------

@test "the mutation item says a timed-out mutant counts as caught and must be read, and Stryker gets more time than the script (N1)" {
  local m; m="$(grep -- '- \*\*Mutation\.\*\*' "$VERIFY")"
  [[ "$m" == *"Timeout"* ]]
  [[ "$m" == *"timeoutMS"* ]]
  [[ "$m" != *"never as killed"* ]]
}

@test "the planted defect names the slice's oracle files, not only the verify scripts (N2)" {
  local p; p="$(grep 'Planted defect' "$VERIFY")"
  [[ "$p" == *"the slice's oracle files"* ]]
  [[ "$p" != *"<the verify scripts>"* ]]
}

@test "the wrapper and the Stryker config are made before the first run and named as oracle files; the audits are run again after the final integrated runs (N4, N5)" {
  local m; m="$(grep -- '- \*\*Mutation\.\*\*' "$VERIFY")"
  [[ "$m" == *"before step 1"* ]]
  [[ "$m" == *"--oracle-file"* ]]
  sed -n '/^### B\./,/^### C\./p' "$VERIFY" | grep -q 'after the final `integrated`'
}


@test "calibrate.sh names --infra-exit in its usage and in the unknown-option message (N3), and --test-report there too (#5)" {
  grep -q 'unknown option: $1 (--file, --oracle-file, --seam, --oracle-version, --infra-exit, --test-report)' "$SCRIPTS/calibrate.sh"
  sed -n 13,14p "$SCRIPTS/calibrate.sh" | grep -q -- '--infra-exit'
}

@test "verify mode takes the mutation ranges from mutate-ranges.sh, not by hand (#71)" {
  local m; m="$(grep -- '- \*\*Mutation\.\*\*' "$VERIFY")"
  [[ "$m" == *'mutate-ranges.sh" <app>-verify'* ]] || { echo "$m"; false; }
  [[ "$m" != *"on the changed lines"* ]] || { echo "$m"; false; }
  [[ "$m" == *'--mutate "$r"'* ]] || { echo "$m"; false; }
  # B.1: the pre-change green is for an exempt or behavior-preserving change only (review r4).
  local b; b="$(grep -- '^1\. Record `before` for each feature' "$VERIFY")"
  [[ "$b" == *'after a defect'*'record no `after` before the change'* ]] || { echo "$b"; false; }
  # The wrapper and the Stryker config are committed before B.1, so A.4's red is not taken for an
  # unfix of them (review r5); exit 2 names the same-tree case.
  [[ "$m" == *'commit them before'* ]] || { echo "$m"; false; }
  [[ "$m" == *'exit 2'*'"the same tree"'* ]] || { echo "$m"; false; }
}

@test "principles.md points only at doc directories that exist (parallel/ went with the arena on 2026-12-10)" {
  local skill="$BATS_TEST_DIRNAME/../skills/vetdd" d found=0
  for d in $(grep -oE '`[a-z-]+/\*\.md`' "$skill/principles.md" | tr -d '`' | sed 's#/\*\.md$##' | sort -u); do
    found=1
    [ -d "$skill/$d" ] || { echo "principles.md names $d/*.md, but $d/ is gone"; false; }
  done
  [ "$found" -eq 1 ]
}

# runs_check_blind <file>: true when a line that is not a comment runs check-blind.sh by a path built
# on a variable, the way the scripts call each other: "$here/check-blind.sh", "$here"/check-blind.sh,
# "${here}/check-blind.sh". A message that only names the script has no such path.
runs_check_blind() {
  grep -vE '^[[:space:]]*#' "$1" | grep -qE '"\$\{?[A-Za-z_][A-Za-z0-9_]*\}?"?/check-blind\.sh'
}

@test "runs_check_blind finds a call by a path built on a variable, and not a comment or a message" {
  local d="$BATS_TEST_TMPDIR/callers"
  mkdir -p "$d"
  printf '%s\n' 'hits="$("$here/check-blind.sh" "$1")"' > "$d/a.sh"
  printf '%s\n' 'hits="$("${here}/check-blind.sh" "$1")"' > "$d/b.sh"
  printf '%s\n' 'if ! "$here"/check-blind.sh "$1"; then' > "$d/c.sh"
  printf '%s\n' '# "$here/check-blind.sh" runs it' '  # check-blind.sh too' > "$d/d.sh"
  printf '%s\n' 'die "validation failed; check-blind.sh could not run"' > "$d/e.sh"
  runs_check_blind "$d/a.sh"
  runs_check_blind "$d/b.sh"
  runs_check_blind "$d/c.sh"
  ! runs_check_blind "$d/d.sh" || false
  ! runs_check_blind "$d/e.sh" || false
}

@test "check-blind.sh's header names every script that runs it" {
  local scripts="$BATS_TEST_DIRNAME/../skills/vetdd/scripts" f name found=""
  for f in "$scripts"/*.sh "$scripts"/lib/*.sh; do
    name="${f##*/}"
    [ "$name" != check-blind.sh ] || continue
    runs_check_blind "$f" || continue
    found="$found $name"
    head -3 "$scripts/check-blind.sh" | grep -q "$name" || { echo "check-blind.sh's header does not name $name"; false; }
  done
  # The callers known today are found, so the loop above did not pass on nothing (in any order).
  for name in judge-layout.sh judge.sh sanitize-candidates.sh; do
    printf '%s\n' $found | grep -qxF "$name" || { echo "$name not found:$found"; false; }
  done
}

@test "lib/blind-words.sh says the evaluation words are the candidate profile's, as check-blind.sh uses them" {
  local scripts="$BATS_TEST_DIRNAME/../skills/vetdd/scripts"
  # check-blind.sh reads VETDD_FORBIDDEN_WORDS only for --profile candidate.
  grep -q 'candidate) base_words="\$VETDD_FORBIDDEN_WORDS ' "$scripts/check-blind.sh"
  run grep -n "judge's input is still checked against them" "$scripts/lib/blind-words.sh"
  [ "$status" -ne 0 ] || { echo "$output"; false; }
  sed -n '/^# Words that reveal an evaluation/,/^VETDD_FORBIDDEN_WORDS=/p' "$scripts/lib/blind-words.sh" | grep -q 'candidate profile'
}

@test "modes/test.md \"Abandoned slices\": the jq check of a new mark agrees with what check-evidence.sh accepts" {
  local sec expr t want got
  sec="$(sed -n '/^## Abandoned slices$/,/^## /p' "$BATS_TEST_DIRNAME/../skills/vetdd/modes/test.md")"
  # The check as written: jq -e -s --arg slice <slice> '<expression>' "$t"
  expr="$(printf '%s\n' "$sec" | sed -n "s/.*\`jq -e -s --arg slice <slice> '\\(.*\\)' \"\\\$t\"\`.*/\\1/p" | head -1)"
  [ -n "$expr" ] || { echo "no jq -e -s --arg slice <slice> check in the section"; false; }
  . "$SCRIPTS/lib/common.sh"
  t="$BATS_TEST_TMPDIR/mark"
  for m in \
    '{"cause":"lost","recorded_at":"2026-12-01T00:00:00Z"}' \
    '{"cause":"stall","recorded_at":"2026-12-01T00:00:00Z","replaced_by":"s2"}' \
    '{"cause":"stall","recorded_at":"2026-12-01T00:00:00Z","replaced_by":"s1"}' \
    '{"cause":"stall","recorded_at":"2026-12-01T00:00:00Z","replaced_by":null}' \
    '{"cause":"stall","recorded_at":"2026-12-01T00:00:00Z","replaced_by":7}' \
    '{"cause":"stall","recorded_at":"2026-12-01T00:00:00Z","replaced_by":"-x"}' \
    '{"cause":"gone","recorded_at":"2026-12-01T00:00:00Z"}' \
    '{"cause":"lost","recorded_at":"2026-12-01T00:00:00+00:00"}' \
    '{"cause":"lost","recorded_at":"2026-12-01T00:00:00Z","extra":1}' \
    '{"cause":"lost","recorded_at":"2026-12-01T00:00:00Z"} {"cause":"lost","recorded_at":"2026-12-01T00:00:00Z"}' \
    '[]'; do
    printf '%s\n' "$m" > "$t"
    if jq -e -s --arg slice s1 "$VETDD_ABANDONED_JQ" "$t" >/dev/null 2>&1; then want=ok; else want=no; fi
    if jq -e -s --arg slice s1 "$expr" "$t" >/dev/null 2>&1; then got=ok; else got=no; fi
    [ "$want" = "$got" ] || { echo "mark $m: check-evidence.sh $want, modes/test.md $got"; false; }
  done
}

@test "modes/test.md \"Abandoned slices\" spells out the cases a command would miss" {
  local sec
  sec="$(sed -n '/^## Abandoned slices$/,/^## /p' "$BATS_TEST_DIRNAME/../skills/vetdd/modes/test.md")"
  [ -n "$sec" ]
  local want
  for want in \
    "may be a link" \
    "rm\` removes a link itself" \
    "a directory" \
    "no \`meta.json\`" \
    "<stall|conflict|lost>" \
    "<UTC time>" \
    "replaced_by" \
    "unused name under \`.vetdd/archive/\`" \
    "tracked place" \
    "outside the repository's \`.vetdd/evidence/\`" \
    "git -C <dir> rev-parse --show-toplevel" \
    "\`calibrate.sh\` refuses every command but \`restore\`" \
    "Before the move, check \`.vetdd/archive\` again" \
    "\`.vetdd/archive/<name>\` does not exist" \
    "leave its id out" \
    "an id named on the command line is checked" \
    "mktemp .vetdd/<slice>.abandoned.XXXXXX" \
    "jq -e -s --arg slice <slice> 'length == 1" \
    "[ -d <mark> ]" \
    "\`rm\` the link first" \
    "the old mark stays until then" \
    "If only the mark is a link" \
    "every step of the path" \
    "\`.vetdd\`, \`.vetdd/evidence\`, \`.vetdd/evidence/<slice>\`, and \`.vetdd/archive\`" \
    "If any of them is a link, stop" \
    "\`YYYY-MM-DDTHH:MM:SSZ\`" \
    "\`+00:00\`" \
    "not the slice's own id" \
    "another valid slice id"; do
    [[ "$sec" == *"$want"* ]] || { echo "missing: $want"; false; }
  done
  # A real path printed by cd -P sees only the path it walks: it is no stand-in for [ -L ] on each name.
  [[ "$sec" != *"cd -P"* ]] || { echo "$sec"; false; }
  # The sample mark is a template, not a cause to copy.
  [[ "$sec" != *'"cause": "lost"'* && "$sec" != *'"cause":"lost"'* ]] || { echo "$sec"; false; }
}

@test "check-evidence.sh's header says the link diagnosis applies only to a slice with an abandoned mark" {
  local head
  # The comment's lines joined into one, so a phrase may wrap.
  head="$(sed -n '/^# Abandoned: /,/^# Output: /p' "$BATS_TEST_DIRNAME/../skills/vetdd/scripts/check-evidence.sh" | sed 's/^#[[:space:]]*//' | tr '\n' ' ')"
  [[ "$head" == *"a slice with an abandoned mark whose directory is a link"* ]] || { echo "$head"; false; }
  [[ "$head" == *"without a mark is followed by the usual rules"* ]] || { echo "$head"; false; }
}

@test "the pre-commit hook's header says a linked slice directory with an abandoned mark blocks the commit" {
  local head
  head="$(sed -n '2,10p' "$BATS_TEST_DIRNAME/../skills/vetdd/scripts/hooks/pre-commit" | sed 's/^#[[:space:]]*//' | tr '\n' ' ')"
  [[ "$head" == *"whose directory is a link"*"fails, so it blocks the commit"* ]] || { echo "$head"; false; }
}
