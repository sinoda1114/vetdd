# The Devin CLI judge for judge.sh (sourced; it reads judge.sh's globals: model, jdir, work, log, out,
# devin_timeout, keep_names, and the functions clear_caller_env, env_left, render_block, die). Added
# 2026-12-07, when the default judge moved from gpt-6.2-sol on codex to Cognition's SWE-2.1
# (swe-2-1-high) on Devin CLI; judge.sh's header says why and how the fallback to codex works.
#
# No local variables in the functions that reach clear_caller_env (judge.sh explains why): their names
# start with d_ instead.

# vetdd_is_devin_model <name>: a model whose name starts with swe- (any case) runs on Devin; models.sh
# tells the engines apart with the same rule (judge-devin.bats checks the two agree).
vetdd_is_devin_model() {
  case "$(printf '%s' "$1" | tr 'A-Z' 'a-z')" in swe-*) return 0 ;; *) return 1 ;; esac
}

# vetdd_git_isolated <git args>...: git with none of the caller's git settings: no global or system
# config (so no filter, hook path, or fsmonitor of theirs), no GIT_* of the environment, and hooks and
# fsmonitor off. For the checks on the directories the judges run in; never inside devin's copy itself.
vetdd_git_isolated() {
  env -i PATH="$PATH" HOME=/nonexistent GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    git -c core.hooksPath=/dev/null -c core.fsmonitor=false "$@"
}

# vetdd_abs_exe <name or path>: the absolute path of the executable file a command name or a path
# resolves to from here, or nothing (return 1). Resolved once, before devin starts in another
# directory, so a relative path or a relative PATH entry cannot pick another file there.
vetdd_abs_exe() {
  local p
  p="$(command -v "$1" 2>/dev/null)" || return 1
  case "$p" in /*) ;; */*) p="$PWD/$p" ;; *) return 1 ;; esac  # a builtin, function, or alias: no file
  [ -f "$p" ] && [ -x "$p" ] || return 1
  printf '%s\n' "$p"
}

# vetdd_abs_dir <path>: <path> made absolute from here (mktemp under a relative TMPDIR returns one).
vetdd_abs_dir() {
  case "$1" in /*) printf '%s\n' "$1" ;; *) printf '%s/%s\n' "$PWD" "$1" ;; esac
}

# vetdd_devin_org_id <user config>: devin.org_id of the user's config, which may be JSONC (// and /* */
# comments, trailing commas; text inside strings is kept), or nothing.
vetdd_devin_org_id() {
  [ -f "$1" ] || return 0
  perl -0777 -ne 's{("(?:\\.|[^"\\])*")|//[^\n]*|/\*.*?\*/}{defined $1 ? $1 : ""}gse;
    s/,(\s*[}\]])/$1/g; print' "$1" 2>/dev/null \
    | jq -r '.devin.org_id // empty | strings' 2>/dev/null || true
}

# vetdd_devin_config <org id> <model>: the judge's devin/config.json on stdout. Only the org id comes
# from the user's config; nothing else of theirs (permission mode, MCP servers, rules sources) reaches
# the judge. Every source of other tools' instructions is off (read_config_from), Devin Cloud's
# settings too (cloud: plugins, always-on rules, hooks of the account); only the read-only tools are
# allowed; the shell (exec), edits, writes, the web, MCP, and Fetch are denied (measured 2026-12-07:
# with exec denied, swe-2-1-high still lists and reads files with its read and find tools, and a shell
# write it tries fails); subagents are off (one could run on a model the organization picks, which the
# export check does not see) with their model pinned to the judge's anyway; and the shell sandbox's
# network allows only a domain that does not exist and denies every other. No Read(...) deny is listed:
# Devin's file-read tools do not honor them (only its shell sandbox does). Under --permission-mode
# autonomous a tool on neither list is approved, so the deny list is what holds; a tool added in a
# later Devin version is not denied, and the manifest check below still catches a changed copy.
vetdd_devin_config() {
  jq -n --arg org "$1" --arg model "$2" '{version: 1}
    + (if $org == "" then {} else {devin: {org_id: $org}} end)
    + {shell: {setup_complete: true},
       subagents_enabled: false,
       agent: {subagent_model: $model},
       read_config_from: {agents_standard: false, cursor: false, windsurf: false, claude: false,
                          copilot: false, codex: false, kiro: false, opencode: false, zed: false,
                          cloud: false},
       permissions: {
         allow: ["read", "grep", "glob"],
         deny: ["exec", "edit", "write", "notebook_edit", "web_search", "webfetch", "mcp__*",
                "mcp_list_servers", "mcp_list_tools", "mcp_call_tool", "mcp_read_resource",
                "browser_preview", "read_page_content",
                "Fetch(https://*)", "Fetch(http://*)", "Fetch(domain:*)"]},
       sandbox: {allowed_domains: ["no-network.invalid"], denied_domains: ["*"], network_mode: "limited"}}'
}

# Run only in a subshell (as clear_codex_env): the caller's environment goes, then the private HOME,
# config, data (only a link to the login), and TMPDIR.
clear_devin_env() {
  clear_caller_env
  export HOME="$d_root/home" XDG_CONFIG_HOME="$d_root/cfg" XDG_DATA_HOME="$d_root/data" \
    TMPDIR="$d_root/tmp" TERM=dumb
}

# vetdd_devin_manifest <dir>: one line per entry under <dir>, sorted: kind, hash or link target, path.
# Walked with lstat (File::Find never follows a link); a regular file is hashed, a link records its
# target, and anything else (a FIFO, a socket, a device) is "other" and never opened, since reading a
# FIFO would hang. Never git: git would read settings, hooks, and filters from the copy.
vetdd_devin_manifest() {
  perl -MFile::Find -MDigest::SHA -e '
    my $root = shift; my @out;
    find({ no_chdir => 1, wanted => sub {
      my $p = $File::Find::name;
      my $rel = substr($p, length $root); $rel = "." if $rel eq "";
      if (!lstat($p)) { push @out, "other\t-\t$rel"; return }
      if (-l _) { push @out, "link\t" . readlink($p) . "\t$rel" }
      elsif (-d _) { push @out, "dir\t-\t$rel" }
      elsif (-f _) {
        my $fh; if (!open($fh, "<:raw", $p)) { push @out, "other\t-\t$rel"; return }
        my $d = Digest::SHA->new(256); $d->addfile($fh); close $fh;
        push @out, "file\t" . $d->hexdigest . "\t$rel" }
      else { push @out, "other\t-\t$rel" }
    } }, $root);
    print "$_\n" for sort @out;' "$1"
}

# d_compare_manifests <before> <after>: match, changed, or cannot-check (an entry of kind other on
# either side, or a manifest that could not be written).
d_compare_manifests() {
  { [ -f "$1" ] && [ -f "$2" ]; } || { echo cannot-check; return; }
  if grep -q '^other	' "$1" "$2"; then echo cannot-check
  elif cmp -s "$1" "$2"; then echo match
  else echo changed
  fi
}

# vetdd_devin_stop: stop devin's process group (anything it started too), then its watchdog. Called
# after every devin run and by judge.sh's cleanup before the private directories go, on any exit.
vetdd_devin_stop() {
  local i=0
  if [ -n "${d_pid:-}" ]; then
    kill -TERM -- "-$d_pid" 2>/dev/null; kill -TERM "$d_pid" 2>/dev/null
    while kill -0 "$d_pid" 2>/dev/null && [ "$i" -lt 20 ]; do sleep 0.1; i=$((i + 1)); done
    d_pid=""
  fi
  # The group outlives its leader while a member (a child that ignored TERM) is alive.
  [ -z "${d_pgid:-}" ] || kill -KILL -- "-$d_pgid" 2>/dev/null
  [ -z "${d_wpid:-}" ] || { kill "$d_wpid" 2>/dev/null; d_wpid=""; }
}

# vetdd_devin_keep_login: a token devin refreshed comes back as a file in place of the link (written
# aside, then renamed): write it back to the user's credentials, or they keep the spent token. Only
# when the user's file is as it was at the start, and atomically (a private file beside the link's
# target, renamed over it), as judge.sh's keep_login does for codex.
vetdd_devin_keep_login() {
  local l="${d_root:-}/data/devin/credentials.toml" t="${d_cred:-}" n=0 x tmpd=""
  [ -n "${d_root:-}" ] && [ -f "$l" ] && [ ! -L "$l" ] && [ -s "$l" ] || return 0
  [ "$(vetdd_sha256 "$t" 2>/dev/null)" = "${d_cred_sum:-}" ] \
    || { printf 'judge.sh: devin refreshed its login during the judge run, but your credentials changed meanwhile, so yours were kept\n' >&2; return 0; }
  while [ -L "$t" ] && [ "$n" -lt 20 ]; do
    x="$(readlink "$t")"; case "$x" in /*) t="$x" ;; *) t="${t%/*}/$x" ;; esac; n=$((n + 1))
  done
  { tmpd="$(mktemp -d "$t.XXXXXX")" && (umask 077 && cp "$l" "$tmpd/c") && mv -f "$tmpd/c" "$t"; } \
    || printf 'judge.sh: devin refreshed its login during the judge run; it could not be written back to %s. If devin then says you are logged out, run `devin auth login`\n' "$t" >&2
  [ -z "$tmpd" ] || rm -rf "$tmpd"
}

# vetdd_devin_remove: stop devin, write a refreshed login back, and remove devin's private trees (its
# copy is read-only: write back first).
vetdd_devin_remove() {
  vetdd_devin_stop
  vetdd_devin_keep_login
  if [ -n "${dws:-}" ]; then chmod -R u+w "$dws" 2>/dev/null; rm -rf "$dws"; dws=""; fi
  if [ -n "${dpriv:-}" ]; then chmod -R u+w "$dpriv" 2>/dev/null; rm -rf "$dpriv"; dpriv=""; fi
}

# d_run_limited <seconds> <stdout file> <stderr file> <devin args>...: devin in its copy with the
# private environment, in a process group of its own, killed after <seconds> (macOS has no
# timeout(1)); a kill leaves $d_root/timed-out. Whatever is left of the group is killed when devin
# returns. Returns devin's exit code. Both background jobs close fd 3, which bats watches. Errors are
# appended to <stderr file>.
d_run_limited() {
  d_limit="$1"; d_o="$2"; d_e="$3"; shift 3
  rm -f "$d_root/timed-out"
  ( cd "$d_ws" && clear_devin_env && exec "$d_perl" -e 'setpgrp(0, 0); exec @ARGV or exit 127' "$d_path" "$@" ) \
    < /dev/null > "$d_o" 2>> "$d_e" 3>&- &
  d_pid=$!; d_pgid=$d_pid
  ( trap 'kill "$d_s" 2>/dev/null; exit 0' TERM
    sleep "$d_limit" & d_s=$!; wait "$d_s"
    kill -0 "$d_pid" 2>/dev/null || exit 0
    : > "$d_root/timed-out"; kill -TERM -- "-$d_pgid" 2>/dev/null; kill -TERM "$d_pid" 2>/dev/null ) \
    > /dev/null 2>&1 3>&- &
  d_wpid=$!
  wait "$d_pid"; d_rc=$?
  d_pid=""
  vetdd_devin_stop
  d_pgid=""
  wait "$d_wpid" 2>/dev/null
  return "$d_rc"
}

# d_has_cred <file>: whether <file> holds one of the values of devin's credentials file (16 bytes or
# more, as written there): the secret check matches shapes, and this token's shape is not known.
d_has_cred() {
  [ -s "$d_root/cred-values" ] && grep -qF -f "$d_root/cred-values" "$1" 2>/dev/null
}

# d_log_checked <title> <file>: append <file> to the judge log only when it holds nothing shaped like a
# secret and none of devin's credential values (the judge may have read outside its copy); otherwise a
# note that it was held back.
d_log_checked() {
  [ -s "$2" ] || return 0
  d_hits="$(vetdd_find_secrets judge-reply < "$2" 2>/dev/null)" || d_hits="the secret check could not run"
  if [ -z "$d_hits" ] && ! d_has_cred "$2"; then
    { printf '=== %s ===\n' "$1"; cat "$2"; } >> "$log"
  else
    printf '=== %s: held back (it holds text shaped like a secret, or the check could not run) ===\n' "$1" >> "$log"
  fi
}

# d_refuse_workspace: why devin must not start in $d_ws, or nothing. Devin reads project settings and
# hooks (.devin, .cognition, .windsurf, .agents; a dangling link counts) from its workspace, every
# directory above it, and possibly the directories below it (a candidate's own .devin), and a
# workspace inside a git work tree widens to that tree.
d_refuse_workspace() {
  local top dir n hit
  if top="$(vetdd_git_isolated -C "$d_ws" rev-parse --show-toplevel 2>/dev/null)" && [ -n "$top" ]; then
    printf "devin's workspace is inside a git work tree (%s)" "$top"; return 0
  fi
  hit="$(find "$d_ws" \( -name .devin -o -name .cognition -o -name .windsurf -o -name .agents \) -print 2>/dev/null | head -n 1)"
  if [ -n "$hit" ]; then
    printf "devin's copy holds %s, a project setting devin could read (hooks could run), so devin does not start" \
      "$(printf '%s' "${hit#"$d_ws"/}" | vetdd_printable)"
    return 0
  fi
  dir="$(dirname "$d_ws")"
  while :; do
    for n in .devin .cognition .windsurf .agents; do
      if [ -e "$dir/$n" ] || [ -L "$dir/$n" ]; then
        printf "%s holds %s, a project setting devin would read (hooks could run), so devin does not start there" "$dir" "$n"
        return 0
      fi
    done
    [ "$dir" != / ] || break
    dir="$(dirname "$dir")"
  done
}

# vetdd_devin_judge: run the Devin judge and leave the JSON object of its reply in $work/reply.json
# (return 0), or set fallback_reason and return 1 when Devin cannot deliver: devin missing, not logged
# in, a workspace it must not start in, a nonzero exit, past $devin_timeout seconds, a copy that
# changed (or holds what the manifest cannot check), no output, an agent step of its export on a model
# other than $model (or none), or no JSON object in its output. A reply that quotes devin's own
# credentials stops judge.sh with exit 8; a local step that fails stops it with exit 1, as for codex.
# Devin's copy (of the blind-checked copy) is read-only in a tree of its own; its root (home, config,
# login link, prompt, output, export) is another private tree. Both are removed before codex runs.
vetdd_devin_judge() {
  d_bin="${VETDD_DEVIN_BIN:-devin}"
  d_path="$(vetdd_abs_exe "$d_bin")" \
    || { fallback_reason="devin CLI not found as an executable file ($(printf '%s' "$d_bin" | vetdd_printable)); install it and run \`devin auth login\`, or set VETDD_DEVIN_BIN"; return 1; }
  d_perl="$(vetdd_abs_exe perl)" || { fallback_reason="perl not found (judge.sh starts devin in a process group of its own with it)"; return 1; }
  [ -n "${HOME:-}" ] || { fallback_reason="HOME is not set, so devin's config and login cannot be found"; return 1; }
  d_cred="$(vetdd_abs_dir "${XDG_DATA_HOME:-$HOME/.local/share}/devin/credentials.toml")"
  [ -f "$d_cred" ] \
    || { fallback_reason="devin is not logged in (no devin/credentials.toml in its data directory); run \`devin auth login\`"; return 1; }
  d_cred_sum="$(vetdd_sha256 "$d_cred")" || die "cannot read devin's credentials file" 1
  # Fresh roots inside fresh private directories: nothing in them was there before this run.
  dpriv="$(mktemp -d "${TMPDIR:-/tmp}/vetdd-devin.XXXXXX")" || die "cannot create a temporary directory" 1
  dpriv="$(vetdd_abs_dir "$dpriv")"
  dws="$(mktemp -d "${TMPDIR:-/tmp}/vetdd-devin-ws.XXXXXX")" || die "cannot create a temporary directory" 1
  dws="$(vetdd_abs_dir "$dws")"
  d_root="$dpriv/root"
  { [ ! -e "$d_root" ] && [ ! -L "$d_root" ] && [ ! -e "$dws/judge" ]; } || die "$d_root already exists" 1
  mkdir -m 700 "$d_root" && mkdir "$d_root/home" "$d_root/cfg" "$d_root/cfg/devin" "$d_root/data" \
    "$d_root/data/devin" "$d_root/tmp" \
    && ln -s "$d_cred" "$d_root/data/devin/credentials.toml" \
    || die "cannot create the directories of $d_root" 1
  # The credential values, for an exact match against what devin prints (kept in the private root).
  perl -ne 'while (/"([^"\\\n]{16,})"/g) { print "$1\n" }' "$d_cred" > "$d_root/cred-values" 2>/dev/null \
    || die "cannot read devin's credentials file" 1
  d_org="$(vetdd_devin_org_id "${XDG_CONFIG_HOME:-$HOME/.config}/devin/config.json")"
  ( set -C; vetdd_devin_config "$d_org" "$model" > "$d_root/cfg/devin/config.json" ) \
    || die "cannot write devin's config in $d_root/cfg" 1
  cp -R "$jdir" "$dws/judge" || die "cannot copy the judge's input for devin" 1
  d_ws="$(cd "$dws/judge" && pwd -P)" || die "cannot enter $dws/judge" 1
  d_why="$(d_refuse_workspace)"
  [ -z "$d_why" ] || { fallback_reason="$d_why"; return 1; }
  { cat "$work/prompt.txt" && printf '\n' && render_block 2; } > "$d_root/prompt.txt" \
    || die "cannot render the output contract of references/judge-prompt.md" 1
  left="$(env_left clear_devin_env "HOME XDG_CONFIG_HOME XDG_DATA_HOME TMPDIR TERM")" \
    || die "cannot read what devin's environment would hold: env -0 listed no HOME (an env without -0?)" 1
  [ -z "$left" ] || { fallback_reason="judge.sh cannot take these out of devin's environment:$(printf '%s' "$left" | vetdd_printable)"; return 1; }
  # The login is checked in the same private environment the judge runs in. Its output stays out of
  # the reason (which reaches <out>.meta.json): it goes to the log only when it holds nothing secret.
  d_rc=0
  d_run_limited 60 "$d_root/auth.out" "$d_root/auth.err" auth status || d_rc=$?
  if [ -e "$d_root/timed-out" ]; then
    fallback_reason="\`devin auth status\` did not answer within 60s"; return 1
  fi
  if ! grep -q '^Logged in' "$d_root/auth.out" 2>/dev/null; then
    d_log_checked "devin auth status" "$d_root/auth.out"
    d_log_checked "devin auth status (stderr)" "$d_root/auth.err"
    fallback_reason="devin is not logged in (\`devin auth status\` exited $d_rc; its output is in the judge log when it holds nothing secret); run \`devin auth login\`"
    return 1
  fi
  # Read-only from here, and a manifest of the copy as devin gets it: the mode bits only slow a judge
  # down (the owner can undo them), so the manifest after the run is what decides.
  chmod -R a-w "$d_ws" || die "cannot make devin's workspace read-only" 1
  vetdd_devin_manifest "$d_ws" > "$d_root/manifest.before" 2>/dev/null || rm -f "$d_root/manifest.before"
  printf '=== devin judge (%s) ===\n' "$model" >> "$log"
  d_rc=0
  d_run_limited "$devin_timeout" "$d_root/out.txt" "$d_root/err.txt" --model "$model" --sandbox \
    --permission-mode autonomous --respect-workspace-trust false --process-model in-process \
    --export "$d_root/export.json" --prompt-file "$d_root/prompt.txt" -p || d_rc=$?
  printf 'devin exit: %s\n' "$d_rc" >> "$log"
  vetdd_devin_manifest "$d_ws" > "$d_root/manifest.after" 2>/dev/null || rm -f "$d_root/manifest.after"
  # devin's own output goes to the log only when it holds nothing secret-shaped; its export (the files
  # it read, as tool output) stays in the private root and goes with it.
  d_log_checked "devin stderr" "$d_root/err.txt"
  d_log_checked "devin stdout" "$d_root/out.txt"
  if [ -e "$d_root/timed-out" ]; then
    fallback_reason="devin timed out after ${devin_timeout}s (VETDD_DEVIN_TIMEOUT)"; return 1
  fi
  [ "$d_rc" -eq 0 ] || { fallback_reason="devin exited $d_rc"; return 1; }
  case "$(d_compare_manifests "$d_root/manifest.before" "$d_root/manifest.after")" in
    match) ;;
    changed) fallback_reason="devin's copy changed while it ran (the judge wrote to what it grades), so its verdict is not kept"; return 1 ;;
    *) fallback_reason="devin's copy holds an entry the manifest cannot check (not a regular file, a directory, or a link), so its verdict is not kept"; return 1 ;;
  esac
  grep -q '[^[:space:]]' "$d_root/out.txt" 2>/dev/null || { fallback_reason="devin returned no output"; return 1; }
  d_names="$(jq -r '[.steps[]? | select(.source == "agent") | .model_name | tostring | ascii_downcase] | unique | join(",")' \
    "$d_root/export.json" 2>/dev/null)" \
    || { fallback_reason="devin's export could not be read, so the model it ran is unknown"; return 1; }
  [ -n "$d_names" ] \
    || { fallback_reason="devin's export has no agent step, so it does not show the requested model $model ran"; return 1; }
  [ "$d_names" = "$(printf '%s' "$model" | tr 'A-Z' 'a-z')" ] \
    || { fallback_reason="devin's agent steps ran $(printf '%s' "$d_names" | vetdd_printable), not only the requested model $model"; return 1; }
  vetdd_last_json_object "$d_root/out.txt" > "$work/reply.json" \
    || { rm -f "$work/reply.json"; fallback_reason="no JSON object in devin's output"; return 1; }
  if d_has_cred "$work/reply.json"; then
    rm -f "$work/reply.json"
    die "the judge's reply quotes devin's own credentials; it was not written to $out, and nothing of it was kept" 8
  fi
  return 0
}
