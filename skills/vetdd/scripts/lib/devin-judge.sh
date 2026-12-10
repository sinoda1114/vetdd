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
# fsmonitor off. For the checks on the directories the judges run in, run on their parents (which hold
# nothing but the copy), never inside a copy itself.
vetdd_git_isolated() {
  env -i PATH="$PATH" HOME=/nonexistent GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    GIT_DISCOVERY_ACROSS_FILESYSTEM=1 git -c core.hooksPath=/dev/null -c core.fsmonitor=false "$@"
}

# vetdd_outside_git_worktree <dir>: 0 only when git says <dir> is in no repository at all ("not a git
# repository (or any of the parent directories)"), having looked up to the root across file systems
# (macOS's /private/var is another volume than /). Inside a work tree or a git directory, a search
# that stopped at a file system boundary or mount point, a .git it found but cannot read (a worktree's
# .git file whose target is gone: "not a git repository: <path>", measured on git 2.54), and any
# other failure (dubious ownership, git missing), is 1: a check that cannot tell refuses.
vetdd_outside_git_worktree() {
  local err
  if err="$(vetdd_git_isolated -C "$1" rev-parse --is-inside-work-tree 2>&1 >/dev/null)"; then
    return 1
  fi
  case "$err" in *"mount point"*|*"filesystem boundary"*) return 1 ;; esac
  case "$err" in *"not a git repository (or any of the parent directories)"*) return 0 ;; *) return 1 ;; esac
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

# vetdd_devin_sandbox_profile <devin> <file> <root> <copy> <prompt> <home> <user temp dir> [<tmpdir> [<more>...]]:
# write a sandbox-exec profile to <file> (a new file). Starting a program is denied except <devin> itself and
# its real path (devin 3000.16.16 under it starts no MCP server and no bash, and answers with its read
# tools as usual; measured). Writing is denied except in <root> (devin's home, config, data, tmp,
# prompt, and export) and a few devices. Reading is denied under <home>, the password database's home,
# /Users, /Volumes, /private/tmp, /private/var/tmp, <user temp dir> and the per-user folder above it (its
# C and 0 beside it), <tmpdir> (the TMPDIR this run made its trees in:
# other runs, worktrees, and the codex fallback's input live there), and each <more>, then allowed back for <root>, <copy>, <devin>'s own file (as given and real: a single-file devin under a denied temporary folder still starts), and <prompt>; the last matching rule wins.
# Each path is named as given and as its real path, and under /System/Volumes/Data (with /.vol)
# where those exist. What stays readable is the system's folders and
# anything outside those (a repository outside HOME that this run does not use, for one).
# Returns 2, writing nothing, when a path holds a character outside printable ASCII, a quote, or a
# backslash (the profile's string syntax is not JSON; such a path could name another one; a <more>
# under another denied folder is left out first, as that rule denies it already), or when
# <root> holds <copy> (devin could write the copy); 3 when devin (or its real path) is under HOME,
# /Users, or /Volumes, where it could not read itself; 1 when the file cannot be written.
vetdd_devin_sandbox_profile() {
  perl -MCwd=realpath -MFile::Spec -MFcntl=O_WRONLY,O_CREAT,O_EXCL -e '
    my ($bin, $out, $root, $ws, $pf, $home, $utmp, $tmp, @more) = @ARGV;
    sub canon { my $p = File::Spec->canonpath(File::Spec->rel2abs($_[0])); $p }
    sub both { my %s; grep { $_ ne "" && $_ ne "/" && !$s{$_}++ }
      map { my $a = canon($_); my $r = realpath($a); ($a, defined $r ? canon($r) : ()) } grep { defined && $_ ne "" } @_ }
    my $pw = (getpwuid($<))[7];
    my @names = do { my %s; grep { !$s{$_}++ } ($bin, grep { defined } realpath($bin)) };
    my @w = both($root); my @c = both($ws); my @l = both($pf);
    # @more (one argument each, so a newline in a name stays in it and is refused below): more folders
    # to deny, the candidates, their run directory, its git root, and the output directory and its git
    # root (variants.json and the judge logs live there), and the logins and settings the caller may
    # keep outside HOME (CODEX_HOME, XDG_CONFIG_HOME, XDG_DATA_HOME, the folder of the devin login).
    # The user temp dir is the T folder of a per-user root that also holds C (caches) and 0: the
    # whole root is denied, and the shared /private/var/tmp too.
    my $uroot = (defined $utmp && canon($utmp) =~ m{^(/.+)/T$}) ? $1 : "";
    my $bad = sub { $_[0] =~ /[^\x20-\x7e]|["\\]/ };
    my @base = both($home, $pw, "/Users", "/Volumes", "/private/tmp", "/private/var/tmp", $utmp, $uroot, $tmp);
    # A <more> folder whose only unwritable characters are bytes past ASCII (a project folder with
    # Japanese in its name) is left out when it is under one of those, which denies it already (the
    # allow rules after them win either way), so it does not refuse the whole profile. Every other
    # <more> keeps its rule: one no other rule covers, or one with a control character, a quote, or a
    # backslash, still refuses the profile below.
    my @cover = grep { !$bad->($_) } @base;
    my $covered = sub { my $x = "$_[0]/"; scalar grep { index($x, "$_/") == 0 } @cover };
    my $skip = sub { $bad->($_[0]) && $_[0] !~ /[\x00-\x1f\x7f"\\]/ && $covered->($_[0]) };
    my @deny = do { my %s; grep { !$s{$_}++ } @base, grep { !$skip->($_) } both(@more) };
    # The same folders by their other names: through the data volume firmlink and by inode under
    # /.vol. The sandbox refuses those already (it checks the file, not the name); listing them
    # keeps that true should it ever go by the name.
    my $data = "/System/Volumes/Data";
    if (-d $data) { push @deny, map { "$data$_" } grep { index("$_/", "$data/") != 0 } @deny }
    push @deny, "/.vol" if -d "/.vol";
    for my $x (@names, @w, @c, @l, @deny) { exit 2 if $bad->($x) }
    # devin under a folder no read is allowed back in (HOME, /Users, /Volumes) cannot read itself.
    for my $r (both($home, $pw, "/Users", "/Volumes")) {
      for my $x (@names) { exit 3 if index(canon($x) . "/", "$r/") == 0 } }
    for my $r (@w) { for my $x (@c) { exit 2 if "$x/" eq "$r/" || index("$x/", "$r/") == 0 } }
    my $sub = sub { join " ", map { "(subpath \"$_\")" } @_ };
    my $text = "(version 1)\n(allow default)\n(deny process-exec)\n"
      . "(allow process-exec " . join(" ", map { "(literal \"$_\")" } @names) . ")\n"
      . "(deny file-write*)\n"
      . "(allow file-write* " . $sub->(@w) . " (literal \"/dev/null\") (literal \"/dev/tty\") (subpath \"/dev/fd\") (literal \"/dev/dtracehelper\"))\n"
      . join("", map { "(deny file-read* (subpath \"$_\"))\n" } @deny)
      . "(allow file-read* " . $sub->(@w) . " " . $sub->(@c) . " " . join(" ", map { "(literal \"$_\")" } @names, @l) . ")\n";
    sysopen(my $f, $out, O_WRONLY | O_CREAT | O_EXCL, 0600) or exit 1;
    print {$f} $text or exit 1;
    close $f or exit 1;' "$@"
}

# vetdd_abs_dir <path>: <path> made absolute from here (mktemp under a relative TMPDIR returns one).
vetdd_abs_dir() {
  case "$1" in /*) printf '%s\n' "$1" ;; *) printf '%s/%s\n' "$PWD" "$1" ;; esac
}

# vetdd_devin_personal_account <auth status output>: 0 only when the account block devin 3000.16.16
# prints says a personal account: an "Enterprise: no" line, no "Enterprise: yes" line, and a Tier of
# Devin Free, Devin Trial, or Devin Pro. Devin Teams, Devin Enterprise, or fields it cannot read are
# not (1). The Team ID line is printed for personal accounts too, so it decides nothing.
vetdd_devin_personal_account() {
  grep -qE '^[[:space:]]*Enterprise:[[:space:]]*no[[:space:]]*$' "$1" 2>/dev/null || return 1
  ! grep -qiE '^[[:space:]]*Enterprise:[[:space:]]*yes' "$1" 2>/dev/null || return 1
  grep -qE '^[[:space:]]*Tier:[[:space:]]*Devin (Free|Trial|Pro)[[:space:]]*$' "$1" 2>/dev/null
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
# Devin's file-read tools do not honor them (only its shell sandbox does). devin runs with
# --permission-mode normal: a tool on neither list needs an approval, which a non-interactive run
# cannot give, so the allow list is what holds and a tool added in a later Devin version is not
# approved (autonomous would approve it). Measured on devin 3000.16.16 (2026-12-07): with this config,
# --sandbox, and normal mode, reads work, writes inside and outside the copy are refused by a deny
# rule, and devin exits 0. The manifest check below still catches a changed copy.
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
# config, data (only a 0600 copy of the login), and TMPDIR.
clear_devin_env() {
  clear_caller_env
  # Absolute entries only: a relative or empty one would find a tool devin starts (rg, git) in the
  # copy it runs in. No local here (the file's rule): a local would hide a caller's exported e or p
  # from clear_caller_env, which runs first anyway; the names start with d_.
  IFS=: read -r -a d_parts <<< "$PATH"
  d_pp=""
  for d_pe in ${d_parts[@]+"${d_parts[@]}"}; do case "$d_pe" in /*) d_pp="$d_pp${d_pp:+:}$d_pe" ;; esac; done
  export PATH="$d_pp"
  export HOME="$d_root/home" XDG_CONFIG_HOME="$d_root/cfg" XDG_DATA_HOME="$d_root/data" \
    TMPDIR="$d_root/tmp" TERM=dumb
}

# vetdd_devin_manifest <dir>: one line per entry under <dir>, sorted: kind, hash or link target, path.
# Walked with lstat (File::Find never follows a link); a regular file is hashed, a link records its
# target, and anything else (a FIFO, a socket, a device, a path or link target with a control
# character) is "other" and never opened, since reading a FIFO would hang. Never git: git would read settings, hooks, and filters from the copy.
vetdd_devin_manifest() {
  perl -MFile::Find -MDigest::SHA -e '
    my $root = shift; my @out;
    find({ no_chdir => 1, wanted => sub {
      my $p = $File::Find::name;
      my $rel = substr($p, length $root); $rel = "." if $rel eq "";
      # A control character (a newline, a tab) in a path or a link target could forge a line.
      if ($rel =~ /[\x00-\x1f\x7f]/) { push @out, "other\t-\t(a path with a control character)"; return }
      if (!lstat($p)) { push @out, "other\t-\t$rel"; return }
      if (-l _) { my $t = readlink($p); $t = "" unless defined $t;
        if ($t =~ /[\x00-\x1f\x7f]/) { push @out, "other\t-\t$rel"; return }
        push @out, "link\t$t\t$rel" }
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
  # Only while a member is left: an empty group's number may be reused by another process group.
  [ -z "${d_pgid:-}" ] || ! kill -0 -- "-$d_pgid" 2>/dev/null || kill -KILL -- "-$d_pgid" 2>/dev/null
  [ -z "${d_wpid:-}" ] || { kill "$d_wpid" 2>/dev/null; wait "$d_wpid" 2>/dev/null; d_wpid=""; }
}

# d_cred_values <credentials file>...: the values of devin's credentials files, one per line, of 12
# bytes or more, but not a URL or a server address in Cognition's domains without a scheme (a server
# address is not a secret). Every TOML string anywhere in the
# file is taken (multi-line, basic "...", and literal '...', so a value in an inline table or an
# array too) but a quoted key and a comment, and every bare value after an "=" up to a space, comma,
# or bracket. Taking too
# much only adds values to match. Nothing when none can be read. With --urls first, the URL values
# instead (the server a login is for), sorted.
d_cred_values() {
  local urls=0
  [ "${1:-}" != --urls ] || { urls=1; shift; }
  D_URLS=$urls perl -e '
    sub dec { my $x = shift; my %m = (b => "\b", t => "\t", n => "\n", f => "\f", r => "\r", "\"" => "\"", "\\" => "\\");
      $x =~ s/\\(?:u([0-9a-fA-F]{4})|U([0-9a-fA-F]{8})|([btnfr"\\])|[ \t]*\r?\n\s*)/defined $1 ? chr(hex $1) : defined $2 ? chr(hex $2) : defined $3 ? $m{$3} : ""/ge; utf8::encode($x); $x }
    for my $f (@ARGV) {
      # Only a regular file is opened: a named pipe with no writer would hold the run here.
      next unless -f $f; open(my $h, "<", $f) or next; local $/; my $s = <$h>; next unless defined $s; my @v; our @u;
      # A comment (a # outside any string, to the end of its line) holds no value devin reads. A
      # quoted key (a one-line string followed by "=" or by "." of a dotted key) is a name, not a value.
      $s =~ s{("""(?:\\.|[^\\])*?"""|\x27\x27\x27.*?\x27\x27\x27|"(?:\\.|[^"\\\n])*"|\x27[^\x27\n]*\x27)|#[^\n]*}{defined $1 ? $1 : ""}gse;
      # A basic string ("..." and """...""") is taken as written and with its TOML escapes decoded
      # (\u002d is "-"; a line-ending backslash in """...""" joins the lines), as devin reads the value.
      $s =~ s{"""\n?(.*?)"""}{push @v, $1, dec($1); " "}gse;
      $s =~ s{\x27\x27\x27\n?(.*?)\x27\x27\x27}{push @v, $1; " "}gse;
      $s =~ s{"((?:\\.|[^"\\\n])*)"(?=([ \t]*[=.])?)}{push @v, $1, dec($1) unless defined $2; " "}ge;
      $s =~ s{\x27([^\x27\n]*)\x27(?=([ \t]*[=.])?)}{push @v, $1 unless defined $2; " "}ge;
      push @v, $1 while $s =~ /=[ \t]*([^\s,\[\]{}#"\x27]+)/g;
      for (@v) { s/^\s+|\s+$//g; next if /\n/;
        # A server address without a scheme in the domains of Cognition (host, port, path) is no secret:
        # d_cred_servers allows only those, so the login names its server so when devin is used.
        next if !$ENV{D_URLS} && m{^(?:[a-z0-9-]+\.)*(?:codeium\.com|devin\.ai|windsurf\.com|cognition\.ai)\.?(?::[0-9]+)?(?:/\S*)?$}i;
        if ($ENV{D_URLS}) { push @u, $_ if m{^https?://}i } elsif (length($_) >= 12 && !m{^https?://}i) { print "$_\n" } }
    }
    print "$_\n" for sort @u;' "$@" 2>/dev/null
}

# vetdd_devin_login_note: devin's login is a long-lived API key, never written back. When devin's copy
# of it differs from what it was given at the start, say so (no value): the user checks
# `devin auth status`. Only while this run's private tree is there ($dpriv set).
vetdd_devin_login_note() {
  local l="${d_root:-}/data/devin/credentials.toml"
  [ -n "${dpriv:-}" ] && [ -n "${d_root:-}" ] && [ -f "$l" ] && [ ! -L "$l" ] || return 0
  [ "$(vetdd_sha256 "$l" 2>/dev/null)" != "${d_cred_sum:-}" ] || return 0
  printf 'judge.sh: WARN: devin replaced its login file during the judge run; it was not written back to yours. Check `devin auth status`, and run `devin auth login` if it says you are logged out\n' >&2
}

# vetdd_devin_remove: stop devin, write a refreshed login back, and remove devin's private trees (its
# copy is read-only: write back first), and give the judge input its write bit back.
vetdd_devin_remove() {
  vetdd_devin_stop
  vetdd_devin_login_note
  if [ -n "${dws:-}" ]; then chmod -R u+w "$dws" 2>/dev/null; rm -rf "$dws"; dws=""; fi
  if [ -n "${dpriv:-}" ]; then chmod -R u+w "$dpriv" 2>/dev/null; rm -rf "$dpriv"; dpriv=""; fi
  d_root=""; d_ctl=""
  # Only the judge input this run made read-only ($d_work_ro is set while it is), never a path a
  # caller's environment named.
  if [ -n "${d_work_ro:-}" ] && [ -n "${work:-}" ]; then d_work_restore; fi
}

# d_modes_save <dir>: one line per entry below <dir> (itself too, links left out): its mode bits in
# octal and its path relative to <dir> in hex, so any file name fits on one line.
d_modes_save() {
  perl -MFile::Find -e '
    my $top = shift;
    find({ no_chdir => 1, wanted => sub {
      my @st = lstat $_ or return; return if -l _;
      (my $r = $File::Find::name) =~ s{^\Q$top\E/?}{};
      printf "%o %s\n", $st[2] & 07777, unpack("H*", $r) } }, $top);' "$1"
}

# d_work_restore: give the judge input ($work) back the modes d_modes_save took before it was made
# read-only ($d_work_modes, held in memory, which devin cannot change), deepest first; a link is left
# alone. Without them, the owner's write bit is added back.
d_work_restore() {
  if [ -n "${d_work_modes:-}" ]; then
    printf '%s\n' "$d_work_modes" | perl -e '
      my $top = shift; my @l = <STDIN>;
      for (reverse @l) { my ($m, $h) = /^([0-7]+) ([0-9a-f]*)$/ or next;
        my $p = $h eq "" ? $top : "$top/" . pack("H*", $h); next if -l $p; chmod oct($m), $p }' "$work" 2>/dev/null
  else
    chmod -R u+w "$work" 2>/dev/null
  fi
  d_work_ro=""; d_work_modes=""
}

# d_run_limited <seconds> <stdout file> <stderr file> <devin args>...: devin in its copy with the
# private environment, in a process group of its own. After <seconds> (macOS has no timeout(1)) the
# watchdog leaves $d_ctl/timed-out, sends the group TERM, and after a grace of 5 seconds KILL, so a
# devin that ignores TERM is stopped too. Whatever is left of the group is killed when devin returns.
# Returns devin's exit code. Both background jobs close fd 3, which bats watches. Errors are appended
# to <stderr file>.
# d_mono_ms: a monotonic clock in milliseconds (perl's Time::HiRes), which neither a wall clock set
# back or forward nor whole-second rounding moves; nothing when it cannot be read.
d_mono_ms() {
  "$d_perl" -MTime::HiRes=clock_gettime,CLOCK_MONOTONIC -e 'printf "%d\n", clock_gettime(CLOCK_MONOTONIC) * 1000' 2>/dev/null
}

d_run_limited() {
  d_limit="$1"; d_o="$2"; d_e="$3"; shift 3
  # The values devin's copy holds as this run starts, kept in memory: a value a run refreshed away
  # before a later one is still one the judge may have read (vetdd_login_values lists them).
  d_cred_seen="$d_cred_seen
$(d_cred_values "$d_root/data/devin/credentials.toml")"
  rm -f "$d_ctl/timed-out" "$d_ctl/too-large"
  # The deadline is on the monotonic clock (d_mono_ms), for the watchdog and the check after devin
  # returns alike. A clock that cannot be read counts as past the deadline.
  d_t0="$(d_mono_ms)"
  # Under sandbox-exec with devin's profile: devin may start no program but itself (hooks, MCP servers,
  # and plugins all run as other programs).
  ( cd "${d_cwd:-$d_ws}" && clear_devin_env && exec "$d_perl" -e 'setpgrp(0, 0); exec { $ARGV[0] } @ARGV or exit 127' \
      "$d_sbx" -f "$d_ctl/devin.sb" "$d_path" "$@" ) \
    < /dev/null > "$d_o" 2>> "$d_e" 3>&- &
  d_pid=$!; d_pgid=$d_pid
  # On TERM the watchdog stops every job of its own (its sleep, even one whose pid is not stored yet
  # when TERM arrives) before it exits, so no sleep is left behind. Every half second it also looks at
  # the size of devin's stdout, stderr, and export: past $d_run_cap bytes it leaves
  # $d_ctl/too-large and stops devin as for a timeout, so devin cannot fill the disk through them.
  ( trap 'kill $(jobs -p) 2>/dev/null; exit 0' TERM
    d_end=$((${d_t0:-0} + d_limit * 1000))
    while kill -0 "$d_pid" 2>/dev/null; do
      d_now="$(d_mono_ms)"
      [ -n "$d_t0" ] && [ -n "$d_now" ] && [ "$d_now" -lt "$d_end" ] || { : > "$d_ctl/timed-out"; break; }
      d_over_cap "$d_o" "$d_e" "$d_root/export.json" && { : > "$d_ctl/too-large"; break; }
      sleep 0.5 & d_s=$!; wait "$d_s"
    done
    kill -0 "$d_pid" 2>/dev/null || exit 0
    kill -TERM -- "-$d_pgid" 2>/dev/null; kill -TERM "$d_pid" 2>/dev/null
    sleep 5 & d_s=$!; wait "$d_s"
    kill -KILL -- "-$d_pgid" 2>/dev/null; kill -KILL "$d_pid" 2>/dev/null ) \
    > /dev/null 2>&1 3>&- &
  d_wpid=$!
  wait "$d_pid"; d_rc=$?
  # How long devin ran, taken as it returns (before the cleanup below); unknown counts as past it.
  d_now="$(d_mono_ms)"
  if [ -n "$d_t0" ] && [ -n "$d_now" ]; then d_el=$((d_now - d_t0)); else d_el=$((d_limit * 1000)); fi
  d_pid=""
  vetdd_devin_stop
  d_pgid=""
  # The watchdog may mark a timeout as devin exits (a finished but not yet reaped devin still
  # answers kill -0); it is stopped now. A devin that exited 0 before its deadline did finish in time;
  # one that returned at or after it (it got TERM and its handler exits 0, or it exited between two
  # of the watchdog's looks) did not, and is marked here whether or not the watchdog did.
  if [ "$d_el" -ge $((d_limit * 1000)) ]; then : > "$d_ctl/timed-out"
  elif [ "$d_rc" -eq 0 ]; then rm -f "$d_ctl/timed-out"; fi
  # The watchdog looks every half second: output written past the cap between its looks, by a devin
  # that then exited, is caught here.
  ! d_over_cap "$d_o" "$d_e" "$d_root/export.json" || : > "$d_ctl/too-large"
  return "$d_rc"
}

# vetdd_cred_match <file>: whether <file> holds one of the values given on stdin (one per line).
# Both sides are compared as written and with everything but letters and digits taken out and letters
# lower-cased, so a value spaced apart or split by punctuation is found too; JSON escapes in <file> are
# decoded first. A value of 12 bytes or more is also looked for reversed, in ROT13, in hex (either
# case), and in base64 (standard and URL-safe) and base32 at any byte offset (the characters that
# depend only on the value), and with up to 7 characters put between each two of its own (spread
# apart, or split into pieces across the reply's strings), in each of those forms. A value split
# into pieces is found in order however long the text between them is, when each piece sits in a
# JSON string of its own (the string values are also read joined, keys left out) or is a run of 8 or
# more of the letters, digits, and "+/=_-" an encoding uses (such runs are also read joined, shorter
# words between left out); and when each piece was encoded on its own, those runs are also read
# decoded from base64, base32, and hex, and joined. Pieces out of order, pieces under 8 characters
# with more than 7 others between, and other encodings are not found (see README). Returns
# 0 on a match, 1 on none, and 2 when the check cannot run (no value given, <file> unreadable): a
# caller treats 2 as a match, never as none. The values stay in memory, never in a file.
vetdd_cred_match() {
  perl -MMIME::Base64 -e '
    sub b32 { my $b = unpack "B*", shift; $b .= "0" x ((5 - length($b) % 5) % 5);
      join "", map { ("A" .. "Z", 2 .. 7)[oct "0b$_"] } $b =~ /(.{5})/g }
    # The characters of <enc>(k pad bytes . x) that depend on x alone: drop the head that holds pad
    # bits and a last character that would hold bits of what follows.
    sub inner { my ($enc, $bits, $k, $x) = @_; my $e = $enc->(("\0" x $k) . $x); $e =~ s/=+$//;
      my $head = int((8 * $k + $bits - 1) / $bits); my $tail = (8 * ($k + length $x)) % $bits ? 1 : 0;
      substr($e, $head, length($e) - $head - $tail) }
    # spread(text, value): the value'"'"'s characters appear in order in text with at most 7 others
    # between each two (a value with characters put between its own). Every position a prefix of the
    # value can end at is kept, one byte per position of text (\x01 reachable), so a later match of
    # a character that leads on is found where an earlier one leads nowhere; each step is a few
    # string operations over text, whatever text holds. The masks of text are kept in %$m, shared by
    # every value looked for in the same text.
    sub spread { my ($t, $x, $m) = @_; my $n = length $t;
      return 0 if $n < length $x;
      my $mask = sub { my $c = shift;
        $m->{$c} //= do { (my $y = $t) =~ s/[^\Q$c\E]/\x00/g; $y =~ tr/\x00/\x01/c; $y } };
      my $r = $mask->(substr($x, 0, 1));
      for my $k (1 .. length($x) - 1) {
        return 0 if index($r, "\x01") < 0;
        my $next = "\x00" x $n;
        for my $j (1 .. 8) { last if $j >= $n; $next |= ("\x00" x $j) . substr($r, 0, $n - $j) }
        $r = $next & $mask->(substr($x, $k, 1));
      }
      index($r, "\x01") >= 0 }
    my @vals = grep { length } map { chomp; $_ } <STDIN>;
    @vals or exit 2;
    local $/; open(my $f, "<", shift) or exit 2; my $t = <$f>; $t = "" unless defined $t;
    # The text as written and with its JSON escapes decoded (t, \/, \n ...), up to three times
    # over, so a value spelled in escapes is found as the reply would be read.
    sub unesc { my $e = shift;
      $e =~ s/\\u([0-9a-fA-F]{4})/my $c = hex $1; $c < 256 ? chr($c) : " "/ge;
      $e =~ s/\\(["\\\/])/$1/g; $e =~ s/\\[bfnrt]/ /g; $e }
    sub escapes { my @o = (shift); for (1 .. 3) { my $e = unesc($o[-1]); last if $e eq $o[-1]; push @o, $e } @o }
    sub unb64 { (my $s = shift) =~ tr{-_}{+/}; $s =~ s/=+$//;
      return undef if $s =~ m{[^A-Za-z0-9+/]} || length($s) % 4 == 1;
      decode_base64($s . "=" x ((4 - length($s) % 4) % 4)) }
    sub unb32 { (my $s = uc shift) =~ s/=+$//; return undef if $s =~ /[^A-Z2-7]/;
      my $b = join "", map { sprintf "%05b", index("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567", $_) } split //, $s;
      pack "B*", substr($b, 0, length($b) - length($b) % 8) }
    sub unhex { my $s = shift; $s =~ /^(?:[0-9a-fA-F]{2})+$/ ? pack("H*", $s) : undef }
    my @texts = escapes($t);
    # The JSON string values (a string not followed by ":"), joined with nothing between: pieces of
    # a value written into strings of their own, whatever keys and text sit between them.
    my @sv; while ($t =~ /"((?:[^"\\]|\\.)*)"(\s*:)?/gs) { push @sv, $1 unless defined $2 }
    my @more = escapes(join "", @sv);
    # Runs of 8 or more of what an encoding writes, joined with the shorter words between left out;
    # and each run decoded on its own, joined (pieces encoded one by one).
    my (@runs, @joined, %seen);
    for my $s (@texts, @more) { my @r = $s =~ m{([A-Za-z0-9+/=_-]{8,})}g; push @runs, [@r]; push @joined, join "", @r }
    push @more, @joined;
    my @dec;
    for my $un (\&unb64, \&unb32, \&unhex) {
      for my $r (@runs) { push @dec, join "", grep { defined } map { $un->($_) } @$r } }
    my @all = grep { !$seen{$_}++ } @texts, @more;
    my @plain = grep { !$seen{$_}++ } @dec;
    # The forms of each value: as written; lower-cased letters and digits only (with, at 12 bytes or
    # more, reversed, ROT13, and hex); and at 12 bytes or more, base64 and base32 at any offset.
    my @forms;
    for my $x (@vals) {
      (my $nx = lc $x) =~ s/[^a-z0-9]//g;
      my @norm = length($nx) >= 12 ? ($nx, scalar reverse($nx)) : ();
      my (@b64, @b32);
      if (length($x) >= 12) {
        (my $rot = $nx) =~ tr/a-z/n-za-m/;
        push @norm, $rot, unpack("H*", $x);
        for my $k (0 .. 2) {
          my $e = inner(sub { encode_base64($_[0], "") }, 6, $k, $x);
          (my $u = $e) =~ tr{+/}{-_};
          push @b64, $e, $u;
        }
        push @b32, inner(\&b32, 5, $_, $x) for 0 .. 4;
      }
      push @forms, { x => $x, nx => $nx, norm => [grep { length >= 12 } @norm],
        b64 => [grep { length >= 12 } @b64], b32 => [grep { length >= 12 } @b32] };
    }
    # Each text is read once for every value (its masks shared by them all).
    my $i = 0;
    for my $s (@all) {
      my $own = $i++ < @texts;
      (my $ns = lc $s) =~ s/[^a-z0-9]//g;
      (my $ws = $s) =~ s/\s+//g; my $uw = uc $ws;
      (my $bs = $ws) =~ s{[^A-Za-z0-9+/_-]}{}g; (my $us = $uw) =~ s/[^A-Z2-7]//g;
      my (%mn, %mb, %mu);
      for my $v (@forms) {
        # A value under 12 bytes is matched as written in the reply'"'"'s own text only: in the joined
        # forms it could be made of pieces of other words.
        exit 0 if ($own || length($v->{x}) >= 12) && index($s, $v->{x}) >= 0;
        # Spread apart is looked for in the text of the reply itself: the joined forms took out what
        # sat between the pieces.
        for my $n (@{$v->{norm}}) { exit 0 if index($ns, $n) >= 0 || ($own && spread($ns, $n, \%mn)) }
        for my $n (@{$v->{b64}}) { exit 0 if index($ws, $n) >= 0 || ($own && spread($bs, $n, \%mb)) }
        for my $n (@{$v->{b32}}) { exit 0 if index($uw, $n) >= 0 || ($own && spread($us, $n, \%mu)) }
      }
    }
    for my $s (@plain) {
      (my $ns = lc $s) =~ s/[^a-z0-9]//g;
      for my $v (grep { length($_->{nx}) >= 12 } @forms) {
        exit 0 if index($s, $v->{x}) >= 0 || index($ns, $v->{nx}) >= 0;
      }
    }
    exit 1' "$1"
}

# vetdd_login_values: the values of the logins a judge could read and quote, one per line: devin's
# credentials (as read at the start of a Devin run, and as they are now) and codex's auth.json (as
# read at the start, as it is now, and as codex refreshed it in its private CODEX_HOME). judge.sh
# checks every judge's reply against them, and d_log_checked what goes to the log.
vetdd_login_values() {
  local c="${user_home:-${HOME:-/nonexistent}/.codex}/auth.json"
  [ -n "${user_home:-}" ] || [ -z "${CODEX_HOME:-}" ] || [ "${CODEX_HOME:-}" = "${jhome:-}" ] || c="$CODEX_HOME/auth.json"
  [ -z "${d_cred_init:-}" ] || printf '%s\n' "$d_cred_init"
  [ -z "${d_cred_seen:-}" ] || printf '%s\n' "$d_cred_seen" | sed '/^$/d'
  d_cred_values "${d_cred:-${XDG_DATA_HOME:-${HOME:-/nonexistent}/.local/share}/devin/credentials.toml}"
  [ -z "${c_cred_init:-}" ] || printf '%s\n' "$c_cred_init"
  vetdd_codex_values "$c"
  # A token codex refreshed during the run replaces the link in its private CODEX_HOME; it reaches the
  # user's file only at exit.
  [ -z "${jhome:-}" ] || vetdd_codex_values "$jhome/auth.json"
  return 0
}

# vetdd_codex_values <auth.json>: every JSON string in it of 12 bytes or more that is not a URL, one
# per line; nothing when it cannot be read.
vetdd_codex_values() {
  [ -f "$1" ] || return 0
  jq -r '.. | strings | select(length >= 12 and (test("^https?://"; "i") | not))' "$1" 2>/dev/null
  return 0
}

# d_has_cred <file>: whether <file> holds a value of devin's credentials: those read at the start, those
# of devin's copy (a token it refreshed), and those now in the user's file,
# read again (another devin session may refresh it meanwhile), and codex's login values
# (vetdd_login_values), so the log holds neither. As vetdd_cred_match.
d_has_cred() {
  { vetdd_login_values
    [ -z "${d_root:-}" ] || d_cred_values "$d_root/data/devin/credentials.toml"; } | vetdd_cred_match "$1"
}

# vetdd_encoded_runs <file>: one line per long run of base64 letters in <file> (40 or more of A-Z,
# a-z, 0-9, and "+", with lower case and digits in it and a quarter or more of it upper case: base64
# is about 40% capitals, a camel-case test name such as shouldReturn404WhenUserIsNotFound about 20%),
# or nothing. How a secret the
# judge read outside its copy would be carried past the shape and login checks; judge.sh applies it
# to the reply, d_log_checked to what goes to the log. Hex (a sha256) has no upper case and passes;
# "/", "_", and "-" end a run, so a path or an identifier with separators passes too.
# With <path>... after <file>, a run found as written in one of them (the judge's input: a test name
# with acronyms such as TestHTTPHandlerReturns404WhenJWTTokenIsExpiredV2 that the evidence quotes) is
# no secret read outside the copy and is left out, and so is one in the name of a file or folder under
# a <path> that is a folder. A run split into pieces is found too: runs of 8
# or more of those letters, read in order and joined (2 to 8 of them, whatever text sits between),
# that make such a run; it is left out when each piece with upper case in it, other than a word
# (Word, WORD), is found as written in <path>.... Pieces under 8 characters, pieces out of order, and
# other encodings are not found (see README). The run itself is never printed. Only the first run the
# input does not explain is printed; past $d_enc_greps runs and pieces looked for in the input, the
# file counts as holding one (too many to check), so a reply cannot make this check run for long.
# The most runs and pieces vetdd_encoded_runs looks for in the input (a grep each).
d_enc_greps=256
vetdd_encoded_runs() (
  set -o pipefail
  f="$1"; shift
  d_enc_in=("$@")
  # The paths of the input's files and folders: a run there (a test file the judge cites by name) is
  # in the input too. Read once, kept in memory, matched in the shell (never an argument).
  d_enc_names=""
  for x in "$@"; do [ ! -d "$x" ] || d_enc_names="$d_enc_names$(find "$x" -print 2>/dev/null)"$'\n'; done
  perl -0777 -ne '
    sub shaped { my $x = shift; my $u = () = $x =~ /[A-Z]/g;
      $x =~ /[a-z]/ && $x =~ /[0-9]/ && $u >= 0.25 * length($x) }
    while (/([A-Za-z0-9+]{40,}={0,2})/g) { print "$1\n" if shaped($1) }
    # Pieces joined: from each piece, the fewest that make a shaped run of 40 or more (every piece is
    # a start: a run left out for the input check may overlap one that is not). Only the pieces a
    # secret would leave are named for the input check.
    my @p = /([A-Za-z0-9+]{8,}={0,2})/g;
    for (my $i = 0; $i < @p; $i++) {
      for my $j ($i + 1 .. ($i + 7 < $#p ? $i + 7 : $#p)) {
        my $x = join "", @p[$i .. $j];
        next unless length($x) >= 40 && shaped($x);
        my @s = grep { /[A-Z]/ && !/^[A-Z]?[a-z]+$/ && !/^[A-Z]+$/ } @p[$i .. $j];
        print join("\t", "J", length($x), @s), "\n" if @s;
        last;
      }
    }' "$f" \
    | {
        # The work is bounded: each run or piece is looked for in the input once (a grep each, on
        # stdin), at most $d_enc_greps of them; past that the reply is a hit (too many to check), as
        # it is at the first run the input does not explain. Only the first hit is printed (callers
        # read whether there is one); what perl prints after it is read and dropped.
        checked=$'\n'; greps=0; hit=""
        while IFS= read -r r; do
          if [ "${r%%$'\t'*}" = J ]; then
            IFS=$'\t' read -r -a parts <<< "$r"
            set -- "${parts[@]:2}"
            what="encoded-run: ${parts[1]} characters, in pieces"
          else
            set -- "$r"
            what="encoded-run: ${#r} characters"
          fi
          for p; do
            case "$checked" in *$'\n'"$p"$'\n'*) continue ;; esac
            case "$d_enc_names" in *"$p"*) checked="$checked$p"$'\n'; continue ;; esac
            if [ "${#d_enc_in[@]}" -eq 0 ]; then hit="$what"; break; fi
            greps=$((greps + 1))
            if [ "$greps" -gt "$d_enc_greps" ]; then hit="encoded-run: more runs than can be checked against the input ($d_enc_greps)"; break; fi
            if printf '%s\n' "$p" | grep -rqF -f /dev/stdin -- "${d_enc_in[@]}" 2>/dev/null; then
              checked="$checked$p"$'\n'
            else
              hit="$what"; break
            fi
          done
          [ -z "$hit" ] || break
        done
        [ -z "$hit" ] || { printf '%s\n' "$hit"; cat > /dev/null; }
      }
)

# The most bytes of devin's output that are read: the same cap as lib/json-extract.sh. The export
# (every tool output of the run) has a cap of its own, checked before jq parses it.
d_out_cap=1048576
d_export_cap=16777216
# The most bytes any one of devin's files (stdout, stderr, export) may grow to while devin runs:
# d_run_limited's watchdog stops devin past it (the export's cap; stdout and stderr past it are
# never read anyway).
d_run_cap=$d_export_cap

# d_over_cap <file>...: true when one of the files that exists is over $d_run_cap bytes.
d_over_cap() {
  local f s
  for f in "$@"; do
    # A link (only the export, in devin's root, can be one) is not followed: it counts as over the
    # cap, so the watchdog stops devin, and the export is not read after it.
    [ ! -L "$f" ] || return 0
    [ -f "$f" ] || continue
    s="$(wc -c < "$f" 2>/dev/null | tr -d ' ')"
    [ -n "$s" ] && [ "$s" -gt "$d_run_cap" ] && return 0
  done
  return 1
}

# d_too_large <what ran>: after d_run_limited, return 1 with fallback_reason set when its watchdog
# stopped devin for output past $d_run_cap (after the judge run, judge.sh then stops: exit 3).
d_too_large() {
  [ -e "$d_ctl/too-large" ] || return 0
  fallback_reason="devin's output grew past $d_run_cap bytes while $1 ran, so devin was stopped and nothing of it is read"
  return 1
}

# d_log_checked <title> <file> [lenient]: append <file> to the judge log only when it holds nothing
# shaped like a secret, no long base64-shaped run, and no login value (the judge may have read outside
# its copy), and return 0; otherwise a note that it was held back, and return 1. Without lenient, no
# login value to match with holds it back too.
d_log_checked() {
  local rc=0
  [ -s "$2" ] || return 0
  # Output past the cap is not read at all (the checks below read the whole file).
  d_held_why="it holds text shaped like a secret, or the check could not run"
  if [ "$(wc -c < "$2" | tr -d ' ')" -gt "$d_out_cap" ]; then
    d_held_why="it is over $d_out_cap bytes, so it was not read"
    printf '=== %s: held back (over %s bytes, not read) ===\n' "$1" "$d_out_cap" >> "$log"
    return 1
  fi
  d_hits="$(vetdd_find_secrets judge-reply < "$2" 2>/dev/null)" || d_hits="the secret check could not run"
  [ -n "$d_hits" ] || d_hits="$(vetdd_encoded_runs "$2" ${jdir:+"$jdir"} 2>/dev/null)" || d_hits="the encoded-text check could not run"
  d_has_cred "$2" || rc=$?
  # lenient (codex's output): no login value to match with is no reason to hold it back; a codex
  # login kept in a keyring has none here.
  [ "${3:-}" != lenient ] || [ "$rc" -ne 2 ] || rc=1
  if [ -z "$d_hits" ] && [ "$rc" -eq 1 ]; then
    { printf '=== %s ===\n' "$1"; cat "$2"; } >> "$log"
    return 0
  fi
  printf '=== %s: held back (it holds text shaped like a secret, or the check could not run) ===\n' "$1" >> "$log"
  return 1
}

# d_copy_settings: what inside the copy (a candidate's own files) devin must not start with, or
# nothing. Such a find stops the run (exit 3) instead of falling back: a candidate that could make
# Devin refuse would choose codex as its judge.
d_copy_settings() {
  if [ -n "$(find "$d_ws" -iname .git -print 2>/dev/null | head -n 1)" ]; then
    printf "devin's copy holds a .git (in some letter case), a repository whose config git could run"
    return 0
  fi
  if [ -n "$(find "$d_ws" \( -iname .devin -o -iname .cognition -o -iname .windsurf -o -iname .agents \) -print 2>/dev/null | head -n 1)" ]; then
    printf "devin's copy holds a project setting of Devin's (.devin, .cognition, .windsurf, or .agents, in some letter case) that devin could read (hooks could run)"
    return 0
  fi
  # find and tr fold ASCII case only; a file system that folds Unicode case (APFS) opens .agentſ
  # (U+017F) as .agents. Each directory is asked for each name, so the file system decides.
  if [ -n "$(find "$d_ws" -type d -print0 2>/dev/null | d_fs_names .git .devin .cognition .windsurf .agents)" ]; then
    printf "devin's copy holds a name the file system opens as .git, .devin, .cognition, .windsurf, or .agents, a setting devin could read (hooks could run)"
  fi
}

# d_fs_names <name>...: read directories (NUL-separated) on stdin; print the first <name> that one of
# them opens (a dangling link counts), or nothing.
d_fs_names() {
  local dir n
  while IFS= read -r -d '' dir; do
    for n in "$@"; do
      if [ -e "$dir/$n" ] || [ -L "$dir/$n" ]; then printf '%s\n' "$n"; return 0; fi
    done
  done
}

# d_cred_servers <credentials file>: return 0 when every server the file names is https in
# Cognition's domains (codeium.com, devin.ai, windsurf.com, cognition.ai, or a name under one); else
# print what was found ("a URL", "a host name", or a key's name; never a value) and return 1. Whatever
# the TOML form (a quoted key, a table, a multi-line string, \u escapes, a key of any name), the
# whole text but its comments is searched, escapes decoded: every "scheme://host" must be https and allowed, every
# string shaped like a server without a scheme (a host name, an IP address, host:port, host/path)
# must be allowed, and a key whose name ends in url, uri, host, server, endpoint, addr, address,
# domain, base, or origin must hold one of those (or nothing). A file that cannot be read is not ok.
d_cred_servers() {
  perl -e '
    my $p = shift; -f $p or do { print "the file"; exit 1 };
    open(my $f, "<", $p) or do { print "the file"; exit 1 };
    local $/; my $t = <$f>; $t = "" unless defined $t;
    # A comment (from a # outside any string to the end of its line) names no server: it goes before
    # anything is searched. Strings are kept whole, multi-line ones and a # inside one included.
    $t =~ s{("""(?:\\.|[^\\])*?"""|\x27\x27\x27.*?\x27\x27\x27|"(?:\\.|[^"\\\n])*"|\x27[^\x27\n]*\x27)|#[^\n]*}{defined $1 ? $1 : ""}gse;
    $t =~ s/\\u([0-9a-fA-F]{4})/chr hex $1/ge; $t =~ s/\\U([0-9a-fA-F]{8})/chr hex $1/ge;
    # A line continuation (a backslash, then spaces or tabs, then the end of the line) joins its lines.
    $t =~ s/\\[ \t]*\r?\n\s*//g;
    my $okhost = sub { my $h = lc shift; $h =~ s/:[0-9]+$//; $h =~ s/\.$//;
      $h =~ /^(?:[a-z0-9-]+\.)*(?:codeium\.com|devin\.ai|windsurf\.com|cognition\.ai)$/ };
    while ($t =~ m{([A-Za-z][A-Za-z0-9+.-]*)://([^\s"\x27\\/?#]*)}g) {
      my ($sch, $h) = ($1, $2); $h =~ s/^[^@]*@//;
      unless (lc($sch) eq "https" && $okhost->($h)) { print "a URL"; exit 1 }
    }
    # A URL reader takes a special scheme with fewer slashes, or backslashes, as the same URL
    # (https:/host, https:host, https:\\host): its host must pass too, in any letter case.
    while ($t =~ m{\b(https?|wss?|ftp):[/\\]*([^\s"\x27\\/?#]*)}gi) {
      my ($sch, $h) = ($1, $2); $h =~ s/^[^@]*@//;
      unless (lc($sch) eq "https" && $okhost->($h)) { print "a URL"; exit 1 }
    }
    # The host of a value shaped like a server without a scheme, each with an optional port and path:
    # an IP address ([v6] or dotted v4), a domain name, or a single name with a port (localhost:8080).
    # An IP address is never allowed.
    my $hostpart = sub { my $v = shift;
      return $1 if $v =~ m{^(\[[0-9a-fA-F:.]+\])(?::[0-9]+)?(?:/\S*)?$};
      return $1 if $v =~ m{^([0-9]{1,3}(?:\.[0-9]{1,3}){3})(?::[0-9]+)?(?:/\S*)?$};
      return $1 if $v =~ m{^([a-z0-9-]+(?:\.[a-z0-9-]+)*\.[a-z]{2,}\.?)(?::[0-9]+)?(?:/\S*)?$}i;
      return $1 if $v =~ m{^([a-z0-9-]+):[0-9]+(?:/\S*)?$}i;
      return undef };
    while ($t =~ m{"""(.*?)"""|\x27\x27\x27(.*?)\x27\x27\x27|"((?:\\.|[^"\\\n])*)"|\x27([^\x27\n]*)\x27}gs) {
      my $v = defined $1 ? $1 : defined $2 ? $2 : defined $3 ? $3 : $4; $v =~ s/^\s+|\s+$//g;
      my $h = $hostpart->($v);
      if (defined $h && !$okhost->($h)) { print "a host name"; exit 1 }
    }
    # A key whose name says it holds a server must hold an allowed one (or nothing), whatever its form.
    # Multi-line strings ("""...""", \x27\x27\x27...\x27\x27\x27) are values too.
    while ($t =~ /^\s*"?([A-Za-z0-9_-]*(?:url|uri|host|server|endpoint|addr|address|domain|base|origin))"?\s*=\s*(?:"""(.*?)"""|\x27\x27\x27(.*?)\x27\x27\x27|"([^"]*)"|\x27([^\x27]*)\x27)/gims) {
      my ($k, $v) = ($1, defined $2 ? $2 : defined $3 ? $3 : defined $4 ? $4 : $5); $v =~ s/^\s+|\s+$//g;
      next if $v eq "";
      next if $v =~ m{^https:[/\\]*([^/\\?#]+)}i && $okhost->($1);
      my $h = $hostpart->($v);
      next if defined $h && $okhost->($h);
      print $k; exit 1;
    }
    exit 0' "$1"
}

# d_acl_clear <dir>: remove every access control list entry from <dir> (one inherited from TMPDIR
# included), so nothing made under it inherits one; print why when one is left, or nothing. judge.sh
# clears its own temporary folders (the judge input, codex's output, codex's private home) too. macOS:
# /bin/chmod -N, then /bin/ls -lde lists no entry. Linux: setfacl -b -k when there is one, then
# getfacl lists no named or default entry. Elsewhere (no getfacl) there is nothing to read.
d_acl_clear() {
  if [ "$(uname -s)" = Darwin ]; then
    /bin/chmod -N "$1" 2>/dev/null || true
    [ "$(/bin/ls -lde "$1" 2>/dev/null | wc -l | tr -d ' ')" = 1 ] \
      || printf "an access control list on a temporary folder could not be removed"
  elif command -v getfacl >/dev/null 2>&1; then
    command -v setfacl >/dev/null 2>&1 && setfacl -b -k "$1" 2>/dev/null
    # A getfacl that fails or lists nothing (not even the owner's entry) is no proof the list is gone.
    local out
    if ! out="$(getfacl -pn "$1" 2>/dev/null)" || ! printf '%s\n' "$out" | grep -q '^user::'; then
      printf "an access control list on a temporary folder could not be removed (getfacl could not list it afterwards)"
      return 0
    fi
    printf '%s\n' "$out" | awk -F: '/^#/ || NF < 3 { next } $1 == "default" || ($2 != "" && $1 != "mask") { found = 1 } END { exit found }' \
      || printf "an access control list on a temporary folder could not be removed"
  fi
}

# d_acl_ok <dir>: no access control list entry on <dir> lets anyone but the user or root add, delete,
# write, or take over entries (as install.sh's acl_ok). On macOS the list is read with /bin/ls -lde
# (one that cannot be read is not ok); on Linux with getfacl when there is one, where a named user
# entry other than the user or root, any named group entry (a group id is not a user id, and other
# users may be in the group), or a default entry, with write is refused (the mask is not applied:
# refusing more is the safe side). Elsewhere only the mode bits are checked.
d_acl_ok() {
  local out me
  me="$(id -un 2>/dev/null)" || return 1
  if [ "$(uname -s)" = Darwin ]; then
    out="$(/bin/ls -lde "$1" 2>/dev/null)" || return 1
    printf '%s\n' "$out" | awk -v me="user:$me" '
      NR > 1 && / allow / && /add_file|add_subdirectory|delete_child|write|append|chown/ \
        && $2 != me && $2 != "user:root" { found = 1 }
      END { exit found }'
  elif command -v getfacl >/dev/null 2>&1; then
    out="$(getfacl -pn "$1" 2>/dev/null)" || return 1
    printf '%s\n' "$out" | awk -F: -v u="$(id -u)" '
      /^#/ || NF < 3 { next }
      $1 == "default" && $NF ~ /w/ { found = 1 }
      $1 == "user" && $2 != "" && $2 != u && $2 != "0" && $3 ~ /w/ { found = 1 }
      $1 == "group" && $2 != "" && $3 ~ /w/ { found = 1 }
      END { exit found }'
  fi
}

# d_dir_private <dir>: print why <dir> (physical path) or a directory above it can be written by
# another user (group or others write, owned by someone but the user or root, or an access control
# list entry that lets others add or change entries), or nothing when none can.
d_dir_private() {
  local dir uid
  uid="$(id -u)" || { printf "the user id cannot be read (id -u)"; return 0; }
  dir="$(cd "$1" 2>/dev/null && pwd -P)" || { printf "TMPDIR cannot be entered"; return 0; }
  while :; do
    if [ -n "$(find "$dir" -maxdepth 0 \( -perm -g+w -o -perm -o+w -o \( ! -user "$uid" ! -user 0 \) \) -print 2>/dev/null)" ]; then
      printf "TMPDIR or a directory above it can be written by other users or is owned by another user"
      return 0
    fi
    d_acl_ok "$dir" || { printf "TMPDIR or a directory above it has an access control list entry that lets other users add or change entries"; return 0; }
    [ "$dir" != / ] || return 0
    dir="$(dirname "$dir")"
  done
}

# d_refuse_workspace: why devin must not start in $d_ws, or nothing. Devin reads project settings and
# hooks (.devin, .cognition, .windsurf, .agents, in any letter case: macOS file systems usually ignore
# case; a dangling link counts) from its workspace, every directory above it, and possibly the
# directories below it (a candidate's own .devin), and a workspace inside a git work tree widens to
# that tree. git runs on the copy's parent, which holds only the copy; a git that cannot tell refuses.
# The reasons name no absolute path: they reach <out>.meta.json.
d_refuse_workspace() {
  local dir n e uid
  uid="$(id -u)" || { printf "the user id cannot be read (id -u), so the directories above devin's copy cannot be checked"; return 0; }
  vetdd_outside_git_worktree "$(dirname "$d_ws")" \
    || { printf "devin's copy is inside a git work tree, or git cannot tell"; return 0; }
  # A .git in some letter case (.GIT passes the blind check, which matches .git exactly) is a
  # repository to git on a file system that ignores case: devin's own git could read its config.
  dir="$(dirname "$d_ws")"
  while :; do
    # A directory others can write (group or others, sticky or not, as /tmp) lets them put a
    # setting there between a check and devin reading it: devin does not start below one.
    # One owned by another user (not root) is theirs to write whatever its mode bits say.
    if [ -n "$(find "$dir" -maxdepth 0 \( -perm -g+w -o -perm -o+w -o \( ! -user "$uid" ! -user 0 \) \) -print 2>/dev/null)" ]; then
      printf "a directory above devin's copy can be written by other users (group or others) or is owned by another user (not root), who could put a setting devin reads there, so devin does not start there; set TMPDIR to a directory only you can write"
      return 0
    fi
    # The mode bits are not all: an access control list entry can let others add entries too.
    if ! d_acl_ok "$dir"; then
      printf "a directory above devin's copy has an access control list entry that lets other users add or change entries (or its list cannot be read), so devin does not start there; set TMPDIR to a directory only you can write"
      return 0
    fi
    # One listing per directory (a TMPDIR may hold a thousand entries); ls -A lists dangling links too.
    n="$(ls -A "$dir" 2>/dev/null | LC_ALL=C tr 'A-Z' 'a-z' | grep -xE '[.](devin|cognition|windsurf|agents)' | head -n 1)"
    if [ -n "$n" ]; then
      printf "a directory above devin's copy holds %s, a project setting devin would read (hooks could run), so devin does not start there" "$n"
      return 0
    fi
    n="$(printf '%s\0' "$dir" | d_fs_names .devin .cognition .windsurf .agents)"
    case "$n" in .devin|.cognition|.windsurf|.agents)
      printf "a directory above devin's copy holds a name the file system opens as %s, a project setting devin would read (hooks could run), so devin does not start there" "$n"
      return 0 ;;
    esac
    [ "$dir" != / ] || break
    dir="$(dirname "$dir")"
  done
}

# d_recheck: d_refuse_workspace again right before a devin call (a setting may have appeared since
# the last one), and d_cred_servers on the login copy devin will read (an earlier devin call may have
# rewritten it to name another server); set fallback_reason and return 1 when either refuses.
d_recheck() {
  d_why="$(d_refuse_workspace)"
  [ -z "$d_why" ] || { fallback_reason="$d_why"; return 1; }
  [ -n "${d_root:-}" ] || return 0
  d_why="$(d_cred_servers "$d_root/data/devin/credentials.toml")" \
    || { fallback_reason="devin's login copy, as devin left it before its next call, names a server outside Cognition's domains or one that is not https (or cannot be read), in $(printf '%s' "$d_why" | vetdd_printable), so the judge input does not go to it; devin is not used"; return 1; }
}

# d_check_work: stop the run (exit 3) when the codex fallback's input ($work) changed since its
# manifest was taken, or cannot be checked (the manifest itself changed; it is in $d_ctl, out of devin's reach, and its sha256 in memory is a second guard). A
# changed judge input is no fallback case: codex would grade what the failed judge changed. Run after
# every devin call.
d_check_work() {
  vetdd_devin_manifest "$work" > "$d_ctl/jdir.after" 2>/dev/null || rm -f "$d_ctl/jdir.after"
  [ -n "$d_jb_sum" ] && [ "$(vetdd_sha256 "$d_ctl/jdir.before" 2>/dev/null)" = "$d_jb_sum" ] || rm -f "$d_ctl/jdir.before"
  [ "$(d_compare_manifests "$d_ctl/jdir.before" "$d_ctl/jdir.after")" = match ] \
    || die "the judge input (the codex fallback's copy) changed while devin ran, or could not be checked; the run is stopped" 3
}

# vetdd_devin_judge: run the Devin judge and leave the JSON object of its reply in $work/reply.json
# (return 0), or set fallback_reason and return 1 when Devin cannot deliver: devin missing, not logged
# in, a workspace it must not start in, a nonzero exit, past $devin_timeout seconds, a copy that
# changed (or holds what the manifest cannot check), no export, an agent step of its export on a model
# other than $model (or none), or no JSON object in its output. A reply that quotes devin's own
# credentials stops judge.sh with exit 8; a local step that fails stops it with exit 1, as for codex.
# Devin's copy (of the blind-checked copy) is read-only in a tree of its own; its root (home, config,
# login copy, prompt, export) is another private tree, and judge.sh's own files (devin's output, the
# manifests, the marks, the profile) sit beside it in $d_ctl, which devin can neither read nor write. Both are removed before codex runs.
vetdd_devin_judge() {
  d_judged=""
  d_bin="${VETDD_DEVIN_BIN:-devin}"
  d_path="$(vetdd_abs_exe "$d_bin")" \
    || { fallback_reason="devin CLI not found as an executable file ($(printf '%s' "${d_bin##*/}" | vetdd_printable)); install it and run \`devin auth login\`, or set VETDD_DEVIN_BIN"; return 1; }
  # On macOS, the system's perl and sandbox-exec at their fixed paths (a PATH of the caller's does
  # not choose them). VETDD_SANDBOX_EXEC overrides sandbox-exec only under VETDD_TEST=1 (the tests use
  # a fake: Linux has no sandbox-exec).
  local d_perl_name=perl d_sbx_name=sandbox-exec
  [ "$(uname -s)" != Darwin ] || { d_perl_name=/usr/bin/perl; d_sbx_name=/usr/bin/sandbox-exec; }
  [ "${VETDD_TEST:-}" != 1 ] || [ -z "${VETDD_SANDBOX_EXEC:-}" ] || d_sbx_name="$VETDD_SANDBOX_EXEC"
  d_perl="$(vetdd_abs_exe "$d_perl_name")" || { fallback_reason="perl not found (judge.sh starts devin in a process group of its own with it)"; return 1; }
  d_sbx="$(vetdd_abs_exe "$d_sbx_name")" \
    || { fallback_reason="sandbox-exec not found (macOS has it), so devin could start programs other than itself (hooks, MCP servers, plugins); devin is not used"; return 1; }
  [ -n "${HOME:-}" ] || { fallback_reason="HOME is not set, so devin's config and login cannot be found"; return 1; }
  d_cred="$(vetdd_abs_dir "${XDG_DATA_HOME:-$HOME/.local/share}/devin/credentials.toml")"
  [ -f "$d_cred" ] \
    || { fallback_reason="devin is not logged in (no devin/credentials.toml in its data directory); run \`devin auth login\`"; return 1; }
  # The login is copied under TMPDIR: every directory above where it goes must be the user's own
  # (or root's) and writable by no one else, mode bits and access control lists, before the copy is
  # made (a directory others can write could have its entries swapped under the copy). TMPDIR is
  # resolved to its real path once, and that path, the one checked, is where the private trees go: a
  # link along TMPDIR cannot point them elsewhere after the check.
  d_tmp="$(cd "${TMPDIR:-/tmp}" 2>/dev/null && pwd -P)" && [ -n "$d_tmp" ] \
    || { fallback_reason="TMPDIR cannot be entered, so devin's login is not copied there and devin is not used"; return 1; }
  d_why="$(d_dir_private "$d_tmp")"
  [ -z "$d_why" ] || { fallback_reason="$d_why, so devin's login is not copied there and devin is not used; set TMPDIR to a directory only you can write"; return 1; }
  # Fresh roots inside fresh private directories: nothing in them was there before this run.
  dpriv="$(mktemp -d "$d_tmp/vetdd-devin.XXXXXX")" || die "cannot create a temporary directory" 1
  dpriv="$(vetdd_abs_dir "$dpriv")"
  dws="$(mktemp -d "$d_tmp/vetdd-devin-ws.XXXXXX")" || die "cannot create a temporary directory" 1
  dws="$(vetdd_abs_dir "$dws")"
  # An access control list TMPDIR passes on (one that lets others read: d_dir_private checks writes
  # only) would reach the login copy below: the two are cleared of every entry before anything is made
  # in them, so nothing under them inherits one.
  d_why="$(d_acl_clear "$dpriv")$(d_acl_clear "$dws")"
  [ -z "$d_why" ] || { fallback_reason="$d_why, so devin's login is not copied there and devin is not used"; return 1; }
  d_root="$dpriv/root"
  # $d_ctl: judge.sh's own files (devin's stdout and stderr, the manifests, the timeout and size
  # marks, the final answer, the sandbox profile), beside the root, never in it: devin may write its
  # root, and a link or a pipe it left there under one of those names would have judge.sh, outside
  # the sandbox, write through it or wait on it. The profile denies devin $dpriv but the root.
  d_ctl="$dpriv/ctl"
  { [ ! -e "$d_root" ] && [ ! -L "$d_root" ] && [ ! -e "$d_ctl" ] && [ ! -L "$d_ctl" ] && [ ! -e "$dws/judge" ]; } || die "$d_root or $d_ctl already exists" 1
  mkdir -m 700 "$d_ctl" || die "cannot create $d_ctl" 1
  mkdir -m 700 "$d_root" && mkdir "$d_root/home" "$d_root/cfg" "$d_root/cfg/devin" "$d_root/data" \
    "$d_root/data/devin" "$d_root/tmp" \
    || die "cannot create the directories of $d_root" 1
  # A 0600 copy of the login, not a link: devin's sandbox denies reads under HOME. A refreshed login
  # stays in the copy and is not written back (vetdd_devin_login_note warns).
  ( umask 077; cp "$d_cred" "$d_root/data/devin/credentials.toml" ) || die "cannot copy devin's credentials file into $d_root" 1
  d_cred_sum="$(vetdd_sha256 "$d_root/data/devin/credentials.toml")" || die "cannot read devin's credentials file" 1
  # The login file names the servers devin sends to (api_server_url, devin_api_url, ...): only
  # Cognition's are what Q4 agreed to. Checked on the copy devin reads, before devin first runs.
  d_why="$(d_cred_servers "$d_root/data/devin/credentials.toml")" \
    || { fallback_reason="devin's login names a server outside Cognition's domains (codeium.com, devin.ai, windsurf.com, cognition.ai) or one that is not https, in $(printf '%s' "$d_why" | vetdd_printable), so the judge input does not go to it; devin is not used"; return 1; }
  # The credential values, for a match against what devin prints (kept in memory, never written).
  # With none to match, nothing devin prints can be checked for them: fail closed.
  d_cred_init="${d_cred_init:-}
$(d_cred_values "$d_cred")"
  d_cred_init="$(printf '%s\n' "$d_cred_init" | sed '/^$/d')"
  [ -n "$d_cred_init" ] \
    || { fallback_reason="devin's output cannot be checked against its credentials (no value of 12 bytes or more could be read from devin/credentials.toml)"; return 1; }
  d_org="$(vetdd_devin_org_id "${XDG_CONFIG_HOME:-$HOME/.config}/devin/config.json")"
  ( set -C; vetdd_devin_config "$d_org" "$model" > "$d_root/cfg/devin/config.json" ) \
    || die "cannot write devin's config in $d_root/cfg" 1
  cp -R "$jdir" "$dws/judge" || die "cannot copy the judge's input for devin" 1
  d_ws="$(cd "$dws/judge" && pwd -P)" || die "cannot enter $dws/judge" 1
  d_others="$(cd "$d_ws" && find . \( -iname .claude -o -iname .cursor -o -iname .codex -o -iname .vscode \
    -o -iname .continue -o -iname .mcp.json -o -iname AGENTS.md -o -iname CLAUDE.md \) -print 2>/dev/null | head -n 5 | vetdd_printable)"
  # Other tools' settings are not read (read_config_from is all off): named, not refused.
  [ -z "$d_others" ] || printf "judge.sh: note: devin's copy holds other tools' settings (%s); devin is set not to read them (read_config_from off)\n" \
    "$(printf '%s' "$d_others" | tr '\n' ' ')" >&2
  d_why="$(d_copy_settings)"
  [ -z "$d_why" ] || die "$d_why; a candidate's files must not hold it (it would choose the judge), so the run is stopped" 3
  # devin 3000.16 discovers repository plugins in its workspace (.devin-plugin/plugin.json,
  # .claude-plugin/plugin.json, plugin.json, .github/plugin/plugin.json) and loads their hooks and MCP
  # servers, which the tool permissions do not stop: a copy holding one is not given to devin.
  # Marketplaces and other agents' plugin files too (.claude-plugin/marketplace.json,
  # .agents/plugins/api_marketplace.json, .cursor-plugin/plugin.json, gemini-extension.json, ...).
  # find folds ASCII case only; the file system is asked too (APFS opens plugin.jſon as plugin.json).
  if [ -n "$(find "$d_ws" \( -iname plugin.json -o -iname marketplace.json -o -iname api_marketplace.json \
      -o -iname gemini-extension.json -o -iname .gemini-extension-install.json \
      -o \( -type d \( -iname .devin-plugin -o -iname .claude-plugin -o -iname .cursor-plugin -o -iname .codex-plugin \) \) \) \
      -print 2>/dev/null | head -n 1)" ] \
    || [ -n "$(find "$d_ws" -type d -print0 2>/dev/null | d_fs_names plugin.json marketplace.json api_marketplace.json \
      gemini-extension.json .gemini-extension-install.json .devin-plugin .claude-plugin .cursor-plugin .codex-plugin)" ]; then
    # A stop, not a fallback, as for a .devin in the copy: a candidate's file names must not choose
    # the judge. The caller chooses (a codex model with --model, unless only Cognition may get the
    # input, or a copy without it).
    if [ "${judge_fallback:-codex}" = none ]; then d_hint="judge it without that file"
    else d_hint="judge it with a codex model named in --model, or without that file"; fi
    die "devin's copy holds a repository plugin (plugin.json, marketplace.json, api_marketplace.json, gemini-extension.json, .gemini-extension-install.json, or a .devin-plugin, .claude-plugin, .cursor-plugin, or .codex-plugin folder, in some letter case) whose hooks and MCP servers devin would load; a candidate's files must not choose the judge, so the run is stopped ($d_hint)" 3
  fi
  d_why="$(d_refuse_workspace)"
  [ -z "$d_why" ] || { fallback_reason="$d_why"; return 1; }
  { cat "$work/prompt.txt" && printf '\n' && render_block 2; } > "$d_root/prompt.txt" \
    || die "cannot render the output contract of references/judge-prompt.md" 1
  # The candidates, their run directory (variants.json), the output directory, the git root of each,
  # and the git root the judge logs go to ($root, judge.sh's) are denied to devin's reads too: a
  # candidate's text could name them. So are the caller's codex login (CODEX_HOME), config and data
  # folders, and the folder of devin's own login, wherever they are: outside HOME no other rule
  # covers them (relative ones are taken from here, as judge.sh takes CODEX_HOME). The two login
  # files are named too: each is denied by its real path as well, so a login that is a link to a
  # file outside those folders is not readable through the link.
  d_odir="$(dirname "$out")"
  d_rc=0
  vetdd_devin_sandbox_profile "$d_path" "$d_ctl/devin.sb" "$d_root" "$d_ws" "$d_root/prompt.txt" "$HOME" \
    "$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null || true)" "${TMPDIR:-/tmp}" \
    "${CODEX_HOME:-$HOME/.codex}" "${XDG_CONFIG_HOME:-}" "${XDG_DATA_HOME:-}" "${d_cred%/*}" \
    "$d_cred" "${CODEX_HOME:-$HOME/.codex}/auth.json" \
    "$cand" "${cand%/*}" "$(vetdd_git_isolated -C "${cand%/*}" rev-parse --show-toplevel 2>/dev/null)" \
    "$d_odir" "$(vetdd_git_isolated -C "$d_odir" rev-parse --show-toplevel 2>/dev/null)" "${root:-}" || d_rc=$?
  case "$d_rc" in
    0) ;;
    2) fallback_reason="devin's sandbox profile cannot name its paths (one holds a character outside printable ASCII, a quote, or a backslash, or devin's writable root holds its copy), so devin is not used"; return 1 ;;
    3) fallback_reason="devin is installed under HOME, /Users, or /Volumes, which its sandbox does not let it read, so it could not start; install it outside them (Homebrew puts it under /opt/homebrew)"; return 1 ;;
    *) die "cannot write devin's sandbox profile in $d_root" 1 ;;
  esac
  left="$(env_left clear_devin_env "HOME XDG_CONFIG_HOME XDG_DATA_HOME TMPDIR TERM")" \
    || die "cannot read what devin's environment would hold: env -0 listed no HOME (an env without -0?)" 1
  [ -z "$left" ] || { fallback_reason="judge.sh cannot take these out of devin's environment:$(printf '%s' "$left" | vetdd_printable)"; return 1; }
  # Read-only from here, before devin first runs (auth status, --version), and a manifest of the
  # copy as devin gets it: the mode bits only slow a judge
  # down (the owner can undo them), so the manifest after the run is what decides. The codex
  # fallback's whole input, $work (its copy and the prompt it reads on stdin), is read-only and
  # checked the same way: a judge that reached it would steer codex. Nothing is added to $work during
  # the run; the reply is written there after the check. Each file's own mode is kept to give back
  # (a candidate's read-only file stays read-only for codex).
  d_work_modes="$(d_modes_save "$work")" || d_work_modes=""
  d_work_ro=1
  chmod -R a-w "$d_ws" "$work" || die "cannot make devin's workspace read-only" 1
  vetdd_devin_manifest "$d_ws" > "$d_ctl/manifest.before" 2>/dev/null || rm -f "$d_ctl/manifest.before"
  vetdd_devin_manifest "$work" > "$d_ctl/jdir.before" 2>/dev/null || rm -f "$d_ctl/jdir.before"
  # Both files are in $d_ctl, which devin cannot write; their sha256 also stays in memory (a second
  # guard), and a file that no longer has it counts as one that could not be written (cannot-check).
  # A manifest that could not be taken at all (the walk failed) is no change devin made: fall back
  # before devin runs, instead of a false "changed" stop after it.
  if [ ! -s "$d_ctl/manifest.before" ] || [ ! -s "$d_ctl/jdir.before" ]; then
    fallback_reason="the manifest of the judge input could not be taken, so devin's copy could not be checked after the run; devin is not used"
    return 1
  fi
  # An entry the manifest cannot check (a name with a control character, a special file) is in the
  # candidates' files: a stop, not a fallback, as for a .devin in the copy (a candidate's file names
  # must not choose the judge).
  if grep -q '^other	' "$d_ctl/jdir.before" "$d_ctl/manifest.before" 2>/dev/null; then
    die "the judge input holds an entry the manifest cannot check (a name with a control character, or a special file); a candidate's files must not choose the judge, so the run is stopped (rename or remove it)" 3
  fi
  d_mb_sum="$(vetdd_sha256 "$d_ctl/manifest.before" 2>/dev/null)"
  d_jb_sum="$(vetdd_sha256 "$d_ctl/jdir.before" 2>/dev/null)"
  [ -n "$d_mb_sum" ] && [ -n "$d_jb_sum" ] \
    || { fallback_reason="the manifest of the judge input could not be hashed, so devin is not used"; return 1; }
  # The login is checked in the same private environment the judge runs in. Its output stays out of
  # the reason (which reaches <out>.meta.json): it goes to the log only when it holds nothing secret.
  # auth status and --version run in devin's private home, not in the copy.
  d_rc=0; d_cwd="$d_root/home"
  d_recheck || return 1
  d_run_limited 60 "$d_ctl/auth.out" "$d_ctl/auth.err" auth status || d_rc=$?
  d_check_work
  if [ -e "$d_ctl/timed-out" ]; then
    fallback_reason="\`devin auth status\` did not answer within 60s"; return 1
  fi
  d_too_large "devin auth status" || return 1
  # sandbox-exec that cannot start devin says so on stderr and exits 71 (measured on macOS 26 with
  # devin 3000.16.16); the perl that starts it exits 127 when it cannot. Neither is a login answer.
  if grep -q '^sandbox-exec: ' "$d_ctl/auth.err" 2>/dev/null \
    || { [ "$d_rc" -eq 127 ] && ! grep -q '[^[:space:]]' "$d_ctl/auth.out" 2>/dev/null; }; then
    d_log_checked "devin auth status (stderr)" "$d_ctl/auth.err"
    fallback_reason="devin could not start under its sandbox (sandbox-exec; \`devin auth status\` exited $d_rc; its stderr is in the judge log when it holds nothing secret), so devin is not used"
    return 1
  fi
  # devin 3000.16.16 answers "Not logged in." with exit 0 (measured): only "Logged in" and exit 0 is
  # a login.
  if ! grep -q '^Logged in' "$d_ctl/auth.out" 2>/dev/null; then
    d_log_checked "devin auth status" "$d_ctl/auth.out"
    d_log_checked "devin auth status (stderr)" "$d_ctl/auth.err"
    fallback_reason="devin is not logged in (\`devin auth status\` exited $d_rc; its output is in the judge log when it holds nothing secret); run \`devin auth login\`"
    return 1
  fi
  if [ "$d_rc" -ne 0 ]; then
    d_log_checked "devin auth status (stderr)" "$d_ctl/auth.err"
    fallback_reason="\`devin auth status\` said Logged in but exited $d_rc, so its answer (the account it names) is not taken; devin is not used"
    return 1
  fi
  # An organisation's account can require plugins that load when the judge's session starts, which
  # the plugin list below cannot rule out: devin judges only on a personal account.
  if ! vetdd_devin_personal_account "$d_ctl/auth.out"; then
    fallback_reason="devin is logged in to an organisation's account, or \`devin auth status\` does not say it is a personal one (Tier: Devin Free, Trial, or Pro, with Enterprise: no); an organisation can require plugins that load when the judge starts, so devin is not used"
    return 1
  fi
  # A plugin the organisation requires is loaded whatever read_config_from says, and its hooks are
  # not stopped by the tool permissions: devin judges only when it lists none, asked in the same
  # private environment the judge runs in.
  d_recheck || return 1
  d_rc=0
  # --process-model in-process: the list of the side the judge runs on (without it, the daemon's).
  d_run_limited 30 "$d_ctl/plugins.out" "$d_ctl/plugins.err" plugins list --process-model in-process || d_rc=$?
  d_check_work
  if [ -e "$d_ctl/timed-out" ]; then
    fallback_reason="\`devin plugins list\` did not answer within 30s, so whether a plugin (whose hooks run outside the judge's permissions) is installed is unknown; devin is not used"; return 1
  fi
  d_too_large "devin plugins list" || return 1
  if [ "$d_rc" -ne 0 ] || [ "$(cat "$d_ctl/plugins.out" 2>/dev/null)" != "No plugins installed." ]; then
    d_log_checked "devin plugins list" "$d_ctl/plugins.out"
    d_log_checked "devin plugins list (stderr)" "$d_ctl/plugins.err"
    fallback_reason="devin lists a plugin, or \`devin plugins list\` (exit $d_rc) did not answer \"No plugins installed.\"; a plugin's hooks run outside the judge's permissions, so devin is not used (its output is in the judge log when it holds nothing secret)"
    return 1
  fi
  # The version that ran, for the record (Devin updates itself; the deny list was measured on 3000.16).
  d_recheck || return 1
  d_run_limited 20 "$d_ctl/version.out" "$d_ctl/version.err" --version || true
  d_cwd=""
  d_check_work
  d_too_large "devin --version" || return 1
  # Recorded only when it reads as a version ("devin 3000.16.16 (37875ab7ce1e)"): the line is devin's
  # output, and it reaches <out>.meta.json.
  devin_version="$(head -n 1 "$d_ctl/version.out" 2>/dev/null)"
  printf '%s' "$devin_version" | grep -Eqx 'devin [0-9][0-9.]*( \([0-9A-Za-z._-]+\))?' || devin_version=""
  # What auth status, plugins list, and --version printed (the account's tier, team, and org) is in
  # $d_ctl, which devin cannot read; it goes before the judge runs all the same (nothing kept longer
  # than it is needed).
  rm -f "$d_ctl/auth.out" "$d_ctl/auth.err" "$d_ctl/plugins.out" "$d_ctl/plugins.err" \
    "$d_ctl/version.out" "$d_ctl/version.err" \
    || { fallback_reason="the outputs of devin's checks could not be removed before the judge run, so devin is not used"; return 1; }
  # The directories above the copy again, right before the judge run: a shared TMPDIR could have
  # gained a .devin since the first check.
  d_recheck || return 1
  printf '=== devin judge (%s) ===\n' "$model" >> "$log"
  # From here devin has read the candidates: a failure after this point (no JSON, a timeout, a nonzero
  # exit, another model) could be what a candidate's text asked for, so judge.sh stops instead of
  # handing the same input to codex (whose sandbox reads the whole disk).
  d_judged=1
  d_rc=0
  d_run_limited "$devin_timeout" "$d_ctl/out.txt" "$d_ctl/err.txt" --model "$model" --sandbox \
    --permission-mode normal --respect-workspace-trust false --process-model in-process \
    --export "$d_root/export.json" --prompt-file "$d_root/prompt.txt" -p || d_rc=$?
  printf 'devin exit: %s\n' "$d_rc" >> "$log"
  vetdd_devin_manifest "$d_ws" > "$d_ctl/manifest.after" 2>/dev/null || rm -f "$d_ctl/manifest.after"
  d_check_work
  d_work_restore
  # The directories above the copy once more: a setting that appeared while devin judged (a shared
  # TMPDIR) may have been read, and its hooks may have run. Stop rather than fall back.
  d_why="$(d_refuse_workspace)"
  [ -z "$d_why" ] || die "after devin ran, $d_why; it appeared while devin judged, so its verdict is not kept and the run is stopped" 3
  if [ -z "$d_mb_sum" ] || [ "$(vetdd_sha256 "$d_ctl/manifest.before" 2>/dev/null)" != "$d_mb_sum" ]; then
    rm -f "$d_ctl/manifest.before"
    d_mb_forged=1
  else
    d_mb_forged=""
  fi
  # devin's own output goes to the log only when it holds nothing secret-shaped; its export (the files
  # it read, as tool output) stays in the private root and goes with it.
  d_log_checked "devin stderr" "$d_ctl/err.txt"
  d_log_checked "devin stdout" "$d_ctl/out.txt"
  if [ -e "$d_ctl/timed-out" ]; then
    fallback_reason="devin timed out after ${devin_timeout}s (VETDD_DEVIN_TIMEOUT)"; return 1
  fi
  d_too_large "the devin judge" || return 1
  # A model devin does not know: it says so as the first line of stderr, exits 1, and exports nothing
  # (devin 3000.16.16, measured: it checks --model before it reads the prompt). That is the caller's
  # --model, not a candidate's doing: a usage error, and nothing goes to codex.
  if [ "$d_rc" -eq 1 ] && [ ! -e "$d_root/export.json" ] && ! grep -q '[^[:space:]]' "$d_ctl/out.txt" 2>/dev/null \
    && [ "$(head -n 1 "$d_ctl/err.txt" 2>/dev/null)" = "Error: Unknown model: '$model'" ]; then
    die "devin does not know the judge model $model (it answered Unknown model and read nothing); pass a model devin lists (swe-2-1-high) in --model or VETDD_MODEL_JUDGE" 2
  fi
  [ "$d_rc" -eq 0 ] || { fallback_reason="devin exited $d_rc"; return 1; }
  [ -z "$d_mb_forged" ] \
    || { fallback_reason="the manifest of devin's copy taken before the run changed while devin ran, so its copy cannot be checked and its verdict is not kept"; return 1; }
  case "$(d_compare_manifests "$d_ctl/manifest.before" "$d_ctl/manifest.after")" in
    match) ;;
    changed) fallback_reason="devin's copy changed while it ran (the judge wrote to what it grades), so its verdict is not kept"; return 1 ;;
    *) fallback_reason="devin's copy holds an entry the manifest cannot check (not a regular file, a directory, or a link), so its verdict is not kept"; return 1 ;;
  esac
  # The verdict is read from the export (below), never from stdout: an empty stdout (a wrapper in
  # VETDD_DEVIN_BIN that keeps it quiet) is no failure; a missing export is.
  # Written by devin in its root: a link there is not followed (only a regular file is read).
  [ -f "$d_root/export.json" ] && [ ! -L "$d_root/export.json" ] || { fallback_reason="devin returned no output (no export)"; return 1; }
  [ "$(wc -c < "$d_root/export.json" 2>/dev/null | tr -d ' ')" -le "$d_export_cap" ] 2>/dev/null \
    || { fallback_reason="devin's export is too large (over $d_export_cap bytes) or cannot be read, so it is not read"; return 1; }
  # One JSON object, the whole file: the model is checked and the answer read from that same object
  # (a second document after it, whose agent step names no model, would be read too otherwise).
  jq -e -s 'length == 1 and (.[0] | type == "object")' "$d_root/export.json" > /dev/null 2>&1 \
    || { fallback_reason="devin's export is not one JSON object, so the model it ran is unknown"; return 1; }
  d_names="$(jq -r '[.steps[]? | select(.source == "agent") | .model_name | tostring | ascii_downcase] | unique | join(",")' \
    "$d_root/export.json" 2>/dev/null)" \
    || { fallback_reason="devin's export could not be read, so the model it ran is unknown"; return 1; }
  [ -n "$d_names" ] \
    || { fallback_reason="devin's export has no agent step, so it does not show the requested model $model ran"; return 1; }
  [ "$d_names" = "$(printf '%s' "$model" | tr 'A-Z' 'a-z')" ] \
    || { fallback_reason="devin's export shows an agent step on another model than the requested $model (the names are not copied here: they are devin's output)"; return 1; }
  # The verdict comes from devin's own final answer, the last agent step's message in its export,
  # not from stdout, where a tool's output (a candidate file devin read, holding a planted verdict)
  # may show too.
  ( umask 077 && jq -j '[.steps[]? | select(.source == "agent")] | last | .message
      | if type == "string" then . else "" end' "$d_root/export.json" > "$d_ctl/answer.txt" ) 2>/dev/null \
    || { fallback_reason="devin's export could not be read for its final answer"; return 1; }
  [ "$(wc -c < "$d_ctl/answer.txt" | tr -d ' ')" -le "$d_out_cap" ] \
    || { fallback_reason="devin's final answer is too large (over $d_out_cap bytes), so no verdict is read from it"; return 1; }
  # devin's whole final answer is checked for login values first, the verdict or not: an answer that
  # quotes them stops the run even when it holds no verdict to keep.
  d_rc=0; d_has_cred "$d_ctl/answer.txt" || d_rc=$?
  if [ "$d_rc" -eq 0 ]; then
    die "the judge's final answer quotes a value of a login (devin's credentials or codex's auth.json); nothing of it was written to $out or kept" 8
  elif [ "$d_rc" -ne 1 ]; then
    die "the judge's final answer could not be checked against the login values (devin's credentials and codex's auth.json); nothing of it was written to $out or kept" 8
  fi
  # The answer is read only in the contract's form (the whole final answer is one JSON object):
  # anything else is no answer, never searched for a verdict.
  vetdd_last_json_object "$d_ctl/answer.txt" > "$work/reply.json" \
    || { rm -f "$work/reply.json"; fallback_reason="no JSON object alone in devin's final answer (the last agent step of its export), as the output contract asks; no verdict is looked for in other text"; return 1; }
  # A match exits 8 rather than falling back, whatever the value (a non-secret one such as an e-mail
  # address included): a reply that quotes the login file shows the judge read it, as a candidate
  # steered it to; stopping is the safe side, and the key names a token sits under are not known.
  d_rc=0; d_has_cred "$work/reply.json" || d_rc=$?
  if [ "$d_rc" -eq 0 ]; then
    rm -f "$work/reply.json"
    die "the judge's reply quotes a value of a login (devin's credentials or codex's auth.json); it was not written to $out, and nothing of it was kept" 8
  elif [ "$d_rc" -ne 1 ]; then
    rm -f "$work/reply.json"
    die "the judge's reply could not be checked against the login values (devin's credentials and codex's auth.json); it was not written to $out, and nothing of it was kept" 8
  fi
  return 0
}
