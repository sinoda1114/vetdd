# The Devin CLI judge for judge.sh (sourced; it reads judge.sh's globals: model, jdir, work, log,
# devin_timeout, keep_names, and the functions clear_caller_env, env_left, die). Added 2026-12-07,
# when the default judge moved from gpt-6.2-sol on codex to Cognition's SWE-2.1 (swe-2-1-high) on Devin
# CLI; judge.sh's header says why and how the fallback to codex works.
#
# No local variables in the functions that reach clear_caller_env (judge.sh explains why): their names
# start with d_ instead.

# vetdd_is_devin_model <name>: a model whose name starts with swe- (any case) runs on Devin; models.sh
# tells the engines apart with the same rule.
vetdd_is_devin_model() {
  case "$(printf '%s' "$1" | tr 'A-Z' 'a-z')" in swe-*) return 0 ;; *) return 1 ;; esac
}

# vetdd_devin_config <user config>: the judge's devin/config.json on stdout. Only devin.org_id comes from
# the user's config (when it has one); nothing else of theirs (permission mode, MCP servers, rules
# sources) reaches the judge. Every source of other tools' instructions is off (read_config_from), only
# the read-only tools are allowed, edits, writes, the web, MCP, and Fetch are denied, and the shell
# sandbox's network is limited to a domain that does not exist. No Read(...) deny is listed: Devin's
# file-read tools do not honor them (only its shell sandbox does), so they would promise what they do
# not keep.
vetdd_devin_config() {
  d_org=""
  if [ -f "$1" ]; then
    d_org="$(jq -r '.devin.org_id // empty | strings' "$1" 2>/dev/null)" || d_org=""
  fi
  jq -n --arg org "$d_org" '{version: 1}
    + (if $org == "" then {} else {devin: {org_id: $org}} end)
    + {shell: {setup_complete: true},
       read_config_from: {agents_standard: false, cursor: false, windsurf: false, claude: false,
                          copilot: false, codex: false, kiro: false, opencode: false, zed: false},
       permissions: {
         allow: ["read", "grep", "glob"],
         deny: ["edit", "write", "notebook_edit", "web_search", "webfetch", "mcp__*",
                "mcp_list_servers", "mcp_list_tools", "mcp_call_tool", "mcp_read_resource",
                "browser_preview", "read_page_content",
                "Fetch(https://*)", "Fetch(http://*)", "Fetch(domain:*)"]},
       sandbox: {allowed_domains: ["no-network.invalid"], network_mode: "limited"}}'
}

# Run only in a subshell (as clear_codex_env): the caller's environment goes, then the private HOME,
# config, and TMPDIR, and the user's XDG_DATA_HOME, where devin keeps its login.
clear_devin_env() {
  clear_caller_env
  export HOME="$d_home" XDG_CONFIG_HOME="$d_cfg" XDG_DATA_HOME="$d_data" TMPDIR="$d_tmp" TERM=dumb
}

# d_run_limited <seconds> <stdout file> <stderr file> <devin args>...: devin in the judge's copy with
# the private environment, killed after <seconds> (macOS has no timeout(1)); a kill leaves
# $dpriv/timed-out. Returns devin's exit code. Both background jobs close fd 3, which bats watches.
d_run_limited() {
  d_limit="$1"; d_o="$2"; d_e="$3"; shift 3
  rm -f "$dpriv/timed-out"
  ( cd "$jdir" && clear_devin_env && exec "$d_bin" "$@" ) < /dev/null > "$d_o" 2>> "$d_e" 3>&- &
  d_pid=$!
  ( trap 'kill "$d_s" 2>/dev/null; exit 0' TERM
    sleep "$d_limit" & d_s=$!; wait "$d_s"
    kill -0 "$d_pid" 2>/dev/null || exit 0
    : > "$dpriv/timed-out"; kill -TERM "$d_pid" 2>/dev/null
    sleep 5 & d_s=$!; wait "$d_s"
    kill -KILL "$d_pid" 2>/dev/null ) > /dev/null 2>&1 3>&- &
  d_wpid=$!
  wait "$d_pid"; d_rc=$?
  kill "$d_wpid" 2>/dev/null; wait "$d_wpid" 2>/dev/null
  return "$d_rc"
}

# vetdd_devin_judge: run the Devin judge on $work/prompt-devin.txt and leave the JSON object of its
# reply in $work/reply.json (return 0), or set fallback_reason and return 1 when Devin cannot deliver:
# devin missing, not logged in, a nonzero exit, past $devin_timeout seconds, no output, an agent step
# of its export on a model other than $model (or none), or no JSON object in its output. A local step
# that fails (a temporary directory, a write) stops judge.sh with exit 1, as it does for codex.
vetdd_devin_judge() {
  d_bin="${VETDD_DEVIN_BIN:-devin}"
  command -v "$d_bin" >/dev/null 2>&1 \
    || { fallback_reason="devin CLI not found ($(printf '%s' "$d_bin" | vetdd_printable)); install it and run \`devin auth login\`, or set VETDD_DEVIN_BIN"; return 1; }
  [ -n "${HOME:-}" ] || { fallback_reason="HOME is not set, so devin's config and login cannot be found"; return 1; }
  d_data="${XDG_DATA_HOME:-$HOME/.local/share}"
  case "$d_data" in /*) ;; *) d_data="$PWD/$d_data" ;; esac
  dpriv="$(mktemp -d "${TMPDIR:-/tmp}/vetdd-devin.XXXXXX")" || die "cannot create a temporary directory" 1
  d_home="$dpriv/home"; d_cfg="$dpriv/config"; d_tmp="$dpriv/tmp"
  mkdir "$d_home" "$d_cfg" "$d_cfg/devin" "$d_tmp" || die "cannot create the directories of $dpriv" 1
  vetdd_devin_config "${XDG_CONFIG_HOME:-$HOME/.config}/devin/config.json" > "$d_cfg/devin/config.json" \
    || die "cannot write devin's config in $d_cfg" 1
  left="$(env_left clear_devin_env "HOME XDG_CONFIG_HOME XDG_DATA_HOME TMPDIR TERM")" \
    || die "cannot read what devin's environment would hold: env -0 listed no HOME (an env without -0?)" 1
  [ -z "$left" ] || { fallback_reason="judge.sh cannot take these out of devin's environment:$(printf '%s' "$left" | vetdd_printable)"; return 1; }
  # The login is checked in the same private environment the judge runs in, so a login devin cannot
  # find there is caught here, not as a failed run.
  d_rc=0
  d_run_limited 60 "$dpriv/auth.out" "$dpriv/auth.err" auth status || d_rc=$?
  if ! grep -q '^Logged in' "$dpriv/auth.out" 2>/dev/null; then
    fallback_reason="devin is not logged in ($(cat "$dpriv/auth.out" "$dpriv/auth.err" 2>/dev/null | head -n 1 | vetdd_printable)); run \`devin auth login\`"
    return 1
  fi
  printf '=== devin judge (%s) ===\n' "$model" >> "$log"
  d_rc=0
  d_run_limited "$devin_timeout" "$work/devin.out" "$log" --model "$model" --sandbox --permission-mode autonomous \
    --respect-workspace-trust false --process-model in-process --export "$dpriv/export.json" \
    --prompt-file "$work/prompt-devin.txt" -p || d_rc=$?
  { printf '=== devin stdout ===\n'; cat "$work/devin.out"; } >> "$log" 2>/dev/null
  # The export names the model of every agent step and the files it read: kept beside the log.
  [ ! -f "$dpriv/export.json" ] || cp "$dpriv/export.json" "${log%.log}.devin-export.json" 2>/dev/null || true
  if [ -e "$dpriv/timed-out" ]; then
    fallback_reason="devin timed out after ${devin_timeout}s (VETDD_DEVIN_TIMEOUT)"; return 1
  fi
  [ "$d_rc" -eq 0 ] || { fallback_reason="devin exited $d_rc (its output is in $log)"; return 1; }
  grep -q '[^[:space:]]' "$work/devin.out" 2>/dev/null || { fallback_reason="devin returned no output"; return 1; }
  d_names="$(jq -r '[.steps[]? | select(.source == "agent") | .model_name | tostring | ascii_downcase] | unique | join(",")' \
    "$dpriv/export.json" 2>/dev/null)" \
    || { fallback_reason="devin's export could not be read, so the model it ran is unknown"; return 1; }
  [ -n "$d_names" ] \
    || { fallback_reason="devin's export has no agent step, so it does not show the requested model $model ran"; return 1; }
  [ "$d_names" = "$(printf '%s' "$model" | tr 'A-Z' 'a-z')" ] \
    || { fallback_reason="devin's agent steps ran $(printf '%s' "$d_names" | vetdd_printable), not only the requested model $model"; return 1; }
  vetdd_last_json_object "$work/devin.out" > "$work/reply.json" \
    || { fallback_reason="no JSON object in devin's output (it is in $log)"; return 1; }
  return 0
}
