#!/usr/bin/env bash
# Run the blinded judge (a different model family: Cognition's SWE-2.1 on Devin CLI, falling back to
# codex) over a sanitized candidates directory.
# Engine (2026-12-07): the judge is swe-2-1-high on Devin CLI when the user authorized Cognition
# (VETDD_JUDGE_PROVIDERS holds cognition: SKILL.md Q4; models.sh documents it), else the codex model;
# a judge model whose name starts with swe- (any case) runs on Devin, any other on codex. The
# providers are enforced here (exit 2 before anything is sent): a swe- model runs only when cognition
# is authorized, or when VETDD_JUDGE_PROVIDERS is unset and --model named it on this command line (an
# inherited VETDD_MODEL_JUDGE never does: that choice authorizes Cognition only, so codex is not its
# fallback); a codex model, and the codex fallback, only when openai is (unset counts as openai).
# Without openai the fallback defaults to none. The author moved ChatGPT to a cheaper plan,
# SWE-2.1 is free on Devin CLI, and on the author's own benchmark (a general agent with a neutral
# prompt) SWE-2.1 high tied GPT-6.2 Sol at finding vulnerabilities. When Devin cannot start (devin
# missing, not logged in, a plugin installed, no sandbox profile, a workspace it must not start in),
# judge.sh says why on stderr, removes everything of Devin's, and runs the codex judge below with
# `models.sh judge-fallback` (gpt-6.2-sol), recording the reason in <out>.meta.json (judge_engine,
# fallback_from, fallback_reason). The fallback sends the judge input to codex's provider as well:
# VETDD_JUDGE_FALLBACK=none (default codex when openai is authorized, else none) stops the run blocked
# instead (exit 3), for an agreement (SKILL.md Q4) that authorizes Devin's provider only; under none a judge model that runs on codex is
# refused (exit 2), so an inherited VETDD_MODEL_JUDGE cannot send to codex. A failure after devin ran
# on the candidates (a nonzero exit, past VETDD_DEVIN_TIMEOUT seconds (default 1200), no output, no
# JSON object in it, an agent step of its export on another model) stops the run (exit 3) instead: a
# candidate's text could have caused it, and must not choose codex. A verdict Devin returned that fails its checks is
# not a fallback case (exit 5). When the fallback fails too, the exit code is codex's (3 or 6) and the
# message names both.
# Devin works in a copy of its own of the copy below, in a private tree of its own (its home, config,
# login copy, prompt, output, and export are in another), made read-only right before it starts. It does
# not start when that copy holds .devin, .cognition, .windsurf, or .agents at any depth and in any letter case, when a directory
# above it does (a dangling link counts), or when the copy is inside a git work tree or git cannot tell (git
# runs with none of the caller's settings, on the copy's parent, never inside the copy:
# vetdd_git_isolated, vetdd_outside_git_worktree). A manifest of the copy (lstat
# walk: kind, sha256 or link target, path; anything else is "cannot check" and never opened) is taken
# right before devin starts and again after it exits: a verdict is kept only when they match, since the
# owner can undo the read-only mode. The codex fallback's input is read-only and checked the same way
# while devin runs; a change to it stops the run (exit 3). The executable is resolved to an absolute path first
# (VETDD_DEVIN_BIN overrides it; tests use a fake) and starts in a process group of its own, killed with
# whatever is left in it when devin returns, sent TERM and then KILL after 5 seconds on a timeout, and by the EXIT trap (INT and TERM exit
# through it) before the trees go. It runs with --sandbox --permission-mode normal
# --respect-workspace-trust false --process-model in-process -p and an allowlisted environment (as
# codex's, below): HOME an empty private directory; XDG_CONFIG_HOME a private one holding a
# devin/config.json made here (only devin.org_id taken from the user's
# ${XDG_CONFIG_HOME:-~/.config}/devin/config.json, read as JSONC; every read_config_from source off,
# Devin Cloud's included; only read, grep, and glob allowed; the shell (exec), edit, write, web, MCP
# tools and Fetch denied; subagents off, with their model pinned to the judge's; the network allowing
# only a domain that does not exist and denying every other); XDG_DATA_HOME a private one holding only
# a 0600 copy of the user's devin/credentials.toml (a token devin refreshes there is never written
# back; a WARN says so); TMPDIR a private one; and TERM=dumb. Devin has
# no --output-schema: the prompt gets the second block of references/judge-prompt.md (the JSON object
# alone, with the schema), and the reply is the last top-level JSON object (one with the verdict's
# keys first) of devin's own final answer, the last agent step's message in its export, not of its
# stdout, where a file it read can show (lib/json-extract.sh, with bounded work). A reply that quotes a value of devin's credentials file, as
# read at the start or as refreshed during the run, written as is or with its letters and digits spread
# apart, exits 8 (the secret check knows shapes, not this token's); when no value can be read for this
# check, devin is not used. The devin version is recorded in <out>.meta.json (devin_version). The verdict is checked against the rubric the judges were given,
# by its sha256 (exit 7 when it changed). Known limit: Devin's file-read tools do not honor Read(...)
# deny rules, so devin runs under a sandbox-exec profile that denies reads under HOME, /Users,
# /Volumes, /private/tmp, and the user's temporary folder except its own root, copy, and prompt (the
# system's folders and a repository outside HOME stay readable; codex's read-only sandbox reads the
# whole disk); writes are blocked by that profile, and the web by devin's own settings (the profile allows the network devin needs to reach its API). Devin's stdout, stderr, and `devin auth status` output go to the judge log only
# when they hold nothing secret (never into the fallback reason); its export (which can hold what it
# read) stays in the private tree and is removed with it.
# Usage: judge.sh --rubric <file> --candidates <dir> --out <json> --eval-id <id> --run-id <id>
#                 --rubric-version <n> [--conditions <file>] [--model <m>] [--effort <e>]
#                 [--extra-layout <text>] [--extra-words <file>] [--allow-secrets <glob>[:<kind>,...]]...
#                 [--allow-words <glob>:<word>[,<word>]...]...
# Steps: copy the label directories (c1/, c2/, ...) of <candidates> and the rubric (as rubric.md)
# into a fresh private temporary directory outside any repository; refuse unless check-blind.sh
# (judge profile, plus --extra-words and, in an A/B eval (variants.json in the run directory above
# <candidates>), the absolute paths of <candidates>, of the run directory, and of its git root, each
# also with "/" as "\/") passes on that copy and on the conditions, the extra layout, the eval id,
# and the run id. A final verdict (no variants.json) has no label-to-variant map to hide, so no
# absolute path is refused there. Render references/judge-prompt.md; run Devin (above), or, for a
# codex model or the fallback, `codex exec` read-only with
# -C set to the copy and schemas/verdict.schema.json, isolated from the user's codex setup: a second
# private temporary directory holds its CODEX_HOME, with only a link to the user's auth.json (from
# $CODEX_HOME, else ~/.codex; a refreshed token is written back under codex's own locks; a keyring
# login stops with exit 3) and an empty config.toml, so the user's global AGENTS.md never reaches the
# judge (a config.toml of the user's or a project's that sends codex to another provider or endpoint
# stops with exit 3), and its HOME, an empty directory beside it (a codex that cannot start there, such
# as one behind a node version manager's shim, stops with exit 3 before exec), the login kept in that file whatever codex's default store, and
# exec runs --ephemeral
# --ignore-user-config --ignore-rules with notify off, no project docs, web search off, and the core environment only, so the user's
# config (MCP servers, tools, a model provider of their own), AGENTS.md, personal skills, rules, and
# sessions never reach the judge; refuse the reply if it holds a secret-shaped
# string (lib/secret-patterns.sh, every kind: --allow-secrets covers input only); write the reply verbatim to
# <out>, the judge metadata to <out>.meta.json (with rubric_sha256, the sha256 of the rubric copy the
# judge was given, read from the bytes the copy holds), and codex's own output to
# <git root>/.vetdd/judge-logs/<eval-id>-<run-id>.log (the git root of <out>'s directory, else of the
# current directory; the path is printed); run check-verdict.sh with the labels, the rubric, and the
# ids. <candidates> itself is never written.
# --allow-secrets <glob>[:<kind>,...] is passed to check-blind.sh: paths of the copy that match the
# glob (c1/artifact/..., relative to the copy; a --conditions file by its path as given) skip the
# secret check for the kinds named, or for every kind when none is named. It never applies to the
# reply's secret check, which covers every kind.
# Use it only for test data a human confirmed, naming only the kinds confirmed; the values are
# recorded in <out>.meta.json (allowed_secrets).
# --allow-words <glob>:<word>[,<word>]... is passed to check-blind.sh: product words a human confirmed
# (an SDK named after a model's maker), recorded in <out>.meta.json (allowed_words). The glob is
# relative to the copy, as for --allow-secrets (c1/artifact/..., or c*/... for every label). A value
# that vetdd_allow_words_error (lib/blind-words.sh) refuses is a usage error (exit 2) before
# anything is written. A final verdict
# (no variants.json) also passes --final: variant and baseline are product words there; winner
# is still checked (it can steer the judge), and a product that uses it passes it with
# --allow-words <glob>:winner.
# Defaults: --model `models.sh judge`, --effort `models.sh judge-effort` (codex only; a Devin model
# names its effort); both are validated by models.sh. VETDD_CODEX_BIN overrides the codex binary (tests use a fake). codex runs with an
# allowlisted environment (PATH, user, locale, terminal, proxy, and CA variables, plus the names in
# VETDD_JUDGE_KEEP_ENV), with HOME and CODEX_HOME the private ones.
# Exit: 0 verdict written and checked; 1 a local step failed (temporary directory, copy, write);
#       2 usage error; 3 codex missing, unable to start with the private HOME, without the isolation
#       flags, too old for the model, or not logged in, or an environment entry that cannot be cleared for it;
#       4 the judge's input is not blind;
#       5 the verdict failed its checks (left at <out>); 6 codex exec failed;
#       7 check-verdict.sh could not run, or the rubric copy changed while the judge ran (the verdict is left at <out>, unchecked);
#       8 the judge's reply holds a secret-shaped string (not written to <out>; read the judge log).
#       Devin's failures fall back to codex, whose codes 3 and 6 then also name Devin's reason; with
#       VETDD_JUDGE_FALLBACK=none a Devin failure is exit 3 (blocked). A swe- model devin does not
#       know (it answers Unknown model) is exit 2.
set -u
unset CDPATH

# Set when the Devin judge could not deliver and codex runs in its place (lib/devin-judge.sh).
# codex_judging is set only while the codex fallback judges (its preflight and exec): a local step
# that fails after it delivered is not reported as codex failing.
fallback_reason=""; fallback_from=""; model=""; codex_judging=""
die() {
  local msg="$1" code="${2:-2}"
  if [ -n "$fallback_from" ] && [ -n "$codex_judging" ] && { [ "$code" = 1 ] || [ "$code" = 3 ] || [ "$code" = 6 ]; }; then
    msg="the Devin judge ($fallback_from) could not deliver ($fallback_reason), and the Codex fallback ($model) failed too: $msg"
  fi
  printf 'judge.sh: %s\n' "$msg" >&2
  # A run that stops keeps its attempt log (gitignored, private): say where it is.
  [ -z "${attempt_dir:-}" ] || [ ! -f "${log:-}" ] || printf 'judge.sh: the judge log of this attempt is at %s\n' "$log" >&2
  exit "$code"
}

here="$(cd "${BASH_SOURCE[0]%/*}" && pwd)"
skill="${here%/*}"
. "$here/lib/common.sh"
. "$here/lib/tree-hash.sh"
. "$here/lib/secret-patterns.sh"
. "$here/lib/blind-words.sh"
. "$here/lib/json-extract.sh" || die "cannot read $here/lib/json-extract.sh" 1
. "$here/lib/devin-judge.sh" || die "cannot read $here/lib/devin-judge.sh" 1
vetdd_require_jq judge.sh

rubric=""; cand=""; out=""; eval_id=""; run_id=""; version=""; conditions=""; model=""; effort=""
extra_layout=""; extra_words=""; allow_secrets=(); allow_words=()
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || die "$1 needs a value"
  case "$1" in
    --rubric) rubric="$2" ;;
    --candidates) cand="$2" ;;
    --out) out="$2" ;;
    --eval-id) eval_id="$2" ;;
    --run-id) run_id="$2" ;;
    --rubric-version) version="$2" ;;
    --conditions) conditions="$2" ;;
    --model) model="$2" ;;
    --effort) effort="$2" ;;
    --extra-layout) extra_layout="$2" ;;
    --extra-words) extra_words="$2" ;;
    --allow-secrets) allow_secrets+=("$2") ;;
    --allow-words) allow_words+=("$2") ;;
    *) die "unexpected argument '$1'" ;;
  esac
  shift 2
done
for pair in "--rubric:$rubric" "--candidates:$cand" "--out:$out" "--eval-id:$eval_id" \
            "--run-id:$run_id" "--rubric-version:$version"; do
  [ -n "${pair#*:}" ] || die "${pair%%:*} is required"
done
case "$version" in *[!0-9]*|0*) die "--rubric-version must be a positive integer" ;; esac
# The ids name the log file, so they must stay plain names.
vetdd_is_slice_id "$eval_id" || die "--eval-id must be letters, digits, . _ - (got '$eval_id')"
vetdd_is_slice_id "$run_id" || die "--run-id must be letters, digits, . _ - (got '$run_id')"
[ -f "$rubric" ] || die "rubric not found: $rubric"
[ -d "$cand" ] || die "candidates directory not found: $cand"
[ -z "$conditions" ] || [ -f "$conditions" ] || die "conditions file not found: $conditions"
[ -z "$extra_words" ] || [ -f "$extra_words" ] || die "extra words file not found: $extra_words"
# --allow-words: checked here as the layout scripts check it (the words of --extra-words known too),
# so a typo is a usage error before anything is written or codex is asked; check-blind.sh checks
# it again on the copy.
if [ ${#allow_words[@]} -gt 0 ]; then
  known_words=()
  if [ -n "$extra_words" ]; then
    lines="$(vetdd_word_lines "$extra_words")" || die "cannot read the extra words file: $extra_words"
    while IFS= read -r w; do
      [ -z "$w" ] || known_words+=("$w")
    done <<< "$lines"
  fi
  for v in "${allow_words[@]}"; do
    err="$(vetdd_allow_words_error "$v" ${known_words[@]+"${known_words[@]}"})" \
      || die "$(printf '%s\n' "$err" | vetdd_printable)"
  done
fi
providers="$("$here/models.sh" --providers)" || die "invalid VETDD_JUDGE_PROVIDERS"
model_named=""
if [ -n "$model" ]; then
  model_named=1
  model="$(VETDD_MODEL_JUDGE="$model" "$here/models.sh" judge)" || die "invalid --model"
else
  model="$("$here/models.sh" judge)" || die "models.sh judge failed"
fi
# The engine follows the model's name (models.sh documents the rule): swe- runs on Devin, with the
# fallback model on codex; any other name runs on codex alone.
# VETDD_JUDGE_FALLBACK: codex (the default when openai is authorized) sends the judge input to codex's provider when Devin cannot
# deliver; none stops the run blocked instead (exit 3), for an agreement (SKILL.md Q4) that authorizes
# Devin's provider only, so with none a judge model that runs on codex (--model, VETDD_MODEL_JUDGE) is
# refused too, whatever the environment set.
engine=codex; fallback_model=""; devin_timeout=""
# The providers the user authorized (SKILL.md Q4): what Cognition and OpenAI may get. Unset is openai.
case ",$providers," in *,cognition,*) to_cognition=1 ;; *) to_cognition="" ;; esac
case ",$providers," in *,openai,*) to_openai=1 ;; *) to_openai="" ;; esac
if vetdd_is_devin_model "$model" && [ -z "$to_cognition" ]; then
  # Unset providers with --model naming a swe- model on this command line is the user's own choice of
  # Cognition (SKILL.md Q4 before VETDD_JUDGE_PROVIDERS); anything else is not authorized. That choice
  # names Cognition only: the openai that unset stands for is dropped, so codex never gets the input
  # when Devin cannot deliver (VETDD_JUDGE_PROVIDERS=cognition,openai asks for that).
  if [ -n "${VETDD_JUDGE_PROVIDERS+set}" ] || [ -z "$model_named" ]; then
    die "the judge model $model runs on Devin, which sends the judge input to Cognition, but VETDD_JUDGE_PROVIDERS ($providers$([ -n "${VETDD_JUDGE_PROVIDERS+set}" ] || printf ', as unset')) does not authorize cognition; set VETDD_JUDGE_PROVIDERS=cognition (or cognition,openai) once SKILL.md Q4 authorized it"
  fi
  to_cognition=1; to_openai=""; providers="cognition only, from --model with VETDD_JUDGE_PROVIDERS unset"
fi
if ! vetdd_is_devin_model "$model" && [ -z "$to_openai" ]; then
  die "the judge model $model runs on codex, which sends the judge input to OpenAI, but VETDD_JUDGE_PROVIDERS ($providers) does not authorize openai; pass --model with a swe- model (swe-2-1-high) or add openai once SKILL.md Q4 authorized it"
fi
if [ -n "$to_openai" ]; then judge_fallback="${VETDD_JUDGE_FALLBACK:-codex}"; else judge_fallback="${VETDD_JUDGE_FALLBACK:-none}"; fi
case "$judge_fallback" in codex|none) ;; *) die "VETDD_JUDGE_FALLBACK must be codex or none (got '$(printf '%s' "$judge_fallback" | vetdd_printable)')" ;; esac
if [ "$judge_fallback" = codex ] && [ -z "$to_openai" ]; then
  die "VETDD_JUDGE_FALLBACK=codex sends the judge input to OpenAI when Devin cannot deliver, but VETDD_JUDGE_PROVIDERS ($providers) does not authorize openai; drop VETDD_JUDGE_FALLBACK or add openai once SKILL.md Q4 authorized it"
fi
if ! vetdd_is_devin_model "$model" && [ "$judge_fallback" = none ]; then
  die "VETDD_JUDGE_FALLBACK=none authorizes Devin only, but the judge model $model runs on codex; pass --model with a swe- model (swe-2-1-high) or drop VETDD_JUDGE_FALLBACK=none"
fi
if vetdd_is_devin_model "$model"; then
  engine=devin
  # The codex model is resolved only when codex may run: with none it is never used, so a stale
  # VETDD_MODEL_JUDGE_FALLBACK cannot stop a run that only Devin may judge.
  if [ "$judge_fallback" = codex ]; then
    fallback_model="$("$here/models.sh" judge-fallback)" || die "invalid VETDD_MODEL_JUDGE_FALLBACK"
  fi
  devin_timeout="${VETDD_DEVIN_TIMEOUT:-1200}"
  case "$devin_timeout" in ""|*[!0-9]*|0*) die "VETDD_DEVIN_TIMEOUT must be a positive whole number of seconds (got '$(printf '%s' "$devin_timeout" | vetdd_printable)')" ;; esac
fi
# The effort is codex's (a Devin model names its own): read, and checked, only when codex may judge
# (a codex model, or codex as the fallback), so a stale VETDD_MODEL_JUDGE_EFFORT cannot stop a run
# only Devin may judge. --effort on such a run would be dropped without a word, so it is refused.
if ! vetdd_is_devin_model "$model" || [ "$judge_fallback" = codex ]; then
  if [ -n "$effort" ]; then
    effort="$(VETDD_MODEL_JUDGE_EFFORT="$effort" "$here/models.sh" judge-effort)" || die "invalid --effort"
  else
    effort="$("$here/models.sh" judge-effort)" || die "models.sh judge-effort failed"
  fi
else
  [ -z "$effort" ] || die "--effort sets the codex judge's effort, but codex never judges this run (the judge model $model runs on Devin, which names its effort in the model name, and codex is not its fallback); drop --effort"
  effort=""
fi

cand="$(cd "$cand" && pwd)"
labels=""
for d in "$cand"/c[0-9]*; do
  [ -d "$d" ] || continue
  l="${d##*/}"
  case "${l#c}" in ""|*[!0-9]*) continue ;; esac
  labels="$labels${labels:+,}$l"
done
[ -n "$labels" ] || die "no label directories (c1, c2, ...) in $cand"

# The judge's transcript is a record of the verdict (principle 3). It goes outside the run
# directory, to the gitignored .vetdd/ at the git root, never beside the candidates.
out_dir="$(dirname "$out")"
mkdir -p "$out_dir" || die "cannot create $out_dir" 1
out_dir="$(cd "$out_dir" && pwd)"
if cdup="$(git -C "$out_dir" rev-parse --show-cdup 2>/dev/null)"; then
  root="$(cd "$out_dir/$cdup" && pwd)"
elif cdup="$(git rev-parse --show-cdup 2>/dev/null)"; then
  root="$(cd "./$cdup" && pwd)"
else
  die "--out must be inside a git repository (the judge log goes to <git root>/.vetdd/judge-logs)"
fi
log="$root/.vetdd/judge-logs/$eval_id-$run_id.log"
# This attempt writes its own log, judge.log in a private directory <id>.attempt.XXXXXX (made below;
# no run's log, which ends in .log, can be that name); it replaces the run's log only when a verdict is
# written, so a run that cannot judge again (codex logged out, both judges failed) leaves the earlier
# log, which the earlier verdict's meta names, as it was.
final_log="$log"

codex="${VETDD_CODEX_BIN:-codex}"
# VETDD_JUDGE_KEEP_ENV names more variables the judge (devin or codex) keeps (a proxy or CA bundle of one's own): split
# without pathname expansion (on spaces or new lines) and checked here, before anything about codex itself.
read -r -d '' -a keep_extra <<< "${VETDD_JUDGE_KEEP_ENV:-}" || true
# What codex keeps anyway: naming one of these again is fine.
keep_default="PATH USER LOGNAME SHELL TMPDIR TERM LANG LC_ALL LC_CTYPE LC_MESSAGES TZ HTTP_PROXY HTTPS_PROXY ALL_PROXY NO_PROXY http_proxy https_proxy all_proxy no_proxy SSL_CERT_FILE SSL_CERT_DIR CODEX_CA_CERTIFICATE"
upper=ABCDEFGHIJKLMNOPQRSTUVWXYZ
for n in ${keep_extra[@]+"${keep_extra[@]}"}; do
  case " $keep_default " in *" $n "*) continue ;; esac
  # The shape first, so every name a message below shows is a plain one. Upper case only, and not
  # VETDD_*: judge.sh's own variables are lower case or VETDD_*, and a kept name that met one would
  # hand codex judge.sh's value, not the caller's. The letters are listed, not a range: a range
  # follows the locale's collation, where a-z can fall inside A-Z. (bash's own variables, SECONDS or
  # RANDOM, would also hand codex bash's value; keep none of them.)
  case "$n" in
    [!$upper]*|*[!${upper}0123456789_]*) die "VETDD_JUDGE_KEEP_ENV holds $(printf '%s' "$n" | vetdd_printable), which is not an upper-case variable name" 2 ;;
    HOME|CODEX_HOME|VETDD_*) die "VETDD_JUDGE_KEEP_ENV cannot keep $n: judge.sh sets it itself" 2 ;;
    # Names that would undo the isolation: codex's or devin's own settings, a model provider, a version manager's
    # or git's settings, a shell's start-up, code loaded into a process or a loader's or libc's
    # settings, name resolution, telemetry, or secrets written to logs. A deny list cannot be
    # complete: keep only what codex needs (a proxy or a CA bundle).
    CODEX_*|OPENAI_*|DEVIN_*|COGNITION_*|WINDSURF_*|CODEIUM_*|XDG_*|MISE_*|ASDF_*|VOLTA_*|NVM_*|NODE_*|PYENV_*|RBENV_*|NODENV_*|FNM_*|N_PREFIX|\
    PROTO_*|PKGX_*|VFOX_*|SDKMAN_*|RTX_*|JDK_JAVA_OPTIONS|\
    COREPACK_*|BUN_*|NPM_CONFIG_*|LD_*|DYLD_*|GCONV_PATH|GLIBC_TUNABLES|LOCPATH|MALLOC_*|GIT_*|PYTHON*|\
    PERL5*|PERLLIB|RUBY*|JAVA_TOOL_OPTIONS|BASH_ENV|ENV|ZDOTDIR|SHELLOPTS|BASHOPTS|PS4|PROMPT_COMMAND|\
    RES_OPTIONS|HOSTALIASES|LOCALDOMAIN|OTEL_*|RUST_LOG|SSLKEYLOGFILE|SSL_KEYLOGFILE)
      die "VETDD_JUDGE_KEEP_ENV cannot keep $n: it would undo the judge's isolation from your setup" 2 ;;
  esac
done
# Both judges get an allowlisted environment and nothing else of the caller's: a variable that points
# a version manager at the user's settings (MISE_GLOBAL_CONFIG_FILE, XDG_*, ...) would let its shim
# start and apply them, and they may set CODEX_HOME or HOME and undo the isolation. Every other exported
# variable is unset in a subshell before exec, so the kept values stay in the environment (never on a
# command line, where ps and audit logs read them) and a path with = in it runs as it is. HOME (and
# CODEX_HOME, or Devin's XDG_* and TMPDIR) are always the private ones.
keep_names=" $keep_default ${keep_extra[*]+${keep_extra[*]}} "
compgen -e > /dev/null 2>&1 || die "this bash has no compgen, which judge.sh needs to clear codex's environment" 1
# Run only in a subshell. export -n, not unset: judge.sh's own variables keep their values even when
# the caller exported the same names (codex, jhome), and a readonly one leaves the environment too.
# No local: a local name would hide a caller's exported variable of the same name (n, f, e), and
# export -n would reach only the local. These functions run in a subshell, so their globals stay there.
clear_caller_env() {
  set -f  # a name from compgen is never a pattern
  for f in $(compgen -A function); do export -fn "$f"; done
  for n in $(compgen -e); do
    case "$keep_names" in *" $n "*) ;; *) export -n "$n" 2>/dev/null ;; esac
  done
}
clear_codex_env() {
  clear_caller_env
  export HOME="$judge_home" CODEX_HOME="$jhome"
}
# env_left <clear function> <the names it sets>: what a child would get, read from one (env -0): an
# entry bash cannot drop (a name that is not a variable name passes through it) stops the judge here,
# before the judge sees it. SHLVL, _, and PWD are a shell's own, set for every child.
# A function, not inline in $(...): bash 3.2 misreads a case pattern's ) inside a command substitution.
# env -0 that lists nothing (one without -0) must not pass for a clean environment: HOME is always
# there, so its absence fails the check (exit 1).
env_left() {
  "$1"
  seen_home=0
  while IFS= read -r -d '' e; do
    n="${e%%=*}"
    [ "$n" != HOME ] || seen_home=1
    case " $2 SHLVL _ PWD$keep_names" in *" $n "*) ;; *) printf ' %s' "$n" ;; esac
  done < <(env -0)
  [ "$seen_home" = 1 ]
}
# A token codex refreshes may come back as a file in place of the link (written aside, then renamed):
# write it back, or the user's login keeps the spent token. Only a login (a JSON object with tokens or
# OPENAI_API_KEY), only when the user's file is as it was at the start (their own codex may have
# refreshed it meanwhile), and atomically: a private file beside the link's target, synced and renamed
# over it, so a link the user keeps stays a link. Otherwise a WARN, and the user's login is kept.
login_note() { printf 'judge.sh: WARN: codex refreshed its login during the judge run; %s. If codex then says you are logged out, run `codex login`\n' "$1" >&2; }
keep_login() {
  [ -f "$jhome/auth.json" ] && [ ! -L "$jhome/auth.json" ] || return 0
  local t="$user_home/auth.json" l n=0 lockdir why
  while [ -L "$t" ] && [ "$n" -lt 20 ]; do
    l="$(readlink "$t")"; case "$l" in /*) t="$l" ;; *) t="${t%/*}/$l" ;; esac; n=$((n + 1))
  done
  # codex takes the auth.lock of its CODEX_HOME, then auth.json.lock, before it writes auth.json
  # (0.171.0, measured). The write-back takes the same locks in the same order in the user's
  # CODEX_HOME, waits at most VETDD_CODEX_LOCK_WAIT seconds (10), and compares and replaces while it
  # holds them, so a codex of the user's never writes between the compare and the rename.
  local lock_wait="${VETDD_CODEX_LOCK_WAIT:-10}"
  case "$lock_wait" in ''|*[!0-9]*) lock_wait=10 ;; esac
  lockdir="$(cd "$user_home" 2>/dev/null && pwd -P)" || { login_note "your CODEX_HOME cannot be entered, so it was not written back"; return 0; }
  why="$(perl -MFcntl=:flock,O_RDWR,O_CREAT -MJSON::PP -MDigest::SHA -MFile::Temp=tempfile -MIO::Handle -e '
    my ($src, $real, $dir, $want, $wait) = @ARGV;
    sub stop { print $_[0]; exit 1 }
    open(my $in, "<:raw", $src) or stop("it cannot be read, so it was not written back");
    my $data = do { local $/; <$in> }; close $in;
    my $obj = eval { JSON::PP->new->decode($data) };
    ref $obj eq "HASH" && (exists $obj->{tokens} || exists $obj->{OPENAI_API_KEY})
      or stop("it is not a login (a JSON object with tokens or OPENAI_API_KEY), so it was not written back");
    my @held;
    for my $name ("auth.lock", "auth.json.lock") {
      sysopen(my $fh, "$dir/$name", O_RDWR | O_CREAT, 0600) or stop("$name in your CODEX_HOME cannot be opened, so it was not written back");
      my $end = time + $wait;
      until (flock($fh, LOCK_EX | LOCK_NB)) {
        stop("a codex holds $name in your CODEX_HOME, so it was not written back") if time >= $end;
        select(undef, undef, undef, 0.1);
      }
      push @held, $fh;
    }
    my $d = Digest::SHA->new(256);
    open(my $cur, "<:raw", $real) or stop("your auth.json cannot be read, so it was not written back");
    $d->addfile($cur); close $cur;
    $d->hexdigest eq $want or stop("your auth.json changed meanwhile, so yours was kept");
    (my $rdir = $real) =~ s{/[^/]*$}{};
    my ($fh, $tmp) = eval { tempfile("auth.json.XXXXXX", DIR => $rdir, UNLINK => 0) } or stop("it could not be written back to $real");
    chmod 0600, $tmp;
    binmode $fh;
    unless ((print {$fh} $data) && $fh->flush && $fh->sync && close($fh) && rename($tmp, $real)) {
      unlink $tmp; stop("it could not be written back to $real");
    }
  ' "$jhome/auth.json" "$t" "$lockdir" "$auth_sum" "$lock_wait" 2>/dev/null)" \
    || login_note "${why:-it could not be written back to $t}"
}
# The private directories, removed on exit (codex's after its login is written back).
# A devin still running (an interrupt, a TERM from the caller) is stopped first, so it never writes
# into a directory being removed or into the next run's log. INT, TERM, and HUP (a closed terminal)
# exit through the EXIT trap.
# Every name the cleanup reads is set here, before the traps: a value from the caller's environment
# (jdir=...) never names a directory the cleanup changes.
priv=""; work=""; jdir=""; attempt_dir=""; d_work_ro=""; d_work_modes=""; dpriv=""; dws=""; d_root=""; d_ctl=""; d_pid=""; d_pgid=""; d_wpid=""; devin_version=""
# The names the login checks read (vetdd_login_values) too: a caller's exported user_home or d_cred
# never decides which logins a reply is checked against.
user_home=""; jhome=""; d_judged=""; d_hint=""; d_cred=""; d_cred_init=""; d_cred_seen=""; d_cred_sum=""; c_cred_init=""; d_cwd=""
cleanup() {
  vetdd_devin_remove
  [ -z "$priv" ] || { keep_login; rm -rf "$priv"; }
  # The judge input was read-only only while devin ran; vetdd_devin_remove gave each file its own
  # mode back, which may lack the write bit (a candidate's read-only folder): add it to remove them.
  [ -z "$work" ] || { chmod -R u+w "$work" 2>/dev/null; rm -rf "$work"; }
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# codex_config_check <python> <config.toml>: print why codex must not run on it and return 1, or
# return 0. What counts is the setting in effect: the top level with the table of the selected profile
# (profile = "<name>", [profiles.<name>]) over it. A model_provider other than openai, or
# openai_base_url, chatgpt_base_url, or forced_chatgpt_workspace_id, refuses; a provider only defined
# ([model_providers.x]) does not. A file that cannot be read as TOML refuses too. With system as a third
# argument (a file codex loads even with --ignore-user-config), an MCP server that is not turned off
# (enabled = false) refuses as well: codex would offer it to the judge, and what the judge read could
# reach it (-c mcp_servers={} does not remove one). An otel exporter that is not "none", at the top
# level or in the selected profile, refuses in every file. A file that is not a regular file (a FIFO,
# or a link to one) refuses without being read, so judge.sh never waits on it.
codex_config_check() {
  "$1" -I -c '
import os, stat, sys, tomllib
# Opened without waiting (a FIFO would wait for a writer) and read only when it is a regular file
# (checked on the open file, so it cannot be swapped between a check and the read).
try:
    fd = os.open(sys.argv[1], os.O_RDONLY | os.O_NONBLOCK)
except OSError:
    print("cannot be opened"); sys.exit(1)
if not stat.S_ISREG(os.fstat(fd).st_mode):
    os.close(fd); print("is not a regular file (a FIFO, a device, a directory, or a link to one), so it is not read"); sys.exit(1)
try:
    with os.fdopen(fd, "rb") as f:
        c = tomllib.load(f)
except Exception:
    print("cannot be read as TOML"); sys.exit(1)
eff = dict(c)
prof = c.get("profile")
if prof is not None:
    profs = c.get("profiles", {})
    if not isinstance(prof, str) or not isinstance(profs, dict) or not isinstance(profs.get(prof), dict):
        print("selects a profile that cannot be read"); sys.exit(1)
    eff.update(profs[prof])
bad = []
if eff.get("model_provider", "openai") != "openai":
    bad.append("model_provider")
bad += [k for k in ("openai_base_url", "chatgpt_base_url", "forced_chatgpt_workspace_id") if k in eff]
# An OpenTelemetry exporter (otel: exporter, trace_exporter, metrics_exporter, any *exporter) that is
# not "none" sends what codex logs, the tool output of what the judge read among it, to a collector
# no one authorized (Q4); a value that is not a table refuses too. The top level and the selected
# profile are checked each on its own: how codex merges the two otel tables is not relied on, so an
# exporter on in either refuses.
otels = [c.get("otel")]
if prof is not None:
    otels.append(profs[prof].get("otel"))
for otel in otels:
    if otel is not None and (not isinstance(otel, dict)
            or any(k.endswith("exporter") and v != "none" for k, v in otel.items())):
        bad.append("otel"); break
if len(sys.argv) > 2 and sys.argv[2] == "system":
    # The top level and the selected profile each: a profile table of servers is merged with the top
    # level one, never a replacement of it, so neither may hold a server that is on.
    tables = [c.get("mcp_servers")]
    if prof is not None:
        tables.append(profs[prof].get("mcp_servers"))
    for servers in tables:
        if servers is not None and not isinstance(servers, dict):
            bad.append("mcp_servers"); break
        if any(not (isinstance(v, dict) and v.get("enabled") is False) for v in (servers or {}).values()):
            bad.append("mcp_servers"); break
if bad:
    print("sets " + ", ".join(bad)); sys.exit(1)
' "$2" ${3:+"$3"} 2>/dev/null
}

# codex_skills_off <config.toml>: the -c value that keeps off the skills the file turns off
# (skills.config entries with enabled = false, under the profile it selects too), each by its name
# or path; nothing when there are none or no file. Returns 1 when the file is there but cannot be read
# (codex_config_refusal has found a python by then, or refused).
codex_skills_off() {
  local py="" c
  [ -e "$1" ] || return 0
  for c in python3.14 python3.13 python3.12 python3.11 python3; do
    command -v "$c" > /dev/null 2>&1 && "$c" -I -c 'import tomllib' > /dev/null 2>&1 && { py="$c"; break; }
  done
  [ -n "$py" ] || return 1
  "$py" -I -c '
import sys, tomllib
def tq(s):
    # A TOML basic string in ASCII: a quote and a backslash escaped, every other character outside
    # printable ASCII (a control character, DEL, one outside the BMP) as \uXXXX or \UXXXXXXXX.
    out = []
    for ch in s:
        o = ord(ch)
        if ch in "\"\\":
            out.append("\\" + ch)
        elif 0x20 <= o < 0x7f:
            out.append(ch)
        elif o > 0xFFFF:
            out.append("\\U%08X" % o)
        else:
            out.append("\\u%04X" % o)
    return "\"" + "".join(out) + "\""
import os, stat
try:
    fd = os.open(sys.argv[1], os.O_RDONLY | os.O_NONBLOCK)
    if not stat.S_ISREG(os.fstat(fd).st_mode):
        os.close(fd); sys.exit(1)
    with os.fdopen(fd, "rb") as f:
        c = tomllib.load(f)
except Exception:
    sys.exit(1)
lists = [c]
prof = c.get("profile")
if isinstance(prof, str) and isinstance(c.get("profiles"), dict) and isinstance(c["profiles"].get(prof), dict):
    lists.append(c["profiles"][prof])
out = []
for t in lists:
    sk = t.get("skills")
    cfg = sk.get("config") if isinstance(sk, dict) else None
    for e in cfg if isinstance(cfg, list) else []:
        if not isinstance(e, dict) or e.get("enabled") is not False:
            continue
        keys = ["%s = %s" % (k, tq(e[k])) for k in ("name", "path") if isinstance(e.get(k), str)]
        if keys:
            item = "{" + ", ".join(keys + ["enabled = false"]) + "}"
            if item not in out:
                out.append(item)
if out:
    print("skills.config=[" + ", ".join(out) + "]")
' "$1" 2>/dev/null
}

# codex_config_refusal <codex home>: print why codex must not run and return 1, or return 0. The
# files read: <codex home>/config.toml, and every .codex/config.toml from the working directory and
# from the judge's copy up to / (a project's config; --ignore-user-config does not load it on codex
# 0.171.0, but a later codex might), and the system's /etc/codex/config.toml and managed_config.toml,
# which codex 0.171.0 loads even with --ignore-user-config (VETDD_CODEX_SYSTEM_DIR replaces /etc/codex
# only under VETDD_TEST=1, for the tests). No file: no python is needed. Otherwise the first of python3.14
# to python3.11 and python3 that can import tomllib reads them; none refuses.
codex_config_refusal() {
  local files="" f d py="" c why kind sys=/etc/codex
  [ "${VETDD_TEST:-}" != 1 ] || [ -z "${VETDD_CODEX_SYSTEM_DIR:-}" ] || sys="$VETDD_CODEX_SYSTEM_DIR"
  [ ! -e "$1/config.toml" ] || files="$1/config.toml"
  for f in "$sys/config.toml" "$sys/managed_config.toml"; do
    [ ! -e "$f" ] || files="$files
$f"
  done
  for d in "$PWD" "$jdir"; do
    d="$(cd "$d" 2>/dev/null && pwd -P)" || continue
    while :; do
      f="$d/.codex/config.toml"
      if [ -e "$f" ]; then
        case "
$files
" in *"
$f
"*) ;; *) files="$files
$f" ;; esac
      fi
      [ "$d" != / ] || break
      d="$(dirname "$d")"
    done
  done
  files="$(printf '%s\n' "$files" | sed '/^$/d')"
  [ -n "$files" ] || return 0
  for c in python3.14 python3.13 python3.12 python3.11 python3; do
    command -v "$c" > /dev/null 2>&1 && "$c" -I -c 'import tomllib' > /dev/null 2>&1 && { py="$c"; break; }
  done
  [ -n "$py" ] || { printf '%s cannot be checked: no python3 with tomllib (3.11 or later) was found' "$(printf '%s' "$files" | head -n 1)"; return 1; }
  while IFS= read -r f; do
    kind=""; [ "$f" != "$sys/config.toml" ] && [ "$f" != "$sys/managed_config.toml" ] || kind=system
    why="$(codex_config_check "$py" "$f" $kind)" || { printf '%s %s' "$f" "${why:-cannot be checked}"; return 1; }
  done <<< "$files"
  return 0
}

# codex_preflight: check codex and lend it the user's login, for the codex judge (a codex model, or the
# fallback when Devin could not deliver). Every failure stops with exit 3 (1 for a local step).
codex_preflight() {
  command -v "$codex" >/dev/null 2>&1 \
    || die "codex CLI not found ($codex); install it (npm install -g @openai/codex) or set VETDD_CODEX_BIN" 3
  # The judge runs with a CODEX_HOME of its own that holds only a link to the user's auth.json and an
  # empty config.toml: the user's global instructions (AGENTS.md, AGENTS.override.md, which
  # --ignore-user-config still loads on codex 0.171.0), config (MCP servers, notify), skills, rules, and
  # sessions never reach it, so they cannot steer the grading. Its HOME is another directory of its
  # own, empty (no personal skills under ~/.agents/skills, no ~/auth.json).
  # It keeps no secret from the judge: the read-only sandbox reads the whole disk, the link included;
  # the reply's secret check covers what the judge quotes.
  user_home="${CODEX_HOME:-}"
  [ -n "$user_home" ] || { [ -n "${HOME:-}" ] || die "neither CODEX_HOME nor HOME is set; cannot find the codex login" 3; user_home="$HOME/.codex"; }
  case "$user_home" in /*) ;; *) user_home="$PWD/$user_home" ;; esac
  [ -f "$user_home/auth.json" ] \
    || die "the judge needs codex's file login, and $user_home/auth.json is missing (a keyring login cannot reach the judge's private CODEX_HOME); set cli_auth_credentials_store = \"file\" in $user_home/config.toml and run \`codex login\`" 3
  # --ignore-user-config drops the user's provider settings too, so the judge would go to OpenAI's
  # default endpoint: a config.toml that sends codex elsewhere stops the judge instead.
  # The private CODEX_HOME's config is empty, so codex goes to OpenAI's default endpoint: the user's
  # own config (and a project's) is read here, and one that sends codex elsewhere stops the judge.
  why="$(codex_config_refusal "$user_home")" || die "codex is not run: $why, which the judge ignores (it runs codex with --ignore-user-config, on OpenAI's default endpoint); judge with Devin, or run codex without that setting" 3
  # The login's values as they are at the start, in memory, for the reply check (codex may refresh
  # them during the run).
  c_cred_init="$c_cred_init
$(vetdd_codex_values "$user_home/auth.json")"
  # The user's login as it was at the start, as a sha256 the write-back compares with (a cksum can
  # collide; no copy of the login is kept anywhere).
  auth_sum="$(vetdd_sha256 "$user_home/auth.json")" || die "cannot read $user_home/auth.json" 3
  # One private directory (0700) holds the judge's CODEX_HOME and its HOME.
  priv="$(mktemp -d "${TMPDIR:-/tmp}/vetdd-codex.XXXXXX")" || die "cannot create a temporary directory" 1
  why="$(d_acl_clear "$priv")"
  [ -z "$why" ] || die "$why; set TMPDIR to a directory without one" 1
  jhome="$priv/codex"; judge_home="$priv/home"
  mkdir "$jhome" "$judge_home" || { rm -rf "$priv"; die "cannot create $jhome" 1; }
  ln -s "$user_home/auth.json" "$jhome/auth.json" || die "cannot link the codex login into $jhome" 1
  # An empty config.toml: -c mcp_servers={} does not remove the user's MCP servers (codex 0.171.0
  # still lists them), and a CODEX_HOME whose config holds none starts with none.
  ( umask 077 && : > "$jhome/config.toml" ) || die "cannot write an empty config.toml in $jhome" 1
  # Every codex call from here runs with the private HOME too, so codex is checked to start there before
  # exec. A codex that starts through a node version manager's shim (an npm install under mise, asdf,
  # Volta) looks for its versions under $HOME and fails there: it stops here with a clear message, not in
  # exec as a judge failure.
  left="$(env_left clear_codex_env "HOME CODEX_HOME")" || die "cannot read what codex's environment would hold: env -0 listed no HOME (an env without -0?)" 1
  [ -z "$left" ] || die "judge.sh cannot take these out of codex's environment:$(printf '%s' "$left" | vetdd_printable); unset them first" 3
  started="$(codex_private --version < /dev/null 2>&1)" \
    || die "codex ($codex) does not start with the judge's private HOME ($(printf '%s' "$started" | tail -n 1 | vetdd_printable)); a codex started through a node version manager's shim needs HOME. Install the standalone codex, or set VETDD_CODEX_BIN to a codex that starts without HOME" 3
  # gpt-6.2 models need codex 0.169.0 or later (an older one answers model_not_found). Stop here with what to
  # do. The version is read from codex's own "codex-cli X.Y.Z" line only (a wrapper's warning can carry
  # other numbers); a pre-release of 0.169.0 counts as older; a version that cannot be read is not
  # refused, so exec reports it as before.
  case "$(printf '%s' "$model" | tr 'A-Z' 'a-z')" in
    *gpt-6.2|*gpt-6.2-*)
      raw="$(printf '%s\n' "$started" | sed -n 's/^codex-cli \([^ ]*\).*/\1/p' | head -n 1)"
      noplus="${raw%%+*}"; core="${noplus%%-*}"  # +build metadata does not count; -pre-release does
      if printf '%s\n' "$core" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$'; then
        lowest="$(printf '%s\n%s\n' "$core" 0.169.0 | sort -t. -k1,1n -k2,2n -k3,3n | head -n 1)"
        if { [ "$core" != 0.169.0 ] && [ "$lowest" = "$core" ]; } || { [ "$core" = 0.169.0 ] && [ "$noplus" != "$core" ]; }; then
          die "codex $(printf '%s' "$raw" | vetdd_printable) is too old for $model, which needs codex 0.169.0 or later; update it (npm install -g @openai/codex), or pass --model / VETDD_MODEL_JUDGE with an older model" 3
        fi
      fi ;;
  esac
  # The flags (codex 0.159 and later) are checked on the codex that runs, so an older one stops here, not in exec.
  help="$(codex_private exec --help < /dev/null 2>/dev/null)"; missing=""
  for f in --ephemeral --ignore-user-config --ignore-rules --disable; do
    printf '%s\n' "$help" | grep -qe "$f" || missing="$missing $f"
  done
  [ -z "$missing" ] \
    || die "codex ($codex) has no exec$missing, which the judge's isolation needs; update it (npm install -g @openai/codex)" 3
  # The login stays in the linked auth.json whatever codex's default store (keyring, auto): the user's
  # config.toml, where they chose the file store, is not read here.
  login="$(codex_private login status -c 'cli_auth_credentials_store="file"' < /dev/null 2>&1)" \
    || die "codex is not logged in ($(printf '%s' "$login" | vetdd_printable)); run \`codex login\` first" 3
}
codex_private() ( clear_codex_env && exec "$codex" "$@" )

# Every temporary file lives in one private directory. The judge's working directory is a copy
# inside it, so a relative path from there reaches only the copy and this directory, never the
# run directory (variants.json, synthesis.md). This is not isolation: the read-only sandbox stops
# writes, not reads, and an absolute path still reaches the run directory. Keeping the judge out
# rests on the relative paths, on nothing in the copy naming the original path (the blind check
# below refuses those paths), and on the prompt.
work="$(mktemp -d "${TMPDIR:-/tmp}/vetdd-judge.XXXXXX")" || die "cannot create a temporary directory" 1
# An access control list TMPDIR passes on (one that lets others read) would reach the judge input,
# codex's output (which may quote a login), and the reply: it is cleared before anything is made here.
why="$(d_acl_clear "$work")"
[ -z "$why" ] || die "$why; set TMPDIR to a directory without one" 1
jdir="$work/judge"
mkdir "$jdir" "$work/args" || die "cannot create $jdir" 1
vetdd_outside_git_worktree "$work" \
  || die "the temporary directory $work is inside a git repository, or git cannot tell; set TMPDIR to a directory outside any repository" 1
IFS=, read -r -a label_list <<< "$labels"
for l in "${label_list[@]}"; do
  cp -R "$cand/$l" "$jdir/$l" || die "cannot copy $cand/$l" 1
done
cp "$rubric" "$jdir/rubric.md" || die "cannot copy the rubric" 1
# The rubric as the judge gets it: the copy's bytes, so a --rubric changed later does not move it.
rubric_sum="$(vetdd_sha256 "$jdir/rubric.md")" || die "cannot read the copy of the rubric" 1

# write_path_words <file>: in an A/B eval (variants.json in the run directory above the candidates),
# the absolute paths that would lead the judge from the copy back to variants.json, one per line,
# each as given and with symlinks resolved: the candidates directory, the run directory, and the
# run directory's git root. A final verdict (no variants.json) has no such map to hide, and its
# logs name the project's paths, often the candidates' own; it gets no path words. $HOME is not added
# as such, but it becomes a word when it is the git root (a dotfiles repository), which only refuses
# more. "/" would match every path; it is skipped. Each path is also written with every "/" as
# JSON's "\/" (\/Users\/x\/...). sanitize-candidates.sh collects the same paths.
write_path_words() {
  local run d p top cdup list=""
  : > "$1" || die "cannot write $1" 1
  run="${cand%/*}"; [ -n "$run" ] || run="/"
  [ -f "$run/variants.json" ] || return 0
  # Resolve every form separately and stop on a failure, so a path never drops out of the list.
  for d in "$cand" "$run"; do
    p="$(cd "$d" && pwd -P)" && [ -n "$p" ] || die "cannot resolve $d" 1
    list="$list$d
$p
"
  done
  if top="$(git -C "$run" rev-parse --show-toplevel 2>/dev/null)" && [ -n "$top" ]; then
    p="$(cd "$top" && pwd -P)" && cdup="$(git -C "$run" rev-parse --show-cdup)" && [ -n "$p" ] \
      || die "cannot resolve the git root of $run" 1
    list="$list$top
$p
"
    # The root as the user wrote it: the run directory's path with git's "../" steps, which count
    # from the resolved path. Through a symlink that may land elsewhere ($HOME, "/"); such a form
    # is not the root and is dropped.
    if d="$(cd "$run/$cdup" 2>/dev/null && pwd)" && [ "$(cd "$d" 2>/dev/null && pwd -P)" = "$p" ]; then
      list="$list$d
"
    fi
  fi
  list="$(printf '%s' "$list" | awk '$0 != "/"')" || die "cannot list the paths of $cand" 1
  [ -n "$list" ] || return 0
  { printf '%s\n' "$list"; printf '%s\n' "$list" | sed 's|/|\\/|g'; } > "$1" || die "cannot write $1" 1
}

# The judge's input: the copy, and every value that reaches the prompt besides the rubric.
printf '%s\n' "$eval_id" > "$work/args/eval-id"
printf '%s\n' "$run_id" > "$work/args/run-id"
printf '%s\n' "$extra_layout" > "$work/args/extra-layout"
write_path_words "$work/args/paths"
set -- "$jdir" --profile judge \
  --file "$work/args/eval-id" --file "$work/args/run-id" --file "$work/args/extra-layout" \
  --extra-words "$work/args/paths"
[ -z "$conditions" ] || set -- "$@" --file "$conditions"
[ -z "$extra_words" ] || set -- "$@" --extra-words "$extra_words"
for g in ${allow_secrets[@]+"${allow_secrets[@]}"}; do set -- "$@" --allow-secrets "$g"; done
for g in ${allow_words[@]+"${allow_words[@]}"}; do set -- "$@" --allow-words "$g"; done
# A final verdict (no variants.json) has no variant to hide: product words such as a button variant
# or a CSS baseline do not stop it; winner and model names still do.
# Only one label and no variants.json is a final verdict: a hand-made pair (a calibration) keeps the
# origin words checked.
jrun="${cand%/*}"; [ -n "$jrun" ] || jrun="/"
nlabels="$(find "$jdir" -mindepth 1 -maxdepth 1 -type d -name 'c[0-9]*' | wc -l | tr -d ' ')"
[ -f "$jrun/variants.json" ] || [ "$nlabels" != 1 ] || set -- "$@" --final
blind="$("$here/check-blind.sh" "$@" 2>&1)"
case $? in
  0) ;;
  1) # Name the argument files by their option, not by their temporary path.
     printf '%s\n' "$blind" | awk -v p="$work/args/" '{
       while ((i = index($0, p)) > 0) $0 = substr($0, 1, i - 1) "--" substr($0, i + length(p)); print }'
     die "the judge's input is not blind; sanitize the candidates (sanitize-candidates.sh) and the arguments first" 4 ;;
  *) die "check-blind.sh could not run: $blind" ;;
esac
# The argument files sit next to the judge's working directory and name the paths it must not
# reach (args/paths); they served the check and go before the judge starts.
rm -rf "$work/args" && [ ! -e "$work/args" ] || die "cannot remove $work/args before the judge starts" 1

# render_block <n>: the n-th fenced block of the prompt template, rendered in one pass, so a value that
# contains "{{slot}}" is never expanded again. Block 1 is every judge's prompt; block 2 is the output
# contract the Devin judge also gets (it has no --output-schema), with the schema as {{schema}}.
cond_text="none recorded"
[ -z "$conditions" ] || cond_text="$(cat "$conditions")"
render_block() {
  V_rubric="$(cat "$jdir/rubric.md")" V_conditions="$cond_text" V_rubric_version="$version" \
  V_eval_id="$eval_id" V_run_id="$run_id" V_extra_layout="$extra_layout" \
  V_schema="$(cat "$skill/schemas/verdict.schema.json")" awk -v want="$1" '
    /^```/ { if (inside) { if (block == want) { closed = 1; exit } inside = 0; next } inside = 1; block++; next }
    inside && block == want {
      line = $0; rendered = ""
      while (match(line, /[{][{][a-z_]+[}][}]/)) {
        key = "V_" substr(line, RSTART + 2, RLENGTH - 4)
        rendered = rendered substr(line, 1, RSTART - 1) ((key in ENVIRON) ? ENVIRON[key] : substr(line, RSTART, RLENGTH))
        line = substr(line, RSTART + RLENGTH)
      }
      print rendered line
    }
    END { if (!closed) exit 3 }
  ' "$skill/references/judge-prompt.md"
}
render_block 1 > "$work/prompt.txt" || die "cannot render references/judge-prompt.md" 1

invoked_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
mkdir -p "${log%/*}" || die "cannot create ${log%/*}" 1
# Owner-only (the directory is 0700, the log 0600): the log may hold what the judge read.
attempt_dir="$(mktemp -d "${final_log%.log}.attempt.XXXXXX")" || die "cannot create an attempt directory beside $final_log" 1
# An access control list the log folder passes on (one that lets others read) would reach the log and
# a held reply: it is cleared from the attempt directory before anything is written in it.
why="$(d_acl_clear "$attempt_dir")"
[ -z "$why" ] || die "$why ($attempt_dir); the judge log is not written there" 1
# A default list judge.sh cannot see (Linux with no getfacl) still widens what umask 077 creates: the
# mode is set by hand, here and on every file before it is moved beside the log (chmod also lowers
# such a list's mask, so its entries grant nothing).
chmod 700 "$attempt_dir" || die "cannot make $attempt_dir owner-only; the judge log is not written there" 1
log="$attempt_dir/judge.log"
( umask 077 && : > "$log" && chmod 600 "$log" ) || die "cannot write $log" 1
# An earlier version kept devin's export beside the log; one left from an earlier run is not this one's.
rm -f "${final_log%.log}.devin-export.json"
# Both logins' values as they are at the start, in memory, whichever judge runs: another session may
# refresh either file during the run, and the judge may have read the value it held before.
d_cred_init="$(d_cred_values "${XDG_DATA_HOME:-${HOME:-/nonexistent}/.local/share}/devin/credentials.toml")"
c_cred_init="$(vetdd_codex_values "${CODEX_HOME:-${HOME:-/nonexistent}/.codex}/auth.json")"
if [ "$engine" = devin ]; then
  if ! vetdd_devin_judge; then
    # Devin's root (its copy, prompt, output, export) goes before anything else reads the disk: the
    # fallback judges afresh, never next to the failed judge's scores.
    vetdd_devin_remove
    if [ -n "${d_judged:-}" ]; then
      # Under VETDD_JUDGE_FALLBACK=none only Devin's provider is agreed: name no codex model.
      d_hint="Run it again."
      [ "$judge_fallback" = none ] || [ -z "$fallback_model" ] \
        || d_hint="Run it again, or judge it with a codex model named in --model (--model $fallback_model)."
      die "the Devin judge ($model) ran on the candidates but could not deliver ($(printf '%s' "$fallback_reason" | vetdd_printable)); a candidate's text could have caused that, so the judge input does not go to codex and the run is stopped. $d_hint" 3
    fi
    if [ "$judge_fallback" = none ]; then
      die "the Devin judge ($model) could not deliver ($(printf '%s' "$fallback_reason" | vetdd_printable)), and VETDD_JUDGE_FALLBACK=none keeps the judge input from going to codex; the run is blocked" 3
    fi
    # lib/devin-judge.sh set fallback_reason; die names it too if codex fails as well.
    fallback_from="$model"; model="$fallback_model"; engine=codex; devin_version=""
    # The record's time is when the judge that delivered was asked.
    invoked_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'judge.sh: the Devin judge (%s) could not deliver: %s; falling back to Codex (%s)\n' \
      "$fallback_from" "$(printf '%s' "$fallback_reason" | vetdd_printable)" "$model" >&2
    printf '=== codex judge (fallback from %s: %s) ===\n' "$fallback_from" "$fallback_reason" >> "$log"
  fi
fi
if [ "$engine" = codex ]; then
  codex_judging=1
  codex_preflight
  # HOME is the private, empty home: codex finds personal skills under ~/.agents/skills. The judge's shell
  # gets the core variables only (HOME, PATH, USER, ...): CODEX_HOME and the caller's own stay out.
  # The -c keys are read, not ignored: codex 0.159.1 refuses an unknown value of each (measured).
  # --disable apps: codex 0.171.0 offers ChatGPT's connected tools (mcp__codex_apps__: mail, GitHub,
  # Drive, ...) even with --ignore-user-config and a read-only sandbox, and codex itself calls them,
  # outside the sandbox and the network limits; with it, none is offered (measured 2026-12-09).
  # The skills the user turned off in their config.toml stay off: --ignore-user-config drops that list.
  skills_off="$(codex_skills_off "$user_home/config.toml")" \
    || die "codex is not run: the skills turned off in $user_home/config.toml cannot be read" 3
  codex_private exec -s read-only -C "$jdir" -m "$model" -c "model_reasoning_effort=\"$effort\"" \
    --ephemeral --ignore-user-config --ignore-rules --disable apps -c 'notify=[]' -c project_doc_max_bytes=0 -c 'web_search="disabled"' -c 'shell_environment_policy.inherit="core"' \
    -c 'cli_auth_credentials_store="file"' ${skills_off:+-c "$skills_off"} \
    --skip-git-repo-check --output-schema "$skill/schemas/verdict.schema.json" -o "$work/reply.json" \
    < "$work/prompt.txt" > "$work/codex.out" 2>&1
  rc=$?
  # codex's own output goes to the log, and its tail to the terminal, only when it holds nothing
  # secret-shaped, no long base64-shaped run, and no login value (as devin's output does).
  if d_log_checked "codex" "$work/codex.out" lenient; then codex_shown=1; else codex_shown=""; fi
  # Where codex's output is: the log holds it only when it was not held back.
  if [ -n "$codex_shown" ]; then codex_where="full output in $log"
  else codex_where="codex's output was held back ($d_held_why), so $log holds only a line saying so"; fi
  if [ "$rc" -ne 0 ]; then
    # Control characters stripped so the output cannot drive the terminal.
    if [ -n "$codex_shown" ]; then grep -v 'rmcp::transport' "$work/codex.out" | tail -n 5 | vetdd_printable >&2
    else printf "judge.sh: codex's output was held back from the log and the terminal (%s)\n" "$d_held_why" >&2; fi
    die "codex exec failed (exit $rc); $codex_where. codex runs with an allowlisted environment (PATH, locale, proxy, SSL_CERT_FILE, CODEX_CA_CERTIFICATE): if it needs another variable of yours, name it in VETDD_JUDGE_KEEP_ENV" 6
  fi
  # A codex that exits 0 but writes no reply is a failed judge, not a reply to check for logins.
  [ -s "$work/reply.json" ] || die "codex exited 0 but wrote no reply; $codex_where" 6
  codex_judging=""
fi

# The reply may quote what the judge read, and a candidate's text can steer it to a file outside the
# copy (~/.aws/credentials). <out> may be committed, so a secret-shaped reply is never written there.
# Every kind, always: --allow-secrets covers input paths a human checked, not what the judge may
# have read outside the copy and quoted.
# Every judge's reply (codex's too) is checked against the values of the logins it could read and
# quote: devin's credentials and codex's auth.json (as at the start, as now, and as codex refreshed it
# in its private CODEX_HOME). First: a reply that matches is never kept, not even beside the log.
# A login kept only in a keyring has no values here.
login_values="$(vetdd_login_values)"
if [ -n "$login_values" ]; then
  lv_rc=0; printf '%s\n' "$login_values" | vetdd_cred_match "$work/reply.json" || lv_rc=$?
  login_values=""
  [ "$lv_rc" -eq 1 ] \
    || die "the judge's reply quotes a value of a login (devin's credentials or codex's auth.json), or could not be checked against them; it was not written to $out, and nothing of it was kept" 8
fi

# keep_held <built> <file>: copy <built> to <file> through the attempt directory (no access control
# list: a copy made straight in the log folder would inherit its list; a rename keeps the file's own).
keep_held() {
  ( umask 077 && rm -f "$attempt_dir/held.tmp" "$2" && cp "$1" "$attempt_dir/held.tmp" \
      && chmod 600 "$attempt_dir/held.tmp" && mv -f "$attempt_dir/held.tmp" "$2" ) \
    || die "cannot keep the reply at $2" 1
}

# hold_reply <file>: write the reply to <file> (owner only) with every string value that holds a
# secret shape or an encoded run replaced by "[held: N characters]" (a run split over several strings:
# each string with a piece of it); when the result still holds one
# (a key, a number), only why and how long: the reply is never kept whole.
hold_max=500
hold_reply() {
  local paths p hit idx='[]' i=0 h="$work/held.json" bytes
  bytes="$(wc -c < "$work/reply.json" | tr -d ' ')"
  # Built and checked in the work area (removed on exit); only a result that passed is copied out.
  if ! jq -e . "$work/reply.json" > /dev/null 2>&1; then
    jq -n --argjson b "$bytes" '{held: "the reply is not JSON and holds text shaped like a secret; it is not kept", bytes: $b}' > "$h" \
      || die "cannot keep the reply at $1" 1
    keep_held "$h" "$1"
    return 0
  fi
  paths="$(jq -c '[paths(strings)] | .[]' "$work/reply.json")" || die "cannot read the reply to hold it" 1
  # Each string is checked on its own (a jq and the checks each): past $hold_max strings, only the
  # reply's size is kept, so a reply cannot make this step run for long.
  if [ "$(printf '%s\n' "$paths" | grep -c .)" -gt "$hold_max" ]; then
    jq -n --argjson b "$bytes" --argjson m "$hold_max" \
      '{held: "the reply holds more than \($m) strings and text shaped like a secret; only its size is kept", bytes: $b}' > "$h" \
      || die "cannot keep the reply at $1" 1
    keep_held "$h" "$1"
    return 0
  fi
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    # The string is named by its index, never by its path: a path holds the reply's keys, which may
    # be the secret, and a command line can be read by other processes.
    jq -j --argjson i "$i" '[paths(strings)][$i] as $p | getpath($p)' "$work/reply.json" > "$work/held.value" \
      || die "cannot read the reply to hold it" 1
    hit="$(vetdd_find_secrets judge-reply < "$work/held.value")" || hit=x
    [ -n "$hit" ] || hit="$(vetdd_encoded_runs "$work/held.value" "$jdir" "$work/prompt.txt")" || hit=x
    [ -z "$hit" ] || idx="$(jq -c --argjson i "$i" '. + [$i]' <<< "$idx")"
    i=$((i + 1))
  done <<< "$paths"
  rm -f "$work/held.value"
  jq --argjson idx "$idx" '. as $r | reduce ([paths(strings)] | to_entries[]
      | select(.key as $k | $idx | index($k))) as $e ($r; setpath($e.value; "[held: \(getpath($e.value) | length) characters]"))' \
      "$work/reply.json" > "$h" || die "cannot keep the reply at $1" 1
  # A run split into pieces over several strings is found only in the whole reply (no one string
  # holds it): then every string with a piece (8 or more base64 letters with upper case or a digit
  # among them) is held as well, and the reply checked again.
  # A check that fails counts as a hit, as above: the reply is then not kept, only why and its size.
  local shapes runs why=""
  shapes="$(vetdd_find_secrets judge-reply < "$h")" || why=failed
  runs="$(vetdd_encoded_runs "$h" "$jdir" "$work/prompt.txt")" || why=failed
  if [ -z "$why" ] && [ -z "$shapes" ] && [ -n "$runs" ]; then
    jq '. as $r | reduce paths(strings) as $p ($r; getpath($p) as $v
        | if ([$v | match("[A-Za-z0-9+]{8,}"; "g") | .string | test("[A-Z0-9]")] | any)
          then setpath($p; "[held: \($v | length) characters]") else . end)' "$h" > "$h.pieces" \
      && mv -f "$h.pieces" "$h" || die "cannot keep the reply at $1" 1
    shapes="$(vetdd_find_secrets judge-reply < "$h")" || why=failed
    runs="$(vetdd_encoded_runs "$h" "$jdir" "$work/prompt.txt")" || why=failed
  fi
  if [ -n "$why" ]; then
    jq -n --argjson b "$bytes" \
      '{held: "the reply could not be checked again after its strings were held; it is not kept", bytes: $b}' > "$h" \
      || die "cannot keep the reply at $1" 1
  elif [ -n "$shapes" ] || [ -n "$runs" ]; then
    jq -n --argjson b "$bytes" \
      '{held: "the reply holds text shaped like a secret outside its strings; it is not kept", bytes: $b}' > "$h" \
      || die "cannot keep the reply at $1" 1
  fi
  keep_held "$h" "$1"
}

reply_hits="$(vetdd_find_secrets judge-reply < "$work/reply.json")" \
  || die "the secret check on the judge's reply failed; nothing was written to $out" 1
if [ -n "$reply_hits" ]; then
  printf '%s\n' "$reply_hits" | vetdd_printable >&2
  # Keep the reply beside this attempt's log (its own directory, gitignored, outside the run directory,
  # so another attempt of the same ids never overwrites it) so a human can read it, with each string
  # that holds what was found replaced by its length.
  held="$attempt_dir/reply.json"; restore="${out%.json}.held.json"
  # Quoted (printf %q) so a path with a space or a quote runs as printed.
  restore_cmd="$(printf '%q ' "$here/check-verdict.sh" "$restore" --rubric "$rubric" --labels "$labels" \
    --eval-id "$eval_id" --run-id "$run_id" --rubric-version "$version")"; restore_cmd="${restore_cmd% }"
  hold_reply "$held"
  die "the judge's reply holds text shaped like a secret; it was not written to $out (--allow-secrets does not apply to the reply), and no $out.meta.json is written: the rubric the judge was given has sha256 $rubric_sum. Read the judge log ($log) and the reply ($held, each string that held a hit replaced whole by its length, the judge's own words in it too) locally: if the hit only quotes test data you allowed and each held string was nothing but that data, put it back in a copy of the reply at $restore (never at $out: a verdict and meta file there are an earlier run's, and stay together), check that $rubric still has that sha256 before you run check-verdict.sh, then run $restore_cmd; if a held string also carried the judge's words (a citation, a reason), they cannot be put back by hand: grade the run again; otherwise treat the run as blocked" 8
fi

# A long run of base64 letters (upper case, lower case, and digits together) is how a secret the
# judge read outside its copy (a key, a token file) would be carried past the checks above, which
# match shapes and devin's own login. Hex (a sha256 a reply quotes) has no upper case and passes; "/",
# "_", and "-" end a run, so a long path or identifier with separators passes too. This narrows the
# limit in README (the judge can read outside its copy); it does not close it: a secret re-encoded
# otherwise (short pieces, other encodings) still passes. Devin's reads are narrowed by its sandbox
# profile (lib/devin-judge.sh); codex's are not.
enc_hits="$(vetdd_encoded_runs "$work/reply.json" "$jdir" "$work/prompt.txt")" || die "the encoded-text check on the judge's reply failed; nothing was written to $out" 1
if [ -n "$enc_hits" ]; then
  printf '%s\n' "$enc_hits" >&2
  held="$attempt_dir/reply.json"; restore="${out%.json}.held.json"
  # Quoted (printf %q) so a path with a space or a quote runs as printed.
  restore_cmd="$(printf '%q ' "$here/check-verdict.sh" "$restore" --rubric "$rubric" --labels "$labels" \
    --eval-id "$eval_id" --run-id "$run_id" --rubric-version "$version")"; restore_cmd="${restore_cmd% }"
  hold_reply "$held"
  die "the judge's reply holds a long base64-shaped run (it may carry a secret the judge read); it was not written to $out, and no $out.meta.json is written: the rubric the judge was given has sha256 $rubric_sum. Read the judge log ($log) and the reply ($held, each string that held the run replaced by its length) locally; if the run is harmless, put it back in a copy of the reply at $restore (never at $out: a verdict and meta file there are an earlier run's, and stay together), check that $rubric still has that sha256 before you run check-verdict.sh, then run $restore_cmd" 8
fi

cp "$work/reply.json" "$out" || die "cannot write $out" 1
allowed='[]'
for g in ${allow_secrets[@]+"${allow_secrets[@]}"}; do
  allowed="$(jq -c --arg g "$g" '. + [$g]' <<< "$allowed")" || die "cannot record --allow-secrets" 1
done
awords='[]'
for g in ${allow_words[@]+"${allow_words[@]}"}; do
  awords="$(jq -c --arg g "$g" '. + [$g]' <<< "$awords")" || die "cannot record --allow-words" 1
done
# family is the judge model's maker (principle 6): cognition for Devin's SWE models, codex for OpenAI's
# (the name earlier records used). A Devin model names its effort, so effort is null there.
jq -n --arg model "$model" --arg effort "$effort" --arg invoked_at "$invoked_at" --arg log "$final_log" \
  --argjson allowed "$allowed" --argjson awords "$awords" --arg rubric_sum "$rubric_sum" \
  --arg engine "$engine" --arg reason "$fallback_reason" --arg from "$fallback_from" --arg dver "$devin_version" \
  '{model: $model, effort: (if $engine == "devin" then null else $effort end), invoked_at: $invoked_at,
    family: (if $engine == "devin" then "cognition" else "codex" end), judge_engine: $engine,
    devin_version: (if $dver == "" or $engine != "devin" then null else $dver end),
    fallback_from: (if $from == "" then null else $from end),
    fallback_reason: (if $reason == "" then null else $reason end), log: $log,
    allowed_secrets: $allowed, allowed_words: $awords, rubric_sha256: $rubric_sum}' > "$out.meta.json" \
  || die "cannot write $out.meta.json" 1
# The verdict and its meta are written: this attempt's log becomes the run's log (until here a failed
# attempt left the earlier one, which the earlier verdict's meta names, as it was).
chmod 600 "$log" || die "cannot make $log owner-only; it is left there, not moved to $final_log" 1
mv -f "$log" "$final_log" || die "cannot move the judge log to $final_log" 1
rmdir "$attempt_dir" 2>/dev/null
log="$final_log"
printf 'judge log: %s\n' "$log"

# The verdict is checked against the rubric the judge was given, byte for byte: a judge that changed
# its copy would otherwise move the criteria check-verdict.sh grades against (rubric_sha256 above).
[ "$(vetdd_sha256 "$jdir/rubric.md" 2>/dev/null)" = "$rubric_sum" ] \
  || die "the rubric copy changed while the judge ran (its sha256 is no longer $rubric_sum); the verdict is left at $out, unchecked" 7
"$here/check-verdict.sh" "$out" --rubric "$jdir/rubric.md" --labels "$labels" \
  --eval-id "$eval_id" --run-id "$run_id" --rubric-version "$version"
rc=$?
case "$rc" in
  0) ;;
  12[6-9]|1[3-9][0-9]|2[0-9][0-9]) die "check-verdict.sh could not run (exit $rc); the verdict is left at $out, unchecked" 7 ;;
  *) die "the verdict failed its checks; left at $out" 5 ;;
esac
