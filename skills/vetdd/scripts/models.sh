#!/usr/bin/env bash
# Role-to-model table for vetdd. One place to change.
#
# Usage: models.sh <role>          prints the model for the role
#        models.sh --list          prints every role and its model; fails if any override is invalid
#        models.sh --providers     prints the authorized judge providers (VETDD_JUDGE_PROVIDERS)
#
# Roles:
#   author        Claude subagent that writes product code and tests (Agent tool `model`)
#   refactorer    Claude subagent that refactors after the slices are green; never the author
#   explorer      Claude subagent for read-only investigation
#   arena-runner  Claude subagents that compete in an arena (comma-separated, one lane each)
#   judge           model for the final verdict. A name starting with swe- (any case) runs on Devin CLI
#                   (`devin --model`); any other name runs on Codex (`codex exec -m`)
#   judge-fallback  Codex model judge.sh falls back to when the Devin judge cannot deliver; never swe-
#   judge-effort    reasoning effort passed to codex (`model_reasoning_effort`); a Devin model carries
#                   its effort in its name (swe-2-1-high)
#
# The judge is always a different family from the author (principle 6): SWE-2.1 is Cognition's own
# model and the fallback is OpenAI's, so neither is Claude.
# The judge's default follows the providers the user authorized (SKILL.md Q4), read from
# VETDD_JUDGE_PROVIDERS: a comma-separated list of cognition and openai. With cognition in it the
# judge is swe-2-1-high on Devin CLI (gpt-6.2-sol on Codex the fallback when openai is in it too);
# without it, or unset, the judge is the judge-fallback model on Codex, so a command written before
# Devin became the judge (2026-12-07) still sends to OpenAI only: unset means openai, the scope every
# user had agreed to before then. A set but empty or unknown value exits 2.
# `models.sh --providers` prints the list judge.sh reads.
# Override any role with VETDD_MODEL_<ROLE> (dashes become underscores, upper case),
# e.g. VETDD_MODEL_JUDGE=gpt-6.2-astra (Codex, no Devin step) or VETDD_MODEL_JUDGE_FALLBACK=gpt-6.2-astra.
# Invalid overrides exit 2.

set -euo pipefail
# The ASCII letters and digits, spelled out (#50): the same list as lib/common.sh, which models.sh
# does not read, so it runs alone (models.bats checks the two lists agree).
VETDD_ALNUM=ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789

ROLES="author refactorer explorer arena-runner judge judge-fallback judge-effort"

declare_default() {
  case "$1" in
    author)        echo "opus" ;;
    refactorer)    echo "opus" ;;
    explorer)      echo "haiku" ;;
    arena-runner)  echo "opus,fable,sonnet" ;;
    judge)
      local p
      p="$(providers)" || exit 2
      case ",$p," in
        *,cognition,*) echo "swe-2-1-high" ;;
        *) lookup judge-fallback ;;
      esac ;;
    judge-fallback) echo "gpt-6.2-sol" ;;
    judge-effort)  echo "high" ;;
    *) return 1 ;;
  esac
}

invalid() { echo "models.sh: invalid model name for $1: $2" >&2; exit 2; }

# providers: the judge providers the user authorized (SKILL.md Q4), from VETDD_JUDGE_PROVIDERS, in a
# fixed order (cognition before openai). Unset is openai; set but empty, or holding any other word,
# exits 2, so a typo never changes the scope unseen.
providers() {
  local v item items cog="" oai=""
  if [ -z "${VETDD_JUDGE_PROVIDERS+set}" ]; then echo openai; return 0; fi
  v="$VETDD_JUDGE_PROVIDERS"
  case "$v" in
    ""|,*|*,|*,,*|*[!a-z,]*) bad_providers "$v" ;;
  esac
  IFS=, read -r -a items <<< "$v"
  for item in "${items[@]}"; do
    case "$item" in
      cognition) cog=1 ;;
      openai) oai=1 ;;
      *) bad_providers "$v" ;;
    esac
  done
  printf '%s\n' "${cog:+cognition}${cog:+${oai:+,}}${oai:+openai}"
}

bad_providers() {
  echo "models.sh: VETDD_JUDGE_PROVIDERS must be cognition, openai, or cognition,openai (got '$(printf '%s' "$1" | LC_ALL=C tr -c '[:print:]' '?')')" >&2
  exit 2
}

# One model name: ASCII letters, digits, and . _ : / - ; must start with a letter or digit so it can
# never be read as a command-line option.
check_name() {
  case "$2" in
    ""|[!"$VETDD_ALNUM"]*|*[!"$VETDD_ALNUM"._:/-]*) invalid "$1" "$2" ;;
  esac
}

is_claude() {
  case "$(printf '%s' "$1" | tr 'A-Z' 'a-z')" in
    *claude*|*anthropic*|*opus*|*sonnet*|*haiku*|*fable*) return 0 ;;
    *) return 1 ;;
  esac
}

# is_devin: the judge engine for a model name; judge.sh tells them apart the same way.
is_devin() {
  case "$(printf '%s' "$1" | tr 'A-Z' 'a-z')" in swe-*) return 0 ;; *) return 1 ;; esac
}

# Author-side roles run through the Agent tool, whose `model` takes the Claude aliases below; the
# judge must not be Claude. Together these keep author and judge in different families (principle 6).
check_author() {
  case "$2" in
    opus|sonnet|haiku|fable) ;;
    *) echo "models.sh: $1 must be an Agent tool model alias (opus, sonnet, haiku, fable), got $2" >&2; exit 2 ;;
  esac
}

# The value for a role, validated per role.
validate() {
  local role="$1" value="$2" item items
  case "$role" in
    judge-effort)
      case "$value" in minimal|low|medium|high|xhigh|max) ;; *) invalid "$role" "$value" ;; esac ;;
    arena-runner)
      case "$value" in ""|,*|*,|*,,*|*[!A-Za-z0-9._:/,-]*) invalid "$role" "$value" ;; esac
      IFS=, read -r -a items <<< "$value"
      for item in "${items[@]}"; do check_author "$role" "$item"; done ;;
    judge|judge-fallback)
      check_name "$role" "$value"
      if is_claude "$value"; then
        echo "models.sh: $role must be a different model family from the authors, got $value" >&2; exit 2
      fi
      if [ "$role" = judge-fallback ] && is_devin "$value"; then
        echo "models.sh: judge-fallback runs on Codex, so it cannot be a Devin model (swe-...), got $value" >&2; exit 2
      fi ;;
    author|refactorer|explorer) check_author "$role" "$value" ;;
    *) check_name "$role" "$value" ;;
  esac
}

lookup() {
  local role="$1" var value
  # Reject unknown roles before building a variable name from the argument: `${!var}` evaluates an
  # array subscript in the name, so an unchecked role could run a command substitution.
  # The role is checked against ROLES, not by computing its default: the judge's default reads the
  # fallback model, whose stale value must not stop a judge named by VETDD_MODEL_JUDGE.
  case "$role" in ""|*[!a-z-]*) echo "models.sh: unknown role: $role" >&2; exit 2 ;; esac
  case " $ROLES " in *" $role "*) ;; *) echo "models.sh: unknown role: $role" >&2; exit 2 ;; esac
  var="VETDD_MODEL_$(printf '%s' "$role" | tr 'a-z-' 'A-Z_')"
  # A variable set to the empty string is an invalid override, not a request for the default.
  if [ -n "${!var+set}" ]; then value="${!var}"; else value="$(declare_default "$role")"; fi
  validate "$role" "$value"
  printf '%s\n' "$value"
}

case "${1:-}" in
  --list)
    for r in $ROLES; do
      model="$(lookup "$r")" || exit 2
      printf '%-14s %s\n' "$r" "$model"
    done ;;
  --providers) providers ;;
  "") echo "usage: models.sh <role> | --list | --providers" >&2; exit 2 ;;
  *) lookup "$1" ;;
esac
