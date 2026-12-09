#!/usr/bin/env bats
# models.sh: role-to-model table. Unknown roles are rejected before any variable lookup.

load test_helper

m() { "$SCRIPTS/models.sh" "$@"; }

@test "a known role prints its default model" {
  unset VETDD_MODEL_JUDGE VETDD_MODEL_JUDGE_FALLBACK
  VETDD_JUDGE_PROVIDERS=cognition,openai run m judge
  [ "$status" -eq 0 ]
  [ "$output" = "swe-2-1-high" ]
}

@test "r29: the judge's default follows the authorized providers: Devin only with cognition in VETDD_JUDGE_PROVIDERS, else the codex fallback model" {
  unset VETDD_MODEL_JUDGE VETDD_MODEL_JUDGE_FALLBACK VETDD_JUDGE_PROVIDERS
  run m judge
  [ "$status" -eq 0 ] && [ "$output" = gpt-6.2-sol ] || { echo "unset: $output"; false; }
  run m --providers
  [ "$status" -eq 0 ] && [ "$output" = openai ] || { echo "unset: $output"; false; }
  VETDD_JUDGE_PROVIDERS=openai run m judge
  [ "$status" -eq 0 ] && [ "$output" = gpt-6.2-sol ] || { echo "openai: $output"; false; }
  VETDD_JUDGE_PROVIDERS=openai VETDD_MODEL_JUDGE_FALLBACK=gpt-6.2-astra run m judge
  [ "$status" -eq 0 ] && [ "$output" = gpt-6.2-astra ] || { echo "openai, astra: $output"; false; }
  local p
  for p in cognition cognition,openai openai,cognition; do
    VETDD_JUDGE_PROVIDERS="$p" run m judge
    [ "$status" -eq 0 ] && [ "$output" = swe-2-1-high ] || { echo "$p: $output"; false; }
  done
  VETDD_JUDGE_PROVIDERS=openai,cognition run m --providers
  [ "$output" = cognition,openai ] || { echo "$output"; false; }
}

@test "r29: a set but empty or unknown VETDD_JUDGE_PROVIDERS exits 2 instead of picking a provider" {
  unset VETDD_MODEL_JUDGE
  local p
  for p in '' ',' cognition, ,openai 'cognition,,openai' Cognition devin anthropic 'cognition openai' 'openai;id'; do
    VETDD_JUDGE_PROVIDERS="$p" run m judge
    [ "$status" -eq 2 ] || { echo "took [$p]: $output"; false; }
    [[ "$output" == *VETDD_JUDGE_PROVIDERS* ]] || { echo "[$p]: $output"; false; }
    VETDD_JUDGE_PROVIDERS="$p" run m --providers
    [ "$status" -eq 2 ] || { echo "providers took [$p]: $output"; false; }
  done
}

@test "the fallback judge defaults to gpt-6.2-sol, a Codex model" {
  unset VETDD_MODEL_JUDGE_FALLBACK
  run m judge-fallback
  [ "$status" -eq 0 ]
  [ "$output" = "gpt-6.2-sol" ]
  VETDD_MODEL_JUDGE_FALLBACK=gpt-6.2-astra run m judge-fallback
  [ "$status" -eq 0 ]
  [ "$output" = "gpt-6.2-astra" ]
}

@test "a Devin model name (swe-...) passes as the judge, and the judge stays outside the author family" {
  local v
  for v in swe-2-1-high swe-2-1-max SWE-2-1-high; do
    VETDD_MODEL_JUDGE="$v" run m judge
    [ "$status" -eq 0 ] || { echo "refused $v: $output"; false; }
  done
}

@test "the fallback judge must run on Codex: an author-family or a Devin (swe-) model is refused" {
  local v
  for v in opus claude-fable-5-1 swe-2-1-high SWE-2-1-max '' 'gpt; id' -x; do
    VETDD_MODEL_JUDGE_FALLBACK="$v" run m judge-fallback
    [ "$status" -eq 2 ] || { echo "accepted [$v]: $output"; false; }
  done
}

@test "--list shows the judge, the fallback judge, and the effort" {
  unset VETDD_MODEL_JUDGE VETDD_MODEL_JUDGE_FALLBACK VETDD_MODEL_JUDGE_EFFORT
  VETDD_JUDGE_PROVIDERS=cognition,openai run m --list
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | grep -qE '^judge +swe-2-1-high$'
  printf '%s\n' "$output" | grep -qE '^judge-fallback +gpt-6.2-sol$'
  printf '%s\n' "$output" | grep -qE '^judge-effort +high$'
}

@test "an environment override replaces the default for a known role" {
  VETDD_MODEL_REFACTORER=sonnet run m refactorer
  [ "$status" -eq 0 ]
  [ "$output" = "sonnet" ]
}

@test "an unknown role exits 2 even when a matching VETDD_MODEL_ variable is set" {
  VETDD_MODEL_WHATEVER=x run m whatever
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown role"* ]]
}

@test "a role containing an array subscript is rejected without running the subscript" {
  # The role is upper-cased before the lookup, so the payload avoids lower-case letters:
  # the command name is written in octal ($'\164\157\165\143\150' = touch) and the path
  # comes from an upper-case variable.
  export MARKER="$BATS_TEST_TMPDIR/ran"
  run m 'x[$($'"'"'\164\157\165\143\150'"'"' $MARKER)]'
  [ "$status" -eq 2 ]
  [ ! -e "$MARKER" ]
}

@test "a judge override from the author family is rejected (principle 6)" {
  VETDD_MODEL_JUDGE=opus run m judge
  [ "$status" -eq 2 ]
  [[ "$output" == *"different model family"* ]]
  VETDD_MODEL_JUDGE=claude-fable-5-1 run m judge
  [ "$status" -eq 2 ]
}

@test "an override value with shell metacharacters is rejected" {
  VETDD_MODEL_JUDGE='gpt-6-sol; id' run m judge
  [ "$status" -eq 2 ]
  [[ "$output" == *"invalid model name"* ]]
}

@test "the judge family check ignores case and matches anywhere in the name" {
  local v
  for v in Opus OPUS Claude-sonnet-5 us.anthropic.claude-opus-5-5 anthropic/claude-fable-5-1; do
    VETDD_MODEL_JUDGE="$v" run m judge
    [ "$status" -eq 2 ] || { echo "accepted: $v"; false; }
  done
}

@test "the judge takes exactly one model: a comma-separated list is rejected" {
  VETDD_MODEL_JUDGE='gpt-6-sol,opus' run m judge
  [ "$status" -eq 2 ]
}

@test "--list fails when any role's override is invalid" {
  VETDD_MODEL_JUDGE=opus run m --list
  [ "$status" -eq 2 ]
}

@test "a value starting with a dash is rejected so it cannot become a CLI option" {
  VETDD_MODEL_JUDGE='--full-auto' run m judge
  [ "$status" -eq 2 ]
  VETDD_MODEL_AUTHOR='-x' run m author
  [ "$status" -eq 2 ]
}

@test "judge-effort accepts only known effort levels" {
  VETDD_MODEL_JUDGE_EFFORT=xhigh run m judge-effort
  [ "$status" -eq 0 ]
  VETDD_MODEL_JUDGE_EFFORT=opus run m judge-effort
  [ "$status" -eq 2 ]
}

@test "arena-runner rejects empty list elements" {
  VETDD_MODEL_ARENA_RUNNER='opus,,sonnet' run m arena-runner
  [ "$status" -eq 2 ]
  VETDD_MODEL_ARENA_RUNNER='opus,sonnet' run m arena-runner
  [ "$status" -eq 0 ]
}

@test "author-side roles must be Claude models, so the judge family stays separate" {
  VETDD_MODEL_AUTHOR=gpt-6-sol run m author
  [ "$status" -eq 2 ]
  VETDD_MODEL_REFACTORER=gpt-6-sol run m refactorer
  [ "$status" -eq 2 ]
  VETDD_MODEL_ARENA_RUNNER='opus,gpt-6-sol' run m arena-runner
  [ "$status" -eq 2 ]
  VETDD_MODEL_AUTHOR=sonnet run m author
  [ "$status" -eq 0 ]
  # The Agent tool takes the aliases opus, sonnet, haiku, fable; a full model id would fail later.
  VETDD_MODEL_AUTHOR=claude-opus-5-5 run m author
  [ "$status" -eq 2 ]
}

@test "an arena-runner value with glob characters is rejected even when files match" {
  cd "$BATS_TEST_TMPDIR" && touch README.md opus
  VETDD_MODEL_ARENA_RUNNER='opus,*' run m arena-runner
  [ "$status" -eq 2 ]
  VETDD_MODEL_ARENA_RUNNER='op?s' run m arena-runner
  [ "$status" -eq 2 ]
}

@test "judge-effort must equal one level, not a run of several" {
  VETDD_MODEL_JUDGE_EFFORT='low medium' run m judge-effort
  [ "$status" -eq 2 ]
}

@test "R26: an override set to the empty string is rejected, not replaced by the default" {
  VETDD_MODEL_JUDGE= run m judge
  [ "$status" -eq 2 ]
  VETDD_MODEL_JUDGE_EFFORT= run m judge-effort
  [ "$status" -eq 2 ]
}

@test "#50: a model name with a letter outside ASCII is refused under a UTF-8 locale too" {
  local loc; loc="$(utf8_locale)"
  [ -n "$loc" ] || skip "no UTF-8 locale on this machine"
  local v
  for v in "gpt-$(printf '\303\251')" "$(printf '\303\251')gpt" "$(printf '\357\275\207')pt"; do
    LC_ALL="$loc" VETDD_MODEL_JUDGE="$v" run m judge
    [ "$status" -eq 2 ] || { echo "took judge [$v]: $output"; false; }
  done
  LC_ALL="$loc" VETDD_MODEL_JUDGE=Gpt-6.1:x/y_z run m judge
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "#50: models.sh runs alone (a copy, a symlink), and its ASCII list is the one lib/common.sh has" {
  unset VETDD_MODEL_JUDGE
  cp "$SCRIPTS/models.sh" "$BATS_TEST_TMPDIR/models.sh"
  ln -s "$SCRIPTS/models.sh" "$BATS_TEST_TMPDIR/models-link.sh"
  local s
  for s in "$BATS_TEST_TMPDIR/models.sh" "$BATS_TEST_TMPDIR/models-link.sh"; do
    VETDD_JUDGE_PROVIDERS=cognition run "$s" judge
    [ "$status" -eq 0 ] || { echo "$s: $output"; false; }
    [ "$output" = "swe-2-1-high" ]
  done
  local mine theirs
  mine="$(sed -n 's/^VETDD_ALNUM=//p' "$SCRIPTS/models.sh")"
  theirs="$(sed -n 's/^VETDD_ALNUM=//p' "$SCRIPTS/lib/common.sh")"
  [ -n "$mine" ] && [ "$mine" = "$theirs" ] || { echo "models.sh [$mine] lib/common.sh [$theirs]"; false; }
}

@test "r30: an invalid VETDD_MODEL_JUDGE_FALLBACK does not stop a judge named by VETDD_MODEL_JUDGE; it still stops the default that would use it" {
  unset VETDD_JUDGE_PROVIDERS
  VETDD_MODEL_JUDGE_FALLBACK=swe-2-1-high VETDD_MODEL_JUDGE=swe-2-1-high run m judge
  [ "$status" -eq 0 ] && [ "$output" = swe-2-1-high ] || { echo "$status $output"; false; }
  VETDD_MODEL_JUDGE_FALLBACK=swe-2-1-high run m judge
  [ "$status" -eq 2 ] || { echo "$status $output"; false; }
  VETDD_MODEL_JUDGE_FALLBACK=swe-2-1-high VETDD_JUDGE_PROVIDERS=cognition run m judge
  [ "$status" -eq 0 ] && [ "$output" = swe-2-1-high ] || { echo "$status $output"; false; }
}
