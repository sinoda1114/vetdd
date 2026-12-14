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

# runs_check_blind <file>: true when a line runs check-blind.sh: a word that names it (a path or the
# bare name, quoted or not) stands where a command starts. The line is read as the shell splits it:
# quotes group a word, and ; & | ( ` inside them are text, so a message that names the script is not a
# call. A command starts at the line's start, after an unquoted ; & | ( or backquote, inside $( (in
# double quotes too), and after an assignment or a word such as if, !, then, while, do, or bash. A #
# that starts a word ends the line.
runs_check_blind() {
  awk '
    function word_done() {
      if (w == "" && !quoted) return
      if (cmd) {
        if (w ~ /(^|\/)check-blind\.sh$/) { found = 1 }
        cmd = (w ~ /^(if|then|else|elif|while|until|do|!|time|exec|command|nohup|env|bash|sh|\{)$/ || w ~ /^[A-Za-z_][A-Za-z0-9_]*=/)
      }
      w = ""; quoted = 0
    }
    BEGIN { sq = sprintf("%c", 39) }
    {
      n = length($0); i = 1; inq = ""; depth = 0; w = ""; quoted = 0; cmd = 1
      while (i <= n) {
        c = substr($0, i, 1)
        if (inq == sq) { if (c == sq) inq = ""; else w = w c; i++; continue }
        if (inq == "\"") {
          if (c == "\\") { w = w substr($0, i + 1, 1); i += 2; continue }
          if (c == "\"") { inq = ""; i++; continue }
          if (c == "$" && substr($0, i + 1, 1) == "(") { stack[++depth] = "\""; inq = ""; w = ""; quoted = 0; cmd = 1; i += 2; continue }
          w = w c; i++; continue
        }
        if (c == "#" && w == "" && !quoted) break
        if (c == "\\") { w = w substr($0, i + 1, 1); i += 2; continue }
        if (c == sq || c == "\"") { inq = c; quoted = 1; i++; continue }
        if (c == "$" && substr($0, i + 1, 1) == "(") { word_done(); stack[++depth] = ""; cmd = 1; i += 2; continue }
        if (c == " " || c == "\t") { word_done(); i++; continue }
        if (c == ";" || c == "&" || c == "|" || c == "(" || c == "`") { word_done(); cmd = 1; i++; continue }
        if (c == ")") {
          word_done(); cmd = 0
          if (depth > 0) { inq = stack[depth--] }
          i++; continue
        }
        w = w c; i++
      }
      if (inq == "") word_done()
      if (found) exit
    }
    END { exit !found }
  ' "$1"
}

@test "runs_check_blind finds each way of running check-blind.sh, and not a comment or a message" {
  local d="$BATS_TEST_TMPDIR/callers"
  mkdir -p "$d"
  printf 'hits="$("$here/check-blind.sh" "$1")"\n' > "$d/a.sh"
  printf 'hits="$("${here}/check-blind.sh" "$1")"\n' > "$d/b.sh"
  printf 'out=$(bash "$dir"/check-blind.sh "$1")\n' > "$d/c.sh"
  printf '  check-blind.sh "$1" --profile judge\n' > "$d/d.sh"
  printf '# check-blind.sh runs it\n  # "$here/check-blind.sh" "$1"\n' > "$d/e.sh"
  printf 'die "check-blind.sh could not run"\n' > "$d/f.sh"
  printf 'die "could not run check-blind.sh"\n' > "$d/g.sh"
  printf '  "check-blind.sh" "$1"\n' > "$d/h.sh"
  printf 'die "the layout is not blind (check-blind.sh above)"\n' > "$d/i.sh"
  printf 'true && "$here"/check-blind.sh "$1" | cat\n' > "$d/j.sh"
  printf '%s\n' "out=\$('check-blind.sh' \"\$1\")" > "$d/k.sh"
  printf '%s\n' 'if ! "$here/check-blind.sh" "$1"; then' > "$d/l.sh"
  printf '%s\n' 'die "validation failed; check-blind.sh could not run"' > "$d/m.sh"
  printf '%s\n' 'while "$here"/check-blind.sh "$1"; do :; done' > "$d/n.sh"
  printf '%s\n' 'echo ok # then check-blind.sh "$1"' > "$d/o.sh"
  runs_check_blind "$d/a.sh"
  runs_check_blind "$d/b.sh"
  runs_check_blind "$d/c.sh"
  runs_check_blind "$d/d.sh"
  ! runs_check_blind "$d/e.sh" || false
  ! runs_check_blind "$d/f.sh" || false
  ! runs_check_blind "$d/g.sh" || false
  runs_check_blind "$d/h.sh"
  ! runs_check_blind "$d/i.sh" || false
  runs_check_blind "$d/j.sh"
  runs_check_blind "$d/k.sh"
  runs_check_blind "$d/l.sh"
  ! runs_check_blind "$d/m.sh" || false
  runs_check_blind "$d/n.sh"
  ! runs_check_blind "$d/o.sh" || false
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
