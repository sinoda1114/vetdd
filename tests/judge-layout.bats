#!/usr/bin/env bats
# judge-layout.sh (#25): build the final judge's directory that references/final-judge-rubric.md
# "Layout" defines, instead of by hand: the diff (new files included, the index untouched), the reply
# draft, the check-evidence output, the oracle files, each slice's meta.json, its red-run logs, and the
# copy of its judged mutation report; absolute paths of this machine replaced; check-blind run on it.
# A negated command mid-test is written `! cmd || false`: bats does not fail a test on a bare `! cmd`.

load test_helper

FIX_STRYKER="$BATS_TEST_DIRNAME/fixtures/reports/stryker10-range.json"
JL() { "$SCRIPTS/judge-layout.sh" "$@"; }

setup() {
  make_repo
  record_good_slice s1 >/dev/null 2>&1
  printf '## Oracle\nvalue.txt holds 42\n' > "$BATS_TEST_TMPDIR/reply.md"
  OUT="$BATS_TEST_TMPDIR/judge/candidates"
}

@test "the layout holds the diff, the reply, the check-evidence output, the oracle files, meta.json, and the red-run logs only" {
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  local C="$OUT/c1"
  grep -q '^+42$' "$C/artifact/diff.patch"
  cmp -s "$C/artifact/reply.md" "$BATS_TEST_TMPDIR/reply.md"
  [ "$(tail -1 "$C/artifact/check-evidence.txt")" = "exit 0" ]
  grep -q '^s1: OK$' "$C/artifact/check-evidence.txt"
  cmp -s "$C/artifact/tests/test.sh" test.sh
  cmp -s "$C/evidence/s1/meta.json" .vetdd/evidence/s1/meta.json
  [ -f "$C/evidence/s1/runs/001-before.log" ]
  # Green logs stay on the machine.
  [ ! -e "$C/evidence/s1/runs/002-after.log" ]
  # It prints the judge.sh command to run next.
  [[ "$output" == *'judge.sh --rubric'* ]]
}

@test "a new untracked product file named with --include-new is in the diff, and the real index is left as it was" {
  printf 'new\n' > added.txt
  local before; before="$(git diff --cached --name-only; git ls-files)"
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --include-new added.txt s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -q '^+++ b/added.txt$' "$OUT/c1/artifact/diff.patch"
  [ "$(git diff --cached --name-only; git ls-files)" = "$before" ]
  # .vetdd is never part of the diff.
  ! grep -q '\.vetdd/' "$OUT/c1/artifact/diff.patch" || false
}

@test "a failing check-evidence is copied with its exit code, not hidden" {
  printf '7\n' > value.txt
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(tail -1 "$OUT/c1/artifact/check-evidence.txt")" = "exit 1" ]
  grep -q 's1: FAIL' "$OUT/c1/artifact/check-evidence.txt"
}

@test "the repository's absolute path is replaced with <repo> in every copied file" {
  printf 'ran in %s\n' "$REPO" >> .vetdd/evidence/s1/runs/001-before.log
  printf 'see %s/value.txt\n' "$REPO" >> "$BATS_TEST_TMPDIR/reply.md"
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  ! grep -rqF "$REPO" "$OUT" || false
  grep -q 'ran in <repo>' "$OUT/c1/evidence/s1/runs/001-before.log"
  grep -q 'see <repo>/value.txt' "$OUT/c1/artifact/reply.md"
}

@test "the undefined-imports audit log and the judged mutation copy are in; an older mutation copy is not" {
  mkdir -p src && jq -j '.files["src/dueDate.ts"].source' "$FIX_STRYKER" > src/dueDate.ts
  printf 'mkdir -p .vetdd/reports\ncp "$REPORT" .vetdd/reports/m.json\nexit "${EXIT:-0}"\n' > mrun.sh
  git add -A && git commit -q -m p && record_good_slice s1 >/dev/null 2>&1
  stub_ev s1 -- sh -c 'exit 1' >/dev/null 2>&1 || true
  jq --arg r "$REPO" '.projectRoot = $r | .config.testRunner = "command" | .config.commandRunner.command = "x" | .files["src/dueDate.ts"].mutants |= map(.status = "Killed")' "$FIX_STRYKER" > "$BATS_TEST_TMPDIR/k.json"
  REPORT="$BATS_TEST_TMPDIR/k.json" ev s1 calibration --audit mutation --mutation-report stryker-json:.vetdd/reports/m.json -- sh mrun.sh >/dev/null 2>&1
  REPORT="$BATS_TEST_TMPDIR/k.json" ev s1 calibration --audit mutation --mutation-report stryker-json:.vetdd/reports/m.json -- sh mrun.sh >/dev/null 2>&1
  local first last
  first="$(jq -r '[.runs[] | select(.audit.kind == "mutation")][0].audit.report.copy' .vetdd/evidence/s1/meta.json)"
  last="$(jq -r '[.runs[] | select(.audit.kind == "mutation")][-1].audit.report.copy' .vetdd/evidence/s1/meta.json)"
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  local seq; seq="$(jq -r '[.runs[] | select(.audit.kind == "undefined-imports")][-1].seq' .vetdd/evidence/s1/meta.json)"
  [ -f "$OUT/c1/evidence/s1/runs/$(printf '%03d' "$seq")-calibration.log" ]
  [ -f "$OUT/c1/evidence/s1/$last" ]
  [ ! -e "$OUT/c1/evidence/s1/$first" ]
}

@test "the result must pass the judge's blind check: a model name in the reply stops it (exit 4)" {
  printf 'written by Claude\n' >> "$BATS_TEST_TMPDIR/reply.md"
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 4 ]
  [[ "$output" == *"check-blind"* ]]
}

@test "usage errors: no slice, no reply, an unknown slice, an --out that exists, a bad base (exit 2), and nothing is written" {
  run JL --out "$OUT" --base HEAD s1
  [ "$status" -eq 2 ]
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD
  [ "$status" -eq 2 ]
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD nope
  [ "$status" -eq 2 ]
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base no-such-ref s1
  [ "$status" -eq 2 ]
  [ ! -e "$OUT" ]
  mkdir -p "$OUT"
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 2 ]
  [[ "$output" == *"exists"* ]]
}

@test "test mode's Close step 4 builds the layout with judge-layout.sh" {
  sed -n '/^## Close/,/^## /p' "$SCRIPTS/../modes/test.md" | grep -q 'judge-layout.sh'
}

# --- review round 1 ------------------------------------------------------------------------------

@test "a staged new file not yet committed is in the diff (Y1)" {
  printf 'staged\n' > staged.txt && git add staged.txt
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -q '^+++ b/staged.txt$' "$OUT/c1/artifact/diff.patch"
  [ "$(git diff --cached --name-only)" = staged.txt ]
}

@test "the path is replaced only as a whole path: a longer path that starts with it is kept (Y2)" {
  printf '%s2/other and %s/x\n' "$REPO" "$REPO" >> .vetdd/evidence/s1/runs/001-before.log
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -qF '2/other and <repo>/x' "$OUT/c1/evidence/s1/runs/001-before.log"
  ! grep -q '<repo>2/other' "$OUT/c1/evidence/s1/runs/001-before.log" || false
}

@test "the mutation copy sent is the one check-evidence judges: none when the latest mutation run after the final green is not usable (Y3)" {
  mkdir -p src && jq -j '.files["src/dueDate.ts"].source' "$FIX_STRYKER" > src/dueDate.ts
  printf 'mkdir -p .vetdd/reports\n[ -z "${REPORT:-}" ] || cp "$REPORT" .vetdd/reports/m.json\nexit 0\n' > mrun.sh
  git add -A && git commit -q -m p && record_good_slice s1 >/dev/null 2>&1
  jq --arg r "$REPO" '.projectRoot = $r | .config.testRunner = "command" | .config.commandRunner.command = "x" | .files["src/dueDate.ts"].mutants |= map(.status = "Killed")' "$FIX_STRYKER" > "$BATS_TEST_TMPDIR/k.json"
  REPORT="$BATS_TEST_TMPDIR/k.json" ev s1 calibration --audit mutation --mutation-report stryker-json:.vetdd/reports/m.json -- sh mrun.sh >/dev/null 2>&1
  ev s1 calibration --audit mutation --mutation-report stryker-json:.vetdd/reports/m.json -- sh mrun.sh >/dev/null 2>&1
  [ "$(jq -r '.runs[-1].audit.report.status' .vetdd/evidence/s1/meta.json)" = missing ]
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ -z "$(ls "$OUT/c1/evidence/s1/runs" | grep mutation.json)" ]
}

@test "an --out inside the repository (outside .vetdd) is refused before anything is written (Y4)" {
  run JL --out "$REPO/judge-dir" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 2 ]
  [ ! -e "$REPO/judge-dir" ]
  run JL --out "$REPO/.vetdd/judge/c" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "a check-blind that could not run is a local failure (exit 1), not 'not blind' (Y5)" {
  grep -q 'blind_rc' "$SCRIPTS/judge-layout.sh"
}

@test "a malformed meta.json fails the build instead of shipping an empty layout (Y6)" {
  jq '.runs[0] = "x"' .vetdd/evidence/s1/meta.json > m && mv m .vetdd/evidence/s1/meta.json
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 1 ] || { echo "$output"; false; }
}

@test "an untracked file whose name starts with : is taken literally (Y7)" {
  printf 'memo\n' > ':memo'
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --include-new :memo s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -qF '+++ b/:memo' "$OUT/c1/artifact/diff.patch"
}

@test "--allow-secrets passes to check-blind and to the printed judge command (Y8)" {
  printf '# password = "hunter2hunter2"\n' >> test.sh
  git add test.sh && git commit -q -m pw
  record_good_slice s2 >/dev/null 2>&1
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s2
  [ "$status" -eq 4 ] || { echo "$output"; false; }
  rm -rf "$BATS_TEST_TMPDIR/judge"
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --allow-secrets 'c1/artifact/tests/*:assignment' s2
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *'--allow-secrets c1/artifact/tests/\*:assignment'* ]] || { echo "$output"; false; }
}

@test "the mutation audit's log is not sent as a red-run log, the undefined-imports audit's is" {
  stub_ev s1 -- sh -c 'exit 1' >/dev/null 2>&1 || true
  printf 'mkdir -p .vetdd/reports\nexit 1\n' > mrun.sh && git add mrun.sh
  ev s1 calibration --audit mutation --mutation-report stryker-json:.vetdd/reports/m.json -- sh mrun.sh >/dev/null 2>&1 || true
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  local ui mu
  ui="$(jq -r '[.runs[] | select(.audit.kind == "undefined-imports")][-1].log' .vetdd/evidence/s1/meta.json)"
  mu="$(jq -r '[.runs[] | select(.audit.kind == "mutation")][-1].log' .vetdd/evidence/s1/meta.json)"
  [ -f "$OUT/c1/evidence/s1/$ui" ]
  [ ! -e "$OUT/c1/evidence/s1/$mu" ]
}

# --- review round 2 ------------------------------------------------------------------------------

@test "the temporary index lives in a private temporary directory, never at a freed name (Z1)" {
  grep -q 'mktemp -d' "$SCRIPTS/judge-layout.sh"
  ! grep -q 'rm -f "$idx"$' "$SCRIPTS/judge-layout.sh" || false
}

@test "a binary file in the diff stops the build unless named with --allow-binary (Z2)" {
  printf 'a\0b' > blob.bin && git add blob.bin
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [[ "$output" == *"blob.bin"* ]]
  [ ! -e "$OUT" ]
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --allow-binary blob.bin s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -q 'blob.bin' "$OUT/c1/artifact/diff.patch"
}

@test "an --out whose missing part climbs with .. is refused (Z3)" {
  run JL --out "$REPO/.vetdd/not-created/../../judge-dir" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 2 ]
  [ ! -e "$REPO/judge-dir" ]
  run JL --out "$BATS_TEST_TMPDIR/x/../y" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 2 ]
}

@test "a new file added with git add -f (ignored) is in the diff (Z4)" {
  mkdir -p ignored && printf 'forced\n' > ignored/forced.txt && git add -f ignored/forced.txt
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -q '^+++ b/ignored/forced.txt$' "$OUT/c1/artifact/diff.patch"
}

@test "a JSON-escaped path is replaced too, and a path that only ends with the root's name is kept (Z5)" {
  local esc; esc="$(printf '%s' "$REPO" | sed 's#/#\\/#g')"
  printf '{"cwd":"%s\\/x"} and /mnt%s/y\n' "$esc" "$REPO" >> .vetdd/evidence/s1/runs/001-before.log
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -qF '{"cwd":"<repo>\/x"}' "$OUT/c1/evidence/s1/runs/001-before.log"
  grep -qF "/mnt$REPO/y" "$OUT/c1/evidence/s1/runs/001-before.log" || grep -qF "/mnt" "$OUT/c1/evidence/s1/runs/001-before.log"
  ! grep -qF '/mnt<repo>' "$OUT/c1/evidence/s1/runs/001-before.log" || false
}

@test "the diff ignores the user's color, prefix, and textconv settings (Z7)" {
  git config color.ui always && git config diff.noprefix true
  printf 'new\n' > added.txt && git add added.txt
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -q '^+++ b/added.txt$' "$OUT/c1/artifact/diff.patch"
  ! grep -q "$(printf '\033')" "$OUT/c1/artifact/diff.patch" || false
}

@test "an unknown --allow-secrets kind is a usage error before anything is written; the printed command is shell-quoted (Z8)" {
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --allow-secrets 'c1/x:nonsense' s1
  [ "$status" -eq 2 ]
  [ ! -e "$OUT" ]
  run JL --out "$BATS_TEST_TMPDIR/it's dir" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  local cmd; cmd="$(printf '%s\n' "$output" | sed -n 's/^next: //p' | sed 's/--out <judge.json>.*//')"
  # The printed --candidates value, read back by a shell, is the directory itself.
  eval "set -- $cmd"
  local cand=""; while [ $# -gt 0 ]; do [ "$1" = --candidates ] && cand="$2"; shift; done
  # The physical path judge-layout.sh checked (the test directory may sit behind a link such as /var).
  [ "$cand" = "$(cd -P "$BATS_TEST_TMPDIR" && pwd -P)/it's dir" ] || { echo "got [$cand]"; false; }
}

@test "a check-blind that could not run is exit 1, not 4 (Y5, by behavior)" {
  local fake="$BATS_TEST_TMPDIR/fakescripts"
  cp -R "$SCRIPTS" "$fake"
  printf '#!/bin/sh\nexit 2\n' > "$fake/check-blind.sh"
  run "$fake/judge-layout.sh" --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 1 ] || { echo "$output"; false; }
}

@test "every new file going out in the diff is named on stderr" {
  printf 'new\n' > added.txt
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --include-new added.txt s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"new file in the diff: added.txt"* ]]
}

# --- PR review threads -----------------------------------------------------------------------------

@test "a staged rename into an ignored path keeps the destination in the diff, not only the removal" {
  # value.txt is tracked; move it under ignored/ in the index.
  mkdir -p ignored && git mv -f value.txt ignored/value.txt
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -q '^+++ b/ignored/value.txt$' "$OUT/c1/artifact/diff.patch"
}

@test "#56: verify mode builds its layout with judge-layout.sh --verify-artifacts, and the reply names them by their layout path" {
  local b5; b5="$(sed -n '/^### B/,/^### C/p' "$SCRIPTS/../modes/verify.md" | grep '^5\. Judge')"
  [[ "$b5" == *'judge-layout.sh'* ]]
  [[ "$b5" == *'--verify-artifacts'* ]]
  [[ "$b5" == *'artifact/verify-artifacts/'* ]]
  # Built by hand, the .claude rename and the path replacement would be skipped.
  [[ "$b5" != *'by hand'* ]]
}

# --- #28 -------------------------------------------------------------------------------------------

@test "#28: --out and everything in it are private to the user, also when the build stops not blind (exit 4)" {
  printf 'written by Claude\n' >> "$BATS_TEST_TMPDIR/reply.md"
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 4 ] || { echo "$output"; false; }
  [ "$(ls -ld "$OUT" | cut -c1-10)" = "drwx------" ]
  [ -z "$(find "$OUT" -perm -004 -o -perm -040 | head -1)" ]
}

@test "#28: an --out whose parent others could write without the sticky bit is refused; a private parent is fine" {
  # Anyone who can write a directory without the sticky bit can rename the layout away and swap in another.
  mkdir -m 777 "$BATS_TEST_TMPDIR/open"; chmod 777 "$BATS_TEST_TMPDIR/open"
  run JL --out "$BATS_TEST_TMPDIR/open/c" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [[ "$output" == *"parent"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/open/c" ]
  # A missing parent is made private to the user.
  run JL --out "$BATS_TEST_TMPDIR/new/deeper/c" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(ls -ld "$BATS_TEST_TMPDIR/new/deeper" | cut -c1-10)" = "drwx------" ]
}

@test "#28: a file:// URL and a path that ends a sentence have the repository path replaced too" {
  printf 'at file://%s/src/x.mjs:3\nran in %s.\n' "$REPO" "$REPO" >> .vetdd/evidence/s1/runs/001-before.log
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -qF 'at file://<repo>/src/x.mjs:3' "$OUT/c1/evidence/s1/runs/001-before.log"
  grep -qF 'ran in <repo>.' "$OUT/c1/evidence/s1/runs/001-before.log"
  ! grep -rqF "$REPO" "$OUT" || false
}

@test "#28: --allow-binary matches a name with non-ASCII characters" {
  printf 'a\0b' > "$(printf 'b\303\274.bin')" && git add -- "$(printf 'b\303\274.bin')"
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --allow-binary "$(printf 'b\303\274.bin')" s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "#28: --allow-binary matches a renamed binary by its new name" {
  printf 'a\0b' > old.bin && git add old.bin && git commit -qm bin
  git mv old.bin new.bin
  # Both sides leave as base85 (git diff --binary carries the removed content as the reverse patch).
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --allow-binary new.bin s1
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [[ "$output" == *"old.bin"* ]]
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --allow-binary new.bin --allow-binary old.bin s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "#28: an --allow-secrets value check-blind would refuse is a usage error before anything is written" {
  local v
  for v in 'c1/x:' 'c1/x:email,' ':email'; do
    run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --allow-secrets "$v" s1
    [ "$status" -eq 2 ] || { echo "$v: $output"; false; }
    [ ! -e "$OUT" ]
  done
}

@test "#28: a check-evidence.sh that cannot run stops the build (exit 1)" {
  local fake="$BATS_TEST_TMPDIR/fakescripts"
  cp -R "$SCRIPTS" "$fake"
  chmod -x "$fake/check-evidence.sh"
  run "$fake/judge-layout.sh" --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 1 ] || { echo "$output"; false; }
}

@test "#28: a red-run log the record names but the repository lacks stops the build (exit 1)" {
  rm .vetdd/evidence/s1/runs/001-before.log
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 1 ] || { echo "$output"; false; }
  [[ "$output" == *"001-before.log"* ]]
}

@test "#28: a staged new file removed from the working tree is skipped; a staged one is named once" {
  printf 'gone\n' > gone.txt && git add gone.txt && rm gone.txt
  printf 'kept\n' > kept.txt && git add kept.txt
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(printf '%s\n' "$output" | grep -c 'new file in the diff: kept.txt')" -eq 1 ]
  grep -q '^+++ b/kept.txt$' "$OUT/c1/artifact/diff.patch"
}

@test "#28 r1: an --out with a trailing slash is built (its parent exists)" {
  mkdir -p "$(dirname "$OUT")"
  run JL --out "$OUT/" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ -f "$OUT/c1/artifact/diff.patch" ]
}

@test "#28 r1: the layout is built at the checked physical path, not through a link another user could swap" {
  mkdir -m 700 "$BATS_TEST_TMPDIR/safe"; ln -s "$BATS_TEST_TMPDIR/safe" "$BATS_TEST_TMPDIR/link"
  local phys; phys="$(cd -P "$BATS_TEST_TMPDIR/safe" && pwd -P)"
  run JL --out "$BATS_TEST_TMPDIR/link/c" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"built $phys/c"* ]]
  [[ "$output" == *"--candidates $phys/c"* ]]
}

@test "#28 r1: under an unsafe parent nothing is created, not even the missing directories in between" {
  mkdir -m 777 "$BATS_TEST_TMPDIR/open"; chmod 777 "$BATS_TEST_TMPDIR/open"
  run JL --out "$BATS_TEST_TMPDIR/open/new/c" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [ ! -e "$BATS_TEST_TMPDIR/open/new" ]
}

@test "#28 r1: a file: URL with JSON-escaped slashes has the repository path replaced" {
  local esc; esc="$(printf '%s' "$REPO" | sed 's#/#\\/#g')"
  printf '{"u":"file:\\/\\/%s\\/x.mjs"}\n' "$esc" >> .vetdd/evidence/s1/runs/001-before.log
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -qF '"file:\/\/<repo>\/x.mjs"' "$OUT/c1/evidence/s1/runs/001-before.log"
}

# --- #35 -------------------------------------------------------------------------------------------

@test "#35: a verify script under .claude/skills/ does not stop the blind check: the directory is sent as .agent/" {
  mkdir -p .claude/skills/verify-x
  printf '#!/bin/sh\n[ "$(cat value.txt)" = "42" ]\n' > .claude/skills/verify-x/verify-a.sh
  git add .claude && git commit -qm verify
  printf '0\n' > value.txt
  ev s2 before --seam unit --oracle-version v1 --oracle-file .claude/skills/verify-x/verify-a.sh -- sh .claude/skills/verify-x/verify-a.sh >/dev/null 2>&1
  printf '42\n' > value.txt
  ev s2 after -- sh .claude/skills/verify-x/verify-a.sh >/dev/null 2>&1
  printf 'new\n' > .claude/skills/verify-x/notes.txt && git add .claude
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD~1 s2
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ -f "$OUT/c1/artifact/tests/.agent/skills/verify-x/verify-a.sh" ]
  grep -q '^+++ b/.agent/skills/verify-x/notes.txt$' "$OUT/c1/artifact/diff.patch"
  grep -q '"\.agent/skills/verify-x/verify-a\.sh"' "$OUT/c1/evidence/s2/meta.json"
  if grep -rqi 'claude' "$OUT"; then grep -rni claude "$OUT"; false; fi
  [ -z "$(find "$OUT" -iname '*claude*')" ]
}

@test "#35: test mode takes a surface slice's red as before while the fix is not in the tree, unfix once it is" {
  local l; l="$(grep -F 'another surface than the agreed unit seam' "$SCRIPTS/../modes/test.md")"
  [[ "$l" == *'as `before` while the fix is not in the tree'* ]]
  [[ "$l" == *'`calibrate.sh unfix` once it is'* ]]
}

@test "#35: verify mode warns that Stryker does not link a node_modules that is itself a link" {
  grep -q 'node_modules.*symbolic link\|symbolic link.*node_modules' "$SCRIPTS/../modes/verify.md"
}

@test "#35: the rubric's Layout says the author's tool directory is sent as .agent/" {
  grep -q '\.agent/' "$SCRIPTS/../references/final-judge-rubric.md"
}

@test "#35 r1: the real final rubric passes the judge's blind check (judge.sh copies it into the judge's input)" {
  mkdir -p "$BATS_TEST_TMPDIR/rb" && cp "$SCRIPTS/../references/final-judge-rubric.md" "$BATS_TEST_TMPDIR/rb/rubric.md"
  run "$SCRIPTS/check-blind.sh" "$BATS_TEST_TMPDIR/rb" --profile judge
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "#35 r1: a removed line naming .claude/ in the diff is renamed too" {
  printf '.claude/\n' >> .gitignore && git add .gitignore && git commit -qm ignore
  sed -i.bak '$d' .gitignore && rm -f .gitignore.bak
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -qx -- '-.agent/' "$OUT/c1/artifact/diff.patch"
}

@test "#35 r2: when .agent is taken, .claude is sent under a free name, so two oracle files never become one" {
  mkdir -p .claude/x .agent/x
  printf 'same\n' > .claude/x/t.sh; printf 'same\n' > .agent/x/t.sh
  git add -f .claude .agent && git commit -qm both
  printf '0\n' > value.txt
  ev s3 before --seam unit --oracle-version v1 --oracle-file test.sh --oracle-file .claude/x/t.sh --oracle-file .agent/x/t.sh -- sh test.sh >/dev/null 2>&1
  printf '42\n' > value.txt
  ev s3 after -- sh test.sh >/dev/null 2>&1
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s3
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ -f "$OUT/c1/artifact/tests/.agent/x/t.sh" ]
  [ -f "$OUT/c1/artifact/tests/.agent2/x/t.sh" ]
  grep -q '"\.agent/x/t\.sh"' "$OUT/c1/evidence/s3/meta.json"
  grep -q '"\.agent2/x/t\.sh"' "$OUT/c1/evidence/s3/meta.json"
}

@test "#35 r2: different names under .claude/ and .agent/ build, each under its own name" {
  mkdir -p .claude .agent && printf 'a\n' > .claude/x.sh && printf 'b\n' > .agent/y.sh && git add .claude .agent
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -q '^+++ b/.agent/y.sh$' "$OUT/c1/artifact/diff.patch"
  grep -q '^+++ b/.agent2/x.sh$' "$OUT/c1/artifact/diff.patch"
}

@test "#35 r2: a removed .agent/ line next to an added .claude/ line stays two different names" {
  printf '.agent/\n' >> .gitignore && git add .gitignore && git commit -qm ignore
  sed -i.bak 's#^\.agent/$#.claude/#' .gitignore && rm -f .gitignore.bak
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -qx -- '-.agent/' "$OUT/c1/artifact/diff.patch"
  grep -qx -- '+.agent2/' "$OUT/c1/artifact/diff.patch"
}

@test "#35 r2: an unset HOME does not stop the build" {
  run env -u HOME "$SCRIPTS/judge-layout.sh" --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "#35 r2: a HOME in a shared place (/var) is not replaced" {
  printf 'cache in /var/cache\n' >> .vetdd/evidence/s1/runs/001-before.log
  HOME=/var run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -qF 'cache in /var/cache' "$OUT/c1/evidence/s1/runs/001-before.log"
}

@test "#35 r1: the user's home directory is replaced with <home> (a .claude path under it no longer stops the build)" {
  local home; home="$(cd -P "$HOME" && pwd -P)"
  printf 'ran %s/.claude/skills/vetdd/scripts/evidence.sh\n' "$HOME" >> .vetdd/evidence/s1/runs/001-before.log
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -qF 'ran <home>/.agent/skills/vetdd/scripts/evidence.sh' "$OUT/c1/evidence/s1/runs/001-before.log"
  if grep -rqF "$home/" "$OUT"; then grep -rnF "$home/" "$OUT"; false; fi
}

@test "#35 r1: verify mode's node_modules link survives a sandbox reused for the next mutant (ln -sfn)" {
  grep -q 'ln -sfn ../../node_modules node_modules' "$SCRIPTS/../modes/verify.md"
}

# --- Phase 6 swarm ---------------------------------------------------------------------------------

@test "a swarm worker's worktree path (<repo>.vetdd-wt/<slice>) in a log is replaced with <repo>" {
  printf ' RUN  v5 %s.vetdd-wt/s1\nat %s.vetdd-wt/s1/src/x.ts:3\n' "$REPO" "$REPO" >> .vetdd/evidence/s1/runs/001-before.log
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -qx ' RUN  v5 <repo>' "$OUT/c1/evidence/s1/runs/001-before.log"
  grep -qx 'at <repo>/src/x.ts:3' "$OUT/c1/evidence/s1/runs/001-before.log"
  if grep -rqF "vetdd-wt" "$OUT"; then grep -rnF vetdd-wt "$OUT"; false; fi
}

@test "a worktree path ending a sentence keeps its period, and the bare <repo>.vetdd-wt is replaced too" {
  printf 'ran in %s.vetdd-wt/s1.\ncd %s.vetdd-wt\n' "$REPO" "$REPO" >> .vetdd/evidence/s1/runs/001-before.log
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -qx 'ran in <repo>.' "$OUT/c1/evidence/s1/runs/001-before.log"
  if grep -rqF "vetdd-wt" "$OUT"; then grep -rnF vetdd-wt "$OUT"; false; fi
}

# --- usage triage ----------------------------------------------------------------------------------

@test "a product diff with variant or baseline builds; a model word needs --allow-words, which the printed command repeats" {
  printf '<Button variant="primary" />\n.x { align-items: baseline; }\n' > ui.tsx && git add ui.tsx
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf 'import OpenAI from "openai";\n' > llm.ts && git add llm.ts
  run JL --out "$OUT.2" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 4 ]
  run JL --out "$OUT.3" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --allow-words 'c1/artifact/diff.patch:openai' s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"--allow-words"*"openai"* ]]
}

@test "r2: a malformed --allow-words is a usage error before anything is written" {
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --allow-words 'foo' s1
  [ "$status" -eq 2 ]
  [ ! -e "$OUT" ]
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --allow-words 'c1/*:notaword' s1
  [ "$status" -eq 2 ]
  [ ! -e "$OUT" ]
}

# --- #28: untracked new files leave only when named -------------------------------------------------

@test "#28 s1: an untracked new file not named with --include-new stops the build (exit 2), nothing written, the exact flags printed" {
  printf 'new\n' > added.txt
  printf 'memo\n' > 'my notes.txt'
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [ ! -e "$OUT" ]
  [[ "$output" == *"added.txt"* ]]
  [[ "$output" == *"--include-new added.txt"* ]]
  [[ "$output" == *'--include-new my\ notes.txt'* ]]
}

@test "#28 s2: an untracked new file named with --include-new is in the diff and named on stderr" {
  printf 'new\n' > added.txt
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --include-new added.txt s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -q '^+++ b/added.txt$' "$OUT/c1/artifact/diff.patch"
  [[ "$output" == *"new file in the diff: added.txt"* ]]
  # The printed judge command does not need it: it reads the built directory.
  [[ "$output" != *'judge.sh'*'--include-new'* ]]
}

@test "#28 s3: a staged new file (git add) goes without --include-new" {
  printf 'staged\n' > staged.txt && git add staged.txt
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -q '^+++ b/staged.txt$' "$OUT/c1/artifact/diff.patch"
}

@test "#28 s4: an untracked oracle file of a slice goes without --include-new" {
  printf '#!/bin/sh\n[ "$(cat value.txt)" = "42" ]\n' > t2.sh
  printf '0\n' > value.txt
  ev s2 before --seam unit --oracle-version v1 --oracle-file t2.sh -- sh t2.sh >/dev/null 2>&1
  printf '42\n' > value.txt
  ev s2 after -- sh t2.sh >/dev/null 2>&1
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s2
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -q '^+++ b/t2.sh$' "$OUT/c1/artifact/diff.patch"
}

@test "#28 s5: --include-new naming a path that is not an untracked new file is a usage error, nothing written" {
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --include-new value.txt s1
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [ ! -e "$OUT" ]
  [[ "$output" == *"value.txt"* ]]
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --include-new nothere.txt s1
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [ ! -e "$OUT" ]
}

@test "#28 s6: an ignored file and files under .vetdd/ never need --include-new" {
  mkdir -p ignored && printf 'x\n' > ignored/x.txt
  printf 'note\n' > .vetdd/note.txt
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  ! grep -q 'ignored/x.txt' "$OUT/c1/artifact/diff.patch" || false
}

@test "#28 s7: a control character in an untracked name is not echoed raw" {
  printf 'x\n' > "$(printf 'bad\033[31mname')"
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [[ "$output" != *$'\033'* ]]
}

@test "#28 r1: an intent-to-add file (git add -N) is not staged content: it needs --include-new" {
  printf 'secret\n' > notes.txt && git add -N notes.txt
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [[ "$output" == *"--include-new notes.txt"* ]]
  [ ! -e "$OUT" ]
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --include-new notes.txt s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -q '^+++ b/notes.txt$' "$OUT/c1/artifact/diff.patch"
}

@test "#28 r1: a file of HEAD only removed from the index (git rm --cached) is not a new file" {
  git rm -q --cached sub/keep.txt
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "#28 r1: --include-new refuses a .env file, which may hold secrets" {
  printf 'K=v\n' > .env.local
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --include-new .env.local s1
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [[ "$output" == *".env.local"* ]]
  [ ! -e "$OUT" ]
}

@test "#28 r2: a .env file never goes, staged (even with git add -f) or not, whatever its case; nothing written" {
  printf 'DB_PASSWORD=x\n' > .env && git add -f .env
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [[ "$output" == *".env"* ]]
  [ ! -e "$OUT" ]
  git rm -q --cached .env && rm .env
  printf 'K=v\n' > .ENV.local
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [[ "$output" != *"--include-new .ENV.local"* ]]
  [[ "$output" != *"git add it"* ]]
  [ ! -e "$OUT" ]
}

@test "#28 r2: an example env file (.env.example, .env.sample, .env.template) goes like any product file" {
  printf 'K=\n' > .env.example && git add .env.example
  printf 'K=\n' > .env.sample
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --include-new .env.sample s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -q '^+++ b/.env.example$' "$OUT/c1/artifact/diff.patch"
  grep -q '^+++ b/.env.sample$' "$OUT/c1/artifact/diff.patch"
}

@test "#28 r2: many untracked files are listed up to 20, with the count of the rest and a hint to ignore them" {
  mkdir -p build && for i in $(seq 1 30); do printf 'x\n' > "build/f$i.txt"; done
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [ "$(printf '%s' "$output" | grep -o -- '--include-new' | wc -l | tr -d ' ')" -eq 20 ]
  [[ "$output" == *"10 more"* ]]
  [[ "$output" == *".gitignore"* ]]
}

@test "#28 r3: an ignored .env recorded as an oracle file stops the build before anything is copied" {
  printf '.env\n' >> .gitignore && git add .gitignore && git commit -qm ignore-env
  printf '#!/bin/sh\n[ "$(cat value.txt)" = "42" ]\n' > .env
  printf '0\n' > value.txt
  ev s2 before --seam unit --oracle-version v1 --oracle-file .env -- sh .env >/dev/null 2>&1
  printf '42\n' > value.txt
  ev s2 after -- sh .env >/dev/null 2>&1
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s2
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [[ "$output" == *".env"* ]]
  [ ! -e "$OUT" ]
}

@test "#28 r3: a .env committed between --base and HEAD, or a tracked .env changed, stops the build" {
  local base; base="$(git rev-parse HEAD)"
  printf 'K=v\n' > .env && git add .env && git commit -qm env
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base "$base" s1
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [[ "$output" == *".env"* ]]
  [ ! -e "$OUT" ]
  printf 'K=w\n' > .env
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [ ! -e "$OUT" ]
}

@test "review r3: a malformed meta.json stops the build as malformed (exit 1), never as an unnamed oracle file to delete" {
  printf '#!/bin/sh\n[ "$(cat value.txt)" = "42" ]\n' > t2.sh
  printf '0\n' > value.txt
  ev s2 before --seam unit --oracle-version v1 --oracle-file t2.sh -- sh t2.sh >/dev/null 2>&1
  printf '42\n' > value.txt
  ev s2 after -- sh t2.sh >/dev/null 2>&1
  printf '{' > .vetdd/evidence/s2/meta.json
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s2
  [ "$status" -eq 1 ] || { echo "$output"; false; }
  [[ "$output" == *malformed* ]]
  [[ "$output" != *--include-new* ]]
  [ ! -e "$OUT" ]
  [ -f t2.sh ]
}

@test "review r3 round 2: a record whose oracle or oracle files are the wrong shape also stops as malformed (exit 1)" {
  printf '#!/bin/sh\n[ "$(cat value.txt)" = "42" ]\n' > t2.sh
  printf '0\n' > value.txt
  ev s2 before --seam unit --oracle-version v1 --oracle-file t2.sh -- sh t2.sh >/dev/null 2>&1
  printf '42\n' > value.txt
  ev s2 after -- sh t2.sh >/dev/null 2>&1
  cp .vetdd/evidence/s2/meta.json "$BATS_TEST_TMPDIR/good.json"
  for broken in '.oracle = "x"' '.oracle.files = [1]' '.oracle.files = "x"' '.oracle.files = [{"path": 1}]' '.oracle.files = false' '.runs = {}' '.runs = [1]' '.runs[0].oracle.files = [1]' '.runs[0].log = "runs/001-before.log\nO\tx"' '.runs[0].seq = "1"' '.oracle.files[0].path = "t2\u0001.sh"' 'null' 'empty' '., .'; do
    jq "$broken" "$BATS_TEST_TMPDIR/good.json" > .vetdd/evidence/s2/meta.json
    run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s2
    [ "$status" -eq 1 ] || { echo "$broken: $output"; false; }
    [[ "$output" == *malformed* ]]
    [ ! -e "$OUT" ]
  done
}

@test "pr52 r7: an oracle path with a format character evidence.sh accepts (ZWNJ, in the C locale) is not malformed" {
  export LC_ALL=C
  f="$(printf 't\342\200\214.sh')"
  printf '#!/bin/sh\n[ "$(cat value.txt)" = "42" ]\n' > "$f"
  printf '0\n' > value.txt
  ev s2 before --seam unit --oracle-version v1 --oracle-file "$f" -- sh "$f" >/dev/null 2>&1
  printf '42\n' > value.txt
  ev s2 after -- sh "$f" >/dev/null 2>&1
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s2
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "#63: a new oracle file that .gitignore matches is in the diff, not only in artifact/tests" {
  mkdir -p ignored && printf '#!/bin/sh\n[ "$(cat value.txt)" = "42" ]\n' > ignored/t2.sh
  printf '0\n' > value.txt
  ev s2 before --seam unit --oracle-version v1 --oracle-file ignored/t2.sh -- sh ignored/t2.sh
  printf '42\n' > value.txt
  ev s2 after -- sh ignored/t2.sh
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s2
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  cmp -s "$OUT/c1/artifact/tests/ignored/t2.sh" ignored/t2.sh
  grep -q '^+++ b/ignored/t2.sh$' "$OUT/c1/artifact/diff.patch" || { cat "$OUT/c1/artifact/diff.patch"; false; }
  [[ "$output" == *"new file in the diff: ignored/t2.sh"* ]]
  # Another ignored file stays out.
  printf 'x\n' > ignored/other.txt
  run JL --out "$BATS_TEST_TMPDIR/judge2/candidates" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s2
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  ! grep -q 'ignored/other.txt' "$BATS_TEST_TMPDIR/judge2/candidates/c1/artifact/diff.patch" || false
}

@test "#63: an ignored oracle file that HEAD already tracks is not listed as new" {
  mkdir -p ignored && printf '#!/bin/sh\n[ "$(cat value.txt)" = "42" ]\n' > ignored/t3.sh
  git add -f ignored/t3.sh && git commit -q -m t3
  printf '0\n' > value.txt
  ev s3 before --seam unit --oracle-version v1 --oracle-file ignored/t3.sh -- sh ignored/t3.sh
  printf '42\n' > value.txt
  ev s3 after -- sh ignored/t3.sh
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s3
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" != *"new file in the diff: ignored/t3.sh"* ]] || { echo "$output"; false; }
}

@test "#63 r1: an ignored .env recorded as an oracle file is named once in the refusal" {
  printf '.env\n' >> .gitignore && git add .gitignore && git commit -qm ignore-env
  printf '#!/bin/sh\n[ "$(cat value.txt)" = "42" ]\n' > .env
  printf '0\n' > value.txt
  ev s2 before --seam unit --oracle-version v1 --oracle-file .env -- sh .env >/dev/null 2>&1
  printf '42\n' > value.txt
  ev s2 after -- sh .env >/dev/null 2>&1
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s2
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [ "$(printf '%s\n' "$output" | grep 'never goes to the judge:' | sed 's/.*judge://')" = " .env" ] || { echo "$output"; false; }
}

@test "#63 r1: a new oracle file that ls-files cannot list (behind a symbolic link) stops the build" {
  mkdir -p ignored && printf '#!/bin/sh\n[ "$(cat value.txt)" = "42" ]\n' > ignored/t2.sh
  printf '0\n' > value.txt
  ev s2 before --seam unit --oracle-version v1 --oracle-file ignored/t2.sh -- sh ignored/t2.sh
  printf '42\n' > value.txt
  ev s2 after -- sh ignored/t2.sh
  # The record now names the file through a link: git lists nothing beyond a symbolic link.
  ln -s ignored lnk
  local m=.vetdd/evidence/s2/meta.json
  jq '(.. | objects | select(has("path")) | .path) |= sub("^ignored/"; "lnk/")' "$m" > "$m.new" && mv "$m.new" "$m"
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --include-new lnk s2
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [[ "$output" == *"lnk/t2.sh"*"git does not list it"* ]] || { echo "$output"; false; }
  [ ! -e "$OUT" ]
}

# A record edited by hand (tamper): the oracle path is rewritten after the runs.
ignored_oracle_slice() {
  mkdir -p ignored && printf '#!/bin/sh\n[ "$(cat value.txt)" = "42" ]\n' > ignored/t2.sh
  printf '0\n' > value.txt
  ev s2 before --seam unit --oracle-version v1 --oracle-file ignored/t2.sh -- sh ignored/t2.sh >/dev/null 2>&1
  printf '42\n' > value.txt
  ev s2 after -- sh ignored/t2.sh >/dev/null 2>&1
}
rewrite_oracle_path() {
  local m=.vetdd/evidence/s2/meta.json
  jq --arg p "$1" '(.. | objects | select(has("path")) | .path) |= $p' "$m" > "$m.new" && mv "$m.new" "$m"
}

@test "#63 r2: an oracle path that is a directory lists none of the ignored files under it" {
  ignored_oracle_slice
  printf 'x\n' > ignored/other.txt
  rewrite_oracle_path ignored
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s2
  [ "$status" -eq 1 ] || { echo "$output"; false; }
  [[ "$output" != *"--include-new"* ]] || { echo "$output"; false; }
  [[ "$output" != *"git does not list it"* ]] || { echo "$output"; false; }
  [[ "$output" != *"ignored/other.txt"* ]] || { echo "$output"; false; }
}

@test "#63 r2, #66: an oracle path outside the repository (../) is refused when the record is read, not as a file git does not list" {
  ignored_oracle_slice
  cp ignored/t2.sh "$BATS_TEST_TMPDIR/outside.sh"
  rewrite_oracle_path ../outside.sh
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s2
  [ "$status" -eq 1 ] || { echo "$output"; false; }
  [[ "$output" == *"../outside.sh"*"not a plain path"* ]] || { echo "$output"; false; }
  [[ "$output" != *"git does not list it"* ]] || { echo "$output"; false; }
  [ ! -e "$OUT" ]
}

@test "#66: an oracle path with //, ./ or ../ is refused when the record is read (exit 1), before any other check, nothing written" {
  printf '.env\n' >> .gitignore && git add .gitignore && git commit -qm ignore-env
  ignored_oracle_slice
  mkdir -p cfg && printf 'K=v\n' > cfg/.env
  local p
  for p in ignored//t2.sh ./ignored/t2.sh ignored/./t2.sh ignored/../ignored/t2.sh /ignored/t2.sh ignored/ cfg//.env ./.env ''; do
    rewrite_oracle_path "$p"
    run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s2
    [ "$status" -eq 1 ] || { echo "$p: $output"; false; }
    [[ "$output" == *"not a plain path"* ]] || { echo "$p: $output"; false; }
    [[ "$output" != *"--include-new"* ]] || { echo "$p: $output"; false; }
    [[ "$output" != *"git does not list it"* ]] || { echo "$p: $output"; false; }
    [[ "$output" != *"never goes to the judge"* ]] || { echo "$p: $output"; false; }
    [ ! -e "$OUT" ]
  done
}

@test "#63 r3: an oracle file tracked inside a submodule (gitlink) still builds" {
  mkdir -p nested && git -C nested init -q
  printf '#!/bin/sh\n[ "$(cat value.txt)" = "42" ]\n' > nested/t.sh
  git -C nested add t.sh && git -C nested -c user.name=t -c user.email=t@t commit -qm t
  git add nested 2>/dev/null && git commit -qm gitlink
  printf '0\n' > value.txt
  run ev s2 before --seam unit --oracle-version v1 --oracle-file nested/t.sh -- sh nested/t.sh
  [ "$status" -eq 0 ] || skip "evidence.sh refuses an oracle file in a submodule: $output"
  printf '42\n' > value.txt
  ev s2 after -- sh nested/t.sh
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s2
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "#63 r3: on a case-insensitive checkout, a tracked oracle file spelled in another case on disk still builds" {
  mkdir -p Tests && printf '#!/bin/sh\n[ "$(cat value.txt)" = "42" ]\n' > Tests/a.sh
  git add Tests/a.sh && git commit -qm upper
  [ -e tests/a.sh ] || skip "the file system is case-sensitive"
  mv Tests tmpdir-case && mv tmpdir-case tests
  printf '0\n' > value.txt
  ev s2 before --seam unit --oracle-version v1 --oracle-file tests/a.sh -- sh tests/a.sh
  printf '42\n' > value.txt
  ev s2 after -- sh tests/a.sh
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s2
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "PR80: an --allow-words error is printed without control characters" {
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --allow-words $'c1/*:\033[31mred' s1
  [ "$status" -eq 2 ]
  [[ "$output" != *$'\033'* ]] || { printf '%s' "$output" | od -c | head; false; }
}

@test "PR80: a new line in --allow-words is refused on one line that names the script" {
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --allow-words $'c1/*:openai\nfake: line' s1
  [ "$status" -eq 2 ]
  [ "$output" = "judge-layout.sh: --allow-words has a control character or a new line" ] || { printf '%s' "$output" | od -c; false; }
}

@test "PR80: die filters what it prints (a C1 control that the C locale's [[:cntrl:]] lets through)" {
  LC_ALL=C run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --allow-words $'c1/*:\xc2\x9b31mred' s1
  [ "$status" -eq 2 ]
  [[ "$output" == *"is not a word"* ]] || { echo "$output"; false; }
  [[ "$output" != *$'\xc2\x9b'* ]] || { printf '%s' "$output" | od -c | head; false; }
}

# --- #56, #28, #36, #18: verify artifacts, path replacement, the .claude rename, verify docs ------

VERIFY_MD="$BATS_TEST_DIRNAME/../skills/vetdd/modes/verify.md"

@test "#56: --verify-artifacts copies the text artifacts under artifact/verify-artifacts/, paths replaced; a binary one stays and is named" {
  mkdir -p .vetdd/artifacts/due/t1/sub .vetdd/artifacts/other
  printf 'due: 2026-03-30\nran in %s\n' "$REPO" > .vetdd/artifacts/due/t1/stdout.txt
  printf '0\n' > .vetdd/artifacts/due/t1/sub/exit-code
  printf 'a\0b' > .vetdd/artifacts/due/t1/shot.png
  printf 'x\n' > .vetdd/artifacts/other/o.txt
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --verify-artifacts .vetdd/artifacts/due/t1 s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  local V="$OUT/c1/artifact/verify-artifacts"
  grep -qx 'ran in <repo>' "$V/due/t1/stdout.txt"
  cmp -s "$V/due/t1/sub/exit-code" .vetdd/artifacts/due/t1/sub/exit-code
  [ ! -e "$V/due/t1/shot.png" ]
  [[ "$output" == *"not text"*".vetdd/artifacts/due/t1/shot.png"* ]] || { echo "$output"; false; }
  [ ! -e "$V/other" ]
  # A single file, and the whole directory.
  run JL --out "$OUT.2" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --verify-artifacts .vetdd/artifacts/other/o.txt s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ -f "$OUT.2/c1/artifact/verify-artifacts/other/o.txt" ]
  [ ! -e "$OUT.2/c1/artifact/verify-artifacts/due" ]
  run JL --out "$OUT.3" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --verify-artifacts .vetdd/artifacts s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ -f "$OUT.3/c1/artifact/verify-artifacts/other/o.txt" ]
  [ -f "$OUT.3/c1/artifact/verify-artifacts/due/t1/stdout.txt" ]
  # Without the flag, none goes.
  [ ! -e "$OUT/c1/artifact/verify-artifacts/other" ]
}

@test "#56: --verify-artifacts takes only a plain path under .vetdd/artifacts/ that exists (exit 2, nothing written)" {
  mkdir -p .vetdd/artifacts/due "$BATS_TEST_TMPDIR/elsewhere" && printf 'x\n' > .vetdd/artifacts/due/a.txt
  ln -s "$BATS_TEST_TMPDIR/elsewhere" .vetdd/artifacts/lnk
  local p
  for p in value.txt .vetdd/evidence/s1 .vetdd/artifacts/nothere .vetdd/artifacts/../evidence/s1 .vetdd/artifacts//due \
           ./.vetdd/artifacts/due .vetdd/artifacts/due/ "$REPO/.vetdd/artifacts/due" .vetdd/artifactsX .vetdd/artifacts/lnk ''; do
    run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --verify-artifacts "$p" s1
    [ "$status" -eq 2 ] || { echo "[$p]: $output"; false; }
    [[ "$output" == *"--verify-artifacts"*".vetdd/artifacts/"* ]] || { echo "[$p]: $output"; false; }
    [ ! -e "$OUT" ]
  done
}

@test "#56: a symbolic link or a .env file among the verify artifacts stops the build (exit 2, nothing written)" {
  mkdir -p .vetdd/artifacts/due && printf 'x\n' > .vetdd/artifacts/due/a.txt
  ln -s "$REPO/value.txt" .vetdd/artifacts/due/link.txt
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --verify-artifacts .vetdd/artifacts/due s1
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [[ "$output" == *"link.txt"* ]]
  [ ! -e "$OUT" ]
  rm .vetdd/artifacts/due/link.txt
  printf 'K=v\n' > .vetdd/artifacts/due/.env
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --verify-artifacts .vetdd/artifacts/due s1
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [[ "$output" == *".vetdd/artifacts/due/.env"* ]]
  [ ! -e "$OUT" ]
}

@test "#56: the verify artifacts pass the same rename and blind check: .claude in them goes as .agent, a model name stops it (exit 4)" {
  mkdir -p .vetdd/artifacts/due/t1
  printf 'ran .claude/skills/verify-x/scripts/verify-due.sh\n' > .vetdd/artifacts/due/t1/cmd.txt
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --verify-artifacts .vetdd/artifacts/due s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -qx 'ran .agent/skills/verify-x/scripts/verify-due.sh' "$OUT/c1/artifact/verify-artifacts/due/t1/cmd.txt"
  printf 'written by Claude\n' >> .vetdd/artifacts/due/t1/cmd.txt
  run JL --out "$OUT.2" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --verify-artifacts .vetdd/artifacts/due s1
  [ "$status" -eq 4 ] || { echo "$output"; false; }
}

@test "#56: verify mode's audits say what a config change with no runtime code records: the notes, citing the A.4 calibration red" {
  local a; a="$(sed -n '/^### B/,/^### C/p' "$VERIFY_MD" | grep -i 'no runtime code')"
  [[ "$a" == *'--kind mutation --not-applicable'* ]] || { echo "$a"; false; }
  [[ "$a" == *'A.4'* ]]
}

@test "#28: a repository path right after a color code, a one-letter option (-I, -L), or an escaped newline is replaced" {
  printf '\033[2m%s/src/x.ts\033[22m\ncc -I%s/include -L%s/lib\n{"m":"line\\n%s/src/y.ts","c":"\\u001b[31m%s/z.ts"}\n' \
    "$REPO" "$REPO" "$REPO" "$REPO" "$REPO" >> .vetdd/evidence/s1/runs/001-before.log
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  local log="$OUT/c1/evidence/s1/runs/001-before.log"
  if grep -qF "$REPO" "$log"; then grep -nF "$REPO" "$log"; false; fi
  grep -qF "$(printf '\033[2m<repo>/src/x.ts')" "$log"
  grep -qF 'cc -I<repo>/include -L<repo>/lib' "$log"
  grep -qF '"line\n<repo>/src/y.ts"' "$log"
  grep -qF '"\u001b[31m<repo>/z.ts"' "$log"
}

@test "#28: a repository path at the start of a removed line of the diff is replaced, as on an added one" {
  printf '%s/old\nkeep\n' "$REPO" > paths.txt && git add paths.txt && git commit -qm paths
  printf '%s/new\nkeep\n' "$REPO" > paths.txt
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -qx -- '-<repo>/old' "$OUT/c1/artifact/diff.patch" || { cat "$OUT/c1/artifact/diff.patch"; false; }
  grep -qx -- '+<repo>/new' "$OUT/c1/artifact/diff.patch"
}

@test "#28: a percent-encoded file:// URL of the repository (a space and a non-ASCII name) is replaced" {
  command -v node >/dev/null 2>&1 || skip "node is not installed"
  local new="$BATS_TEST_TMPDIR/my repo $(printf '\303\251')"
  mv "$REPO" "$new" && cd "$new"
  local href; href="$(node -e 'console.log(require("url").pathToFileURL(process.argv[1]).href)' "$(pwd -P)")"
  [[ "$href" == *%20* ]] || { echo "$href"; false; }
  printf 'at %s/src/x.mjs:3\n' "$href" >> .vetdd/evidence/s1/runs/001-before.log
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -qx 'at file://<repo>/src/x.mjs:3' "$OUT/c1/evidence/s1/runs/001-before.log" \
    || { cat "$OUT/c1/evidence/s1/runs/001-before.log"; false; }
}

@test "#28: an oracle path with a .git component in any case is refused when the record is read (exit 1), nothing copied" {
  ignored_oracle_slice
  local p
  for p in .GIT/config .git/config sub/.Git/x; do
    rewrite_oracle_path "$p"
    run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s2
    [ "$status" -eq 1 ] || { echo "$p: $output"; false; }
    [[ "$output" == *"not a plain path"* ]] || { echo "$p: $output"; false; }
    [ ! -e "$OUT" ]
  done
}

@test "#28: an --allow-secrets glob names paths under c1/artifact/ or c1/evidence/ (c*/ for an arena lane), never the whole layout" {
  local v
  for v in '*:email' '*' 'c1/*:email' 'c1/artifact/*:email' 'c1/evidence/**:email' 'artifact/tests/*:email' \
           'c2/artifact/tests/*:email' '**/tests/*:email' 'c1/other/x:email' 'c1/artifact/?*:email' 'c1/artifact/*/*:email' \
           'c1/artifact/[!.]*:email' 'c1/evidence/?/runs/*:email' 'c1/artifact/tests*:email' 'c*/artifact/*/x:email' \
           'c*/artifact/tests/*:email'; do
    run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --allow-secrets "$v" s1
    [ "$status" -eq 2 ] || { echo "$v: $output"; false; }
    [[ "$output" == *"--allow-secrets"* ]] || { echo "$v: $output"; false; }
    [ ! -e "$OUT" ]
  done
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --allow-secrets 'c1/artifact/tests/*:email' \
    --allow-secrets 'c1/artifact/diff.patch:email' --allow-secrets 'c1/evidence/s1/runs/*:email' s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  # c*/ is an arena lane's form (arena-layout.sh passes it on): only with --lane, where * would otherwise
  # reach as deep as it likes into one label's layout.
  run JL --lane --before-close --out "$OUT.2" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --allow-secrets 'c*/artifact/tests/*:email' s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "#36: an --allow-secrets or --allow-words glob naming .claude is renamed with the directory, in the printed command too" {
  mkdir -p .claude/x
  printf '#!/bin/sh\n# password = "hunter2hunter2"\n# import OpenAI from "openai"\n[ "$(cat value.txt)" = "42" ]\n' > .claude/x/t.sh
  git add -f .claude && git commit -qm t
  printf '0\n' > value.txt
  ev s3 before --seam unit --oracle-version v1 --oracle-file .claude/x/t.sh -- sh .claude/x/t.sh >/dev/null 2>&1
  printf '42\n' > value.txt
  ev s3 after -- sh .claude/x/t.sh >/dev/null 2>&1
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD \
    --allow-secrets 'c1/artifact/tests/.claude/*:assignment' --allow-words 'c1/artifact/tests/.claude/*:openai' s3
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ -f "$OUT/c1/artifact/tests/.agent/x/t.sh" ]
  [[ "$output" == *'--allow-secrets c1/artifact/tests/.agent/\*:assignment'* ]] || { echo "$output"; false; }
  [[ "$output" == *'--allow-words c1/artifact/tests/.agent/\*:openai'* ]] || { echo "$output"; false; }
}

@test "#36: a name taken in another case (.AGENT/) counts as taken: .claude goes as .agent2" {
  mkdir -p .claude .AGENT && printf 'a\n' > .claude/x.sh && printf 'b\n' > .AGENT/y.sh && git add .claude .AGENT
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -q '^+++ b/.AGENT/y.sh$' "$OUT/c1/artifact/diff.patch"
  grep -q '^+++ b/.agent2/x.sh$' "$OUT/c1/artifact/diff.patch" || { cat "$OUT/c1/artifact/diff.patch"; false; }
}

@test "#36: a file named .agent (nothing after it) counts as taken" {
  printf 'a\n' > .agent && mkdir -p .claude && printf 'b\n' > .claude/x.sh && git add .agent .claude
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -q '^+++ b/.agent$' "$OUT/c1/artifact/diff.patch"
  grep -q '^+++ b/.agent2/x.sh$' "$OUT/c1/artifact/diff.patch" || { cat "$OUT/c1/artifact/diff.patch"; false; }
}

@test "#36: an --out named .claude is built there, not renamed; an --out named .agent does not take the name" {
  run JL --out "$BATS_TEST_TMPDIR/j/.claude" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ -f "$BATS_TEST_TMPDIR/j/.claude/c1/artifact/diff.patch" ]
  mkdir -p .claude && printf 'b\n' > .claude/x.sh && git add .claude
  run JL --out "$BATS_TEST_TMPDIR/k/.agent" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -q '^+++ b/.agent/x.sh$' "$BATS_TEST_TMPDIR/k/.agent/c1/artifact/diff.patch"
}

@test "#36: a .claude at the end of a path or of a sentence is renamed too" {
  printf 'config in %s/.claude\nsee .claude.\n' "$HOME" >> .vetdd/evidence/s1/runs/001-before.log
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -qx 'config in <home>/.agent' "$OUT/c1/evidence/s1/runs/001-before.log"
  grep -qx 'see .agent.' "$OUT/c1/evidence/s1/runs/001-before.log"
}

@test "#36: a HOME in another shared place (/usr) is not replaced" {
  printf 'ran /usr/bin/env\n' >> .vetdd/evidence/s1/runs/001-before.log
  HOME=/usr run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -qx 'ran /usr/bin/env' "$OUT/c1/evidence/s1/runs/001-before.log"
}

@test "#18: the dead surface audit expects infrastructure_error, fixes a script that reads a stopped app as target_failure, and restarts the app before integrated" {
  local d; d="$(grep 'Dead surface' "$VERIFY_MD")"
  [[ "$d" == *'infrastructure_error'* ]] || { echo "$d"; false; }
  [[ "$d" == *'target_failure'* ]]
  [[ "$d" == *'doctor.sh'* ]]
  [[ "$d" == *'integrated'* ]]
  [[ "$d" == *'must not end `pass`'* ]]
}

@test "#18: the mutation item readies the Stryker config (.stryker-tmp/ ignored) before step 1, and a wrapper the A.4 calibration lacked takes a new oracle version" {
  local m; m="$(grep -- '- \*\*Mutation\.\*\*' "$VERIFY_MD")"
  [[ "$m" == *'.stryker-tmp/'* ]] || { echo "$m"; false; }
  [[ "$m" == *'oracle-version.sh'* ]]
  [[ "$m" == *'A.4'* ]]
}

@test "#18: the planted defect says planted refuses when restarting the app writes files in the tree" {
  local p; p="$(grep 'Planted defect' "$VERIFY_MD")"
  [[ "$p" == *'refuses'* ]] || { echo "$p"; false; }
  [[ "$p" == *'.gitignore'* ]]
}

# --- review round 1 (fix/judge-layout-verify) -------------------------------------------------------

@test "r1: a link on the way to a --verify-artifacts path is refused, even one that points inside the repository (exit 2, nothing written)" {
  mkdir -p src/cfg .vetdd/artifacts/due && printf 'x\n' > src/cfg/config
  ln -s ../../../src .vetdd/artifacts/due/latest
  [ -f .vetdd/artifacts/due/latest/cfg/config ]
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --include-new src/cfg/config --verify-artifacts .vetdd/artifacts/due/latest/cfg s1
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [[ "$output" == *"link"* ]] || { echo "$output"; false; }
  [ ! -e "$OUT" ]
  rm .vetdd/artifacts/due/latest && rm -r .vetdd/artifacts && mkdir -p .vetdd/elsewhere/due && printf 'y\n' > .vetdd/elsewhere/due/a.txt
  ln -s elsewhere .vetdd/artifacts
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --include-new src/cfg/config --verify-artifacts .vetdd/artifacts/due s1
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [ ! -e "$OUT" ]
}

@test "r1: a verify artifact whose name holds a control character stops the build before anything is written (exit 2)" {
  mkdir -p .vetdd/artifacts/due && printf 'x\n' > "$(printf '.vetdd/artifacts/due/a\nb.txt')"
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --verify-artifacts .vetdd/artifacts/due s1
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [ ! -e "$OUT" ]
}

@test "r1: an arena lane (--lane) refuses an --allow-secrets or --allow-words glob naming .claude, which arena-layout repeats unrenamed" {
  local f
  for f in "--allow-secrets c1/artifact/tests/.claude/*:assignment" "--allow-words c*/artifact/tests/.claude/*:openai"; do
    # shellcheck disable=SC2086
    run JL --lane --before-close --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD $f s1
    [ "$status" -eq 2 ] || { echo "$f: $output"; false; }
    [[ "$output" == *".agent"* ]] || { echo "$f: $output"; false; }
    [ ! -e "$OUT" ]
  done
}

# --- review round 2 (fix/judge-layout-verify) -------------------------------------------------------

@test "r2: a verify artifact under a .git or node_modules name (any case) is refused before anything is written (exit 2), not left for exit 4" {
  local d
  for d in node_modules .GIT .git Node_Modules; do
    rm -rf .vetdd/artifacts && mkdir -p ".vetdd/artifacts/due/$d" && printf 'x\n' > ".vetdd/artifacts/due/$d/x.txt"
    run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --verify-artifacts .vetdd/artifacts/due s1
    [ "$status" -eq 2 ] || { echo "$d: $output"; false; }
    [[ "$output" == *"$d"* ]] || { echo "$d: $output"; false; }
    [ ! -e "$OUT" ]
  done
}

# --- PR #88 threads --------------------------------------------------------------------------------

@test "PR88: an unreadable file or directory under a --verify-artifacts path stops the build (exit 2), nothing written" {
  [ "$(id -u)" -ne 0 ] || skip "root reads every file"
  mkdir -p .vetdd/artifacts/due/sub && printf 'x\n' > .vetdd/artifacts/due/a.txt && printf 'y\n' > .vetdd/artifacts/due/sub/b.txt
  chmod 000 .vetdd/artifacts/due/a.txt
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --verify-artifacts .vetdd/artifacts/due s1
  chmod 644 .vetdd/artifacts/due/a.txt
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [[ "$output" == *"due/a.txt"*"cannot be read"* ]] || { echo "$output"; false; }
  [[ "$output" != *"not text"* ]] || { echo "$output"; false; }
  [ ! -e "$OUT" ]
  chmod 000 .vetdd/artifacts/due/sub
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD --verify-artifacts .vetdd/artifacts/due s1
  chmod 755 .vetdd/artifacts/due/sub
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [[ "$output" == *"due/sub"*"cannot be read"* ]] || { echo "$output"; false; }
  [ ! -e "$OUT" ]
}

@test "r20: the printed next step names the providers Q4 decides, read from VETDD_JUDGE_PROVIDERS, and the value judge.sh reads now" {
  run env -u VETDD_MODEL_JUDGE -u VETDD_MODEL_JUDGE_FALLBACK -u VETDD_JUDGE_PROVIDERS "$SCRIPTS/judge-layout.sh" --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"VETDD_JUDGE_PROVIDERS (now: openai (unset))"* ]] || { echo "$output"; false; }
  [[ "$output" == *"VETDD_JUDGE_PROVIDERS=cognition,openai for Devin with codex as the fallback, cognition for Devin only, or openai"* ]] || { echo "$output"; false; }
}

@test "r22: the providers line shows a set value, and an invalid one as invalid" {
  run bash -c '. "$1/lib/common.sh"; VETDD_JUDGE_PROVIDERS=openai,cognition vetdd_judge_choices "$1" judge-layout.sh' _ "$SCRIPTS"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"(now: cognition,openai)"* ]] || { echo "$output"; false; }
  run bash -c '. "$1/lib/common.sh"; VETDD_JUDGE_PROVIDERS=devin vetdd_judge_choices "$1" judge-layout.sh' _ "$SCRIPTS"
  [[ "$output" == *"(now: invalid)"* ]] || { echo "$output"; false; }
}

# --- Review round 35 (2026-12-09) ---

@test "r35: the judge's own variables (VETDD_DEVIN_*, VETDD_CODEX_*) in a run's env_keys do not stop the layout; they are left out of the copy" {
  VETDD_DEVIN_BIN=x VETDD_DEVIN_TIMEOUT=5 VETDD_CODEX_BIN=y VETDD_JUDGE_PROVIDERS=openai VETDD_ALPHA=1 record_good_slice s2 >/dev/null 2>&1
  jq -e '[.runs[].conditions.env_keys[]] | index("VETDD_DEVIN_BIN")' .vetdd/evidence/s2/meta.json > /dev/null
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s2
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  local m="$OUT/c1/evidence/s2/meta.json"
  # r38: VETDD_JUDGE_* names no model maker, so it stays (the blind check passes it).
  [ "$(jq -c '[.runs[].conditions.env_keys] | unique' "$m")" = '[["VETDD_ALPHA","VETDD_JUDGE_PROVIDERS"]]' ] || { jq -c '.runs[].conditions' "$m"; false; }
  # The record in the repository is left as it was.
  jq -e '[.runs[].conditions.env_keys[]] | index("VETDD_CODEX_BIN")' .vetdd/evidence/s2/meta.json > /dev/null
}

# --- Review round 38 (2026-12-10) ---

@test "r38: the printed judge.sh command carries the providers judge.sh reads, so running it later sends to the same ones" {
  local row v want
  for row in "unset|openai" "openai|openai" "cognition|cognition" "openai,cognition|cognition,openai" "cognition,openai|cognition,openai"; do
    v="${row%%|*}"; want="${row#*|}"
    rm -rf "$OUT"
    if [ "$v" = unset ]; then
      run env -u VETDD_JUDGE_PROVIDERS "$SCRIPTS/judge-layout.sh" --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
    else
      run env VETDD_JUDGE_PROVIDERS="$v" "$SCRIPTS/judge-layout.sh" --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
    fi
    [ "$status" -eq 0 ] || { echo "[$row] $output"; false; }
    local cmd; cmd="$(printf '%s\n' "$output" | sed -n 's/^next: //p')"
    [[ "$cmd" == "VETDD_JUDGE_PROVIDERS=$want "*"/judge.sh "* ]] || { echo "[$row] got [$cmd]"; false; }
  done
}

@test "r38: an invalid VETDD_JUDGE_PROVIDERS stops the layout before anything is built, and no command is printed" {
  local v
  for v in devin "" "openai,,cognition" "OPENAI" "openai;rm"; do
    rm -rf "$OUT"
    run env VETDD_JUDGE_PROVIDERS="$v" "$SCRIPTS/judge-layout.sh" --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
    [ "$status" -eq 2 ] || { echo "[$v] $output"; false; }
    [[ "$output" == *"VETDD_JUDGE_PROVIDERS"* ]] || { echo "[$v] $output"; false; }
    [[ "$output" != *"next:"* ]] || { echo "[$v] $output"; false; }
    [ ! -e "$OUT" ] || { echo "[$v] built"; false; }
  done
}

@test "r38: VETDD_JUDGE_* in a run's env_keys stays in the judge's copy; only VETDD_DEVIN_* and VETDD_CODEX_* are left out" {
  VETDD_DEVIN_BIN=x VETDD_CODEX_BIN=y VETDD_JUDGE_PROVIDERS=openai VETDD_JUDGE_FALLBACK=none VETDD_ALPHA=1 record_good_slice s2 >/dev/null 2>&1
  jq -e '[.runs[].conditions.env_keys[]] | index("VETDD_JUDGE_PROVIDERS")' .vetdd/evidence/s2/meta.json > /dev/null
  run JL --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s2
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  local m="$OUT/c1/evidence/s2/meta.json"
  [ "$(jq -c '[.runs[].conditions.env_keys] | unique' "$m")" = '[["VETDD_ALPHA","VETDD_JUDGE_FALLBACK","VETDD_JUDGE_PROVIDERS"]]' ] || { jq -c '.runs[].conditions' "$m"; false; }
}

@test "r44: VETDD_JUDGE_FALLBACK=none set when the layout is built is carried into the printed judge.sh command; unset, nothing is added" {
  run env VETDD_JUDGE_PROVIDERS=cognition,openai VETDD_JUDGE_FALLBACK=none "$SCRIPTS/judge-layout.sh" --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  local cmd; cmd="$(printf '%s\n' "$output" | sed -n 's/^next: //p')"
  [[ "$cmd" == "VETDD_JUDGE_PROVIDERS=cognition,openai VETDD_JUDGE_FALLBACK=none "*"/judge.sh "* ]] || { echo "got [$cmd]"; false; }
  rm -rf "$OUT"
  run env -u VETDD_JUDGE_FALLBACK VETDD_JUDGE_PROVIDERS=cognition,openai "$SCRIPTS/judge-layout.sh" --out "$OUT" --reply "$BATS_TEST_TMPDIR/reply.md" --base HEAD s1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  cmd="$(printf '%s\n' "$output" | sed -n 's/^next: //p')"
  [[ "$cmd" != *VETDD_JUDGE_FALLBACK* ]] || { echo "got [$cmd]"; false; }
}
