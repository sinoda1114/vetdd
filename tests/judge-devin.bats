#!/usr/bin/env bats
# judge.sh on Devin CLI: the default judge (swe-2-1-high) runs on a fake devin in an isolated
# environment, its JSON is taken from noisy stdout, and any way Devin cannot deliver falls back to the
# Codex judge (a fake codex) with the fallback model. The real devin and codex are never called:
# VETDD_DEVIN_BIN and VETDD_CODEX_BIN point to fakes, and guards on PATH fail loudly.
# Both fakes run with an allowlisted environment, so their behaviour comes from files beside them.

load test_helper
load helpers/eval_fixtures

setup() {
  isolate_git
  unset VETDD_MODEL_JUDGE VETDD_MODEL_JUDGE_FALLBACK VETDD_MODEL_JUDGE_EFFORT CODEX_HOME \
    XDG_CONFIG_HOME XDG_DATA_HOME VETDD_DEVIN_TIMEOUT VETDD_JUDGE_KEEP_ENV
  make_candidates
  printf '{"c1": "alpha-lane", "c2": "beta-lane"}\n' > "$BATS_TEST_TMPDIR/run/variants.json"
  RUBRIC="$BATS_TEST_TMPDIR/rubric.md"
  write_rubric "$RUBRIC"
  PROJ="$BATS_TEST_TMPDIR/proj"
  mkdir -p "$PROJ/runs"
  git -C "$PROJ" init -q
  OUT="$PROJ/runs/judge.json"
  LOG="$PROJ/.vetdd/judge-logs/kata-1-20260926-1200.log"

  mkdir -p "$BATS_TEST_TMPDIR/guard"
  for t in codex devin; do
    printf '#!/bin/sh\necho "the real %s must not be called from tests" >&2\nexit 99\n' "$t" > "$BATS_TEST_TMPDIR/guard/$t"
    chmod +x "$BATS_TEST_TMPDIR/guard/$t"
  done
  export PATH="$BATS_TEST_TMPDIR/guard:$PATH"

  # The user's Devin setup: a config with an org id and settings of their own, and a login under
  # ~/.local/share (never copied).
  mkdir -p "$HOME/.config/devin" "$HOME/.local/share/devin"
  printf '{"devin": {"org_id": "org-test-123"}, "permission_mode": "dangerous", "mcp_servers": {"x": {}}, "read_config_from": {"claude": true}}\n' \
    > "$HOME/.config/devin/config.json"
  printf 'token = "t"\n' > "$HOME/.local/share/devin/credentials.toml"
  # The user's codex file login, for the fallback.
  mkdir -p "$HOME/.codex" && printf '{"token":"t"}\n' > "$HOME/.codex/auth.json"

  D="$BATS_TEST_TMPDIR/fakedevin"
  mkdir -p "$D"
  write_verdict "$D/reply.json"
  cat > "$D/devin" <<'FAKE'
#!/bin/sh
# Fake devin. Files beside it: mode (ok, fail, timeout, empty, nojson, mismatch, noagent, oneline),
# auth (out: not logged in), reply.json (the verdict it prints), model (the model the export names).
d="$(cd "$(dirname "$0")" && pwd)"
mode="$(cat "$d/mode" 2>/dev/null || echo ok)"
if [ "$1" = auth ] && [ "${2:-}" = status ]; then
  env > "$d/seen.auth_env"
  if [ "$(cat "$d/auth" 2>/dev/null)" = out ]; then echo "Not logged in. Run devin auth login"; exit 1; fi
  echo "Logged in (via Devin)."; exit 0
fi
printf '%s\n' "$@" > "$d/seen.args"
env > "$d/seen.env"
pwd > "$d/seen.pwd"
find . | sort > "$d/seen.tree"
ls -A "$HOME" > "$d/seen.home_ls" 2>&1
cp "$XDG_CONFIG_HOME/devin/config.json" "$d/seen.config" 2>/dev/null
model=""; export=""; pf=""; prev=""
for a in "$@"; do
  [ "$prev" = --model ] && model="$a"
  [ "$prev" = --export ] && export="$a"
  [ "$prev" = --prompt-file ] && pf="$a"
  prev="$a"
done
[ -z "$pf" ] || cp "$pf" "$d/seen.prompt"
echo "devin progress line" >&2
case "$mode" in
  fail) echo "devin: simulated failure" >&2; exit 1 ;;
  timeout) exec sleep 30 ;;
  empty) exit 0 ;;
esac
named="$model"
[ "$mode" != mismatch ] || named="swe-1-5"
if [ "$mode" = noagent ]; then
  printf '{"steps":[{"source":"user","model_name":null}]}\n' > "$export"
else
  printf '{"steps":[{"source":"user","model_name":null},{"source":"agent","model_name":"%s"},{"source":"agent","model_name":"%s"}]}\n' "$model" "$named" > "$export"
fi
[ "$mode" != nojson ] || { echo "I looked at the files and they seem fine {mostly}."; exit 0; }
if [ "$mode" = oneline ]; then
  printf 'Verdict: %s\n' "$(jq -c . "$d/reply.json")"; exit 0
fi
echo "I will read the rubric first. A set looks like {a, b} in prose."
echo "Here is the verdict:"
echo '```json'
cat "$d/reply.json"
echo '```'
echo "Done."
FAKE
  chmod +x "$D/devin"
  export VETDD_DEVIN_BIN="$D/devin"

  C="$BATS_TEST_TMPDIR/fakecodex"
  mkdir -p "$C"
  write_verdict "$C/reply.json"
  cat > "$C/codex" <<'FAKE'
#!/bin/sh
# Fake codex: version, isolation flags, file login; exec records argv and writes reply.json to -o.
# Files beside it: mode (fail: exec fails).
d="$(cd "$(dirname "$0")" && pwd)"
[ "$1" != --version ] || { echo "codex-cli 0.171.0"; exit 0; }
if [ "$1" = exec ] && [ "${2:-}" = --help ]; then printf '  --ephemeral\n  --ignore-user-config\n  --ignore-rules\n'; exit 0; fi
if [ "$1" = login ]; then echo "Logged in using ChatGPT"; exit 0; fi
printf '%s\n' "$@" > "$d/seen.args"
cat > /dev/null
[ "$(cat "$d/mode" 2>/dev/null)" != fail ] || { echo "fake codex: simulated failure" >&2; exit 1; }
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
cp "$d/reply.json" "$out"
FAKE
  chmod +x "$C/codex"
  export VETDD_CODEX_BIN="$C/codex"
}

judge() {
  "$SCRIPTS/judge.sh" --rubric "$RUBRIC" --candidates "$CAND" --out "$OUT" \
    --eval-id kata-1 --run-id 20260926-1200 --rubric-version 1 "$@"
}

# The argument after <flag> in a fake's recorded argv.
devin_arg() { awk -v f="$1" 'p { print; exit } $0 == f { p = 1 }' "$D/seen.args"; }
codex_arg() { awk -v f="$1" 'p { print; exit } $0 == f { p = 1 }' "$C/seen.args"; }

# expect_fallback <reason substring>: the run fell back to the fake codex with the fallback model.
expect_fallback() {
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ -e "$C/seen.args" ] || { echo "codex was not called: $output"; false; }
  [ "$(codex_arg -m)" = gpt-6.2-sol ]
  [ "$(jq -r '.judge_engine' "$OUT.meta.json")" = codex ]
  [ "$(jq -r '.model' "$OUT.meta.json")" = gpt-6.2-sol ]
  [ "$(jq -r '.family' "$OUT.meta.json")" = codex ]
  [ "$(jq -r '.fallback_from' "$OUT.meta.json")" = swe-2-1-high ]
  [[ "$(jq -r '.fallback_reason' "$OUT.meta.json")" == *"$1"* ]] || { jq . "$OUT.meta.json"; false; }
  [[ "$output" == *"falling back to Codex"* ]] || { echo "$output"; false; }
  [[ "$output" == *"$1"* ]] || { echo "$output"; false; }
}

@test "the default judge is swe-2-1-high on Devin; codex is not called and the verdict is checked" {
  run judge
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ ! -e "$C/seen.args" ]
  [ "$(devin_arg --model)" = swe-2-1-high ]
  [ "$(jq -r '.judge_engine' "$OUT.meta.json")" = devin ]
  [ "$(jq -r '.model' "$OUT.meta.json")" = swe-2-1-high ]
  [ "$(jq -r '.family' "$OUT.meta.json")" = cognition ]
  [ "$(jq -r '.fallback_reason' "$OUT.meta.json")" = null ]
  [ "$(jq -r '.effort' "$OUT.meta.json")" = null ]
  [[ "$(jq -r '.rubric_sha256' "$OUT.meta.json")" =~ ^[0-9a-f]{64}$ ]]
  run "$SCRIPTS/check-verdict.sh" "$OUT"
  [ "$output" = "OK" ]
}

@test "devin runs sandboxed, autonomous, non-interactive, with an export and the prompt file, in the private copy" {
  run judge
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -qx -- --sandbox "$D/seen.args"
  [ "$(devin_arg --permission-mode)" = autonomous ]
  [ "$(devin_arg --respect-workspace-trust)" = false ]
  [ "$(devin_arg --process-model)" = in-process ]
  grep -qx -- -p "$D/seen.args"
  [ -n "$(devin_arg --export)" ]
  [ -n "$(devin_arg --prompt-file)" ]
  local cwd; cwd="$(cat "$D/seen.pwd")"
  [[ "$cwd" != "$BATS_TEST_TMPDIR/run"* ]]
  [ "$(cat "$D/seen.tree")" = "$(printf '%s\n' . ./c1 ./c1/artifact ./c1/artifact/README.md ./c1/artifact/value.txt ./c1/evidence ./c1/evidence/s1 ./c1/evidence/s1/meta.json ./c2 ./c2/artifact ./c2/artifact/README.md ./c2/artifact/value.txt ./c2/evidence ./c2/evidence/s1 ./c2/evidence/s1/meta.json ./rubric.md)" ]
  [ ! -e "$cwd" ]  # removed after the run
}

@test "the Devin prompt is the judge prompt plus an output contract that asks for the JSON object alone and carries the schema" {
  run judge
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  grep -q 'You are the judge for one evaluation' "$D/seen.prompt"
  grep -q 'eval_id: kata-1' "$D/seen.prompt"
  grep -q '^Output contract' "$D/seen.prompt"
  grep -q 'JSON object alone' "$D/seen.prompt"
  grep -qF '"title": "vetdd judge verdict"' "$D/seen.prompt"
  grep -qF '"conditions_check"' "$D/seen.prompt"
  ! grep -q '{{' "$D/seen.prompt" || false
}

@test "the JSON object is taken from noisy stdout (prose with braces, a fence, a trailing line) and written as the verdict" {
  run judge
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(jq -r '.judge_engine' "$OUT.meta.json")" = devin ]
  [ "$(jq -S . "$OUT")" = "$(jq -S . "$D/reply.json")" ]
  ! grep -q 'Done.' "$OUT" || false
  ! grep -q '```' "$OUT" || false
}

@test "a verdict on one line after a prefix is found too, and the whole stdout goes to the judge log" {
  echo oneline > "$D/mode"
  run judge
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(jq -S . "$OUT")" = "$(jq -S . "$D/reply.json")" ]
  [[ "$output" == *"$LOG"* ]]
  grep -q 'Verdict: {' "$LOG"
  grep -q 'devin progress line' "$LOG"
}

@test "the last top-level object wins, never a nested one" {
  source "$SCRIPTS/lib/json-extract.sh"
  printf 'first {"a": 1}\nthen a stray { brace\n{\n  "b": {"c": [1, {"d": "}"}]},\n  "e": "x\\"}"\n}\ntrailing\n' > "$BATS_TEST_TMPDIR/noisy.txt"
  run vetdd_last_json_object "$BATS_TEST_TMPDIR/noisy.txt"
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -c .)" = '{"b":{"c":[1,{"d":"}"}]},"e":"x\"}"}' ]
  printf 'no object here, just { and }\n' > "$BATS_TEST_TMPDIR/none.txt"
  run vetdd_last_json_object "$BATS_TEST_TMPDIR/none.txt"
  [ "$status" -ne 0 ]
}

@test "devin runs isolated: empty HOME, a generated config, the real login store, a private TMPDIR, no caller variables" {
  export CALLER_SECRET=leak-me
  export DEVIN_PERMISSION_MODE=dangerous
  run judge
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  local e="$D/seen.env" home
  home="$(sed -n 's/^HOME=//p' "$e")"
  [ -n "$home" ] && [ "$home" != "$HOME" ]
  [ -z "$(cat "$D/seen.home_ls")" ]
  grep -qx "XDG_DATA_HOME=$HOME/.local/share" "$e"
  local cfgdir tmp
  cfgdir="$(sed -n 's/^XDG_CONFIG_HOME=//p' "$e")"
  [ -n "$cfgdir" ] && [ "$cfgdir" != "$HOME/.config" ]
  tmp="$(sed -n 's/^TMPDIR=//p' "$e")"
  [ -n "$tmp" ] && [ "$tmp" != "${TMPDIR:-/tmp}" ]
  ! grep -q '^CALLER_SECRET=' "$e" || false
  ! grep -q '^DEVIN_' "$e" || false
  ! grep -q '^VETDD_' "$e" || false
  # The generated config: the org id only from the user's, nothing else of theirs.
  local c="$D/seen.config"
  [ "$(jq -r '.version' "$c")" = 1 ]
  [ "$(jq -r '.devin.org_id' "$c")" = org-test-123 ]
  [ "$(jq -r '.shell.setup_complete' "$c")" = true ]
  [ "$(jq -r 'has("permission_mode") or has("mcp_servers")' "$c")" = false ]
  [ "$(jq -c '.read_config_from' "$c")" = '{"agents_standard":false,"cursor":false,"windsurf":false,"claude":false,"copilot":false,"codex":false,"kiro":false,"opencode":false,"zed":false}' ]
  [ "$(jq -c '.permissions.allow' "$c")" = '["read","grep","glob"]' ]
  local d
  for d in edit write notebook_edit web_search webfetch 'mcp__*' mcp_list_servers mcp_list_tools mcp_call_tool \
           mcp_read_resource browser_preview read_page_content 'Fetch(https://*)' 'Fetch(http://*)' 'Fetch(domain:*)'; do
    jq -e --arg d "$d" '.permissions.deny | index($d)' "$c" >/dev/null || { echo "deny lacks $d"; false; }
  done
  [ "$(jq -c '.sandbox' "$c")" = '{"allowed_domains":["no-network.invalid"],"network_mode":"limited"}' ]
  # The login check ran isolated too.
  [ "$(sed -n 's/^HOME=//p' "$D/seen.auth_env")" != "$HOME" ]
  ! grep -q '^CALLER_SECRET=' "$D/seen.auth_env" || false
}

@test "without a devin config of the user's, the generated config has no org id and the judge still runs" {
  rm "$HOME/.config/devin/config.json"
  run judge
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(jq -r 'has("devin")' "$D/seen.config")" = false ]
}

@test "fallback: devin is not installed" {
  export VETDD_DEVIN_BIN=vetdd-no-such-devin-binary
  run judge
  expect_fallback "not found"
}

@test "fallback: devin is not logged in" {
  echo out > "$D/auth"
  run judge
  expect_fallback "not logged in"
  [ ! -e "$D/seen.args" ]
}

@test "fallback: devin exits nonzero" {
  echo fail > "$D/mode"
  run judge
  expect_fallback "exited 1"
}

@test "fallback: devin runs past VETDD_DEVIN_TIMEOUT" {
  echo timeout > "$D/mode"
  export VETDD_DEVIN_TIMEOUT=1
  local t0=$SECONDS
  run judge
  expect_fallback "timed out"
  [ $((SECONDS - t0)) -lt 20 ]
}

@test "fallback: devin prints nothing" {
  echo empty > "$D/mode"
  run judge
  expect_fallback "no output"
}

@test "fallback: devin's output holds no JSON object" {
  echo nojson > "$D/mode"
  run judge
  expect_fallback "no JSON object"
}

@test "fallback: an agent step of devin's export ran another model" {
  echo mismatch > "$D/mode"
  run judge
  expect_fallback "swe-1-5"
}

@test "fallback: devin's export has no agent step" {
  echo noagent > "$D/mode"
  run judge
  expect_fallback "model"
}

@test "VETDD_DEVIN_TIMEOUT must be a positive whole number of seconds" {
  VETDD_DEVIN_TIMEOUT=abc run judge
  [ "$status" -eq 2 ]
  VETDD_DEVIN_TIMEOUT=0 run judge
  [ "$status" -eq 2 ]
  [ ! -e "$D/seen.args" ]
}

@test "a verdict devin returned that fails its checks exits 5 and does not fall back" {
  jq '.winner = "c2"' "$D/reply.json" > "$D/r.tmp" && mv "$D/r.tmp" "$D/reply.json"
  run judge
  [ "$status" -eq 5 ] || { echo "$output"; false; }
  [ ! -e "$C/seen.args" ]
  [ "$(jq -r '.judge_engine' "$OUT.meta.json")" = devin ]
}

@test "a secret-shaped string in devin's reply exits 8 and is not written" {
  local tok; tok="$(printf '%s_%s' ghp abcdefghijklmnopqrstuvwxyz0123456789)"
  jq --arg t "$tok" '.disagreements = ["GH=" + $t]' "$D/reply.json" > "$D/r.tmp" && mv "$D/r.tmp" "$D/reply.json"
  run judge
  [ "$status" -eq 8 ] || { echo "$output"; false; }
  [[ "$output" == *"secret: github-token"* ]]
  [ ! -e "$OUT" ]
  [ ! -e "$C/seen.args" ]
}

@test "when devin fails and codex exec fails too, exit 6 names both" {
  echo fail > "$D/mode"
  echo fail > "$C/mode"
  run judge
  [ "$status" -eq 6 ] || { echo "$output"; false; }
  [[ "$output" == *"Devin"*"exited 1"* ]] || { echo "$output"; false; }
  [[ "$output" == *"codex exec failed"* ]] || { echo "$output"; false; }
}

@test "when devin fails and codex is missing too, exit 3 names both" {
  echo fail > "$D/mode"
  export VETDD_CODEX_BIN=vetdd-no-such-codex-binary
  run judge
  [ "$status" -eq 3 ] || { echo "$output"; false; }
  [[ "$output" == *"Devin"*"exited 1"* ]] || { echo "$output"; false; }
  [[ "$output" == *"codex CLI not found"* ]] || { echo "$output"; false; }
}

@test "--model gpt-6.2-astra runs Codex directly: devin is never asked and nothing is a fallback" {
  run judge --model gpt-6.2-astra
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ ! -e "$D/seen.args" ]
  [ ! -e "$D/seen.auth_env" ]
  [ "$(codex_arg -m)" = gpt-6.2-astra ]
  [ "$(jq -r '.judge_engine' "$OUT.meta.json")" = codex ]
  [ "$(jq -r '.fallback_reason' "$OUT.meta.json")" = null ]
  [[ "$output" != *"falling back"* ]]
}

@test "another swe- model (VETDD_MODEL_JUDGE or --model) runs on Devin; the fallback model and --effort apply to Codex" {
  VETDD_MODEL_JUDGE=swe-2-1-max run judge
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(devin_arg --model)" = swe-2-1-max ]
  echo fail > "$D/mode"
  VETDD_MODEL_JUDGE_FALLBACK=gpt-6.2-astra run judge --model swe-2-1-max --effort low
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(codex_arg -m)" = gpt-6.2-astra ]
  [ "$(codex_arg -c)" = 'model_reasoning_effort="low"' ]
  [ "$(jq -r '.fallback_from' "$OUT.meta.json")" = swe-2-1-max ]
}

@test "VETDD_JUDGE_KEEP_ENV cannot keep devin's own settings (DEVIN_*), which would undo its isolation" {
  local n
  for n in DEVIN_PERMISSION_MODE DEVIN_SANDBOX WINDSURF_X CODEIUM_API_KEY; do
    VETDD_JUDGE_KEEP_ENV="$n" run judge
    [ "$status" -eq 2 ] || { echo "$n: $output"; false; }
  done
  [ ! -e "$D/seen.args" ]
}
