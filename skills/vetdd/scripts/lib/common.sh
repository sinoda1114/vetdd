# Shared helpers for vetdd scripts (bash 3.2 compatible; builtins only until jq is confirmed).

# A pre-commit hook sources this file from the installed scripts, whatever its own copy's age: mark its
# environment, so check-evidence.sh treats it as --before-close even when a hook installed before #25
# does not pass the option (the mutation audit is not due before Close).
case "${0##*/}" in pre-commit) export VETDD_BEFORE_CLOSE=1 ;; esac

# vetdd_require_jq <script-name>: exit 2 with an install hint when jq is missing.
vetdd_require_jq() {
  command -v jq >/dev/null 2>&1 && return 0
  printf '%s: jq is required but not found; install it (macOS: brew install jq, Debian/Ubuntu: apt-get install jq)\n' "$1" >&2
  exit 2
}

# VETDD_ALNUM: the ASCII letters and digits, spelled out for a bracket expression. bash 3.2 matches a
# range such as [A-Za-z0-9] by the locale's collation, where it holds é and ß too (#50).
VETDD_ALNUM=ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789

# vetdd_is_slice_id <id>: ASCII letters, digits, . _ - ; must start with a letter or digit
# (keeps every slice inside .vetdd/evidence/).
vetdd_is_slice_id() {
  case "$1" in ["$VETDD_ALNUM"]*) ;; *) return 1 ;; esac
  case "$1" in *[!"$VETDD_ALNUM"._-]*) return 1 ;; esac
  return 0
}

# vetdd_split_hint <arg>: text to add to an error about <arg> when it holds a space or a tab. zsh does
# not split a variable, so "$OF" with "--oracle-file a --oracle-file b" in it, or "a.sh b.sh",
# arrives as one argument (#62). A file name may hold a space too, so the text is a condition and
# only explains a failure.
vetdd_split_hint() {
  case "$1" in
    *[$' \t']*) printf '%s' " (if you meant several arguments: that one holds several words, which the shell did not split, as zsh does not split \$VAR; write each argument out, or use a bash array in a script file)" ;;
  esac
}

# vetdd_printable: copy stdin to stdout without control characters (tab and newline stay), so text
# that came from a candidate, a verdict, or a file name cannot drive the operator's terminal.
vetdd_printable() {
  # Line by line, so a long-running producer's output shows as it comes. Per line: C0 and DEL by
  # byte; invalid UTF-8 next when iconv works (a lone C1 byte); then the C1 controls
  # (U+0080-U+009F), repeated so a removal cannot rejoin one. Valid UTF-8 stays.
  local line more use_iconv=0
  if [ "$(printf a | iconv -c -f UTF-8 -t UTF-8 2>/dev/null)" = a ]; then use_iconv=1; fi
  while :; do
    more=1
    IFS= read -r line || { more=0; [ -n "$line" ] || break; }
    printf '%s' "$line" | LC_ALL=C tr -d '\000-\010\013-\037\177' |
      if [ "$use_iconv" -eq 1 ]; then iconv -c -f UTF-8 -t UTF-8 2>/dev/null; else cat; fi |
      LC_ALL=C sed -e ':a' -e $'s/\xc2[\x80-\x9f]//' -e 'ta' | LC_ALL=C tr -d '\n'
    [ "$more" -eq 1 ] || break
    printf '\n'
  done
}

# vetdd_disk_name <dir> <path>: print the name <path> has on disk inside <dir> (its own directory),
# so another letter case on a case-insensitive file system resolves to one spelling. An entry with
# exactly the given name wins; otherwise only an entry whose name matches ignoring case counts, so a
# hard or symbolic link under another name is never taken for it. Falls back to the name as given.
# Only ASCII letter case is folded: a name the file system treats as the same through non-ASCII case
# or Unicode normalization (NFC/NFD) keeps the spelling given, so name such a file the same way on
# every run.
vetdd_disk_name() {
  local d="$1" p="$2" e given want
  given="${p##*/}"
  for e in "$d"/* "$d"/.[!.]* "$d"/..?*; do
    [ "${e##*/}" = "$given" ] && [ "$e" -ef "$p" ] && { printf '%s\n' "$given"; return 0; }
  done
  want="$(printf '%s' "$given" | tr 'A-Z' 'a-z')"
  for e in "$d"/* "$d"/.[!.]* "$d"/..?*; do
    # Builtins first: only a name of the same length can match ignoring case.
    [ "${#e}" -eq $(( ${#d} + 1 + ${#given} )) ] || continue
    [ "$(printf '%s' "${e##*/}" | tr 'A-Z' 'a-z')" = "$want" ] || continue
    if [ "$e" -ef "$p" ]; then printf '%s\n' "${e##*/}"; return 0; fi
  done
  printf '%s\n' "$given"
}

# vetdd_disk_path <root> <relative path>: the path under <root> with every component under its
# on-disk spelling (vetdd_disk_name), so Tests/a.sh and tests/a.sh are one path.
vetdd_disk_path() {
  local d="$1" rest="$2" comp out="" name
  while [ -n "$rest" ]; do
    case "$rest" in */*) comp="${rest%%/*}"; rest="${rest#*/}" ;; *) comp="$rest"; rest="" ;; esac
    [ -n "$comp" ] || continue
    name="$(vetdd_disk_name "$d" "$d/$comp")"
    out="${out:+$out/}$name"; d="$d/$name"
  done
  printf '%s\n' "$out"
}

# vetdd_file_mode: the permissions a new file gets under the current umask (0666 & ~umask), in octal,
# for a file made with mktemp (which is 0600) that replaces one written the ordinary way.
vetdd_file_mode() { printf '%o' $((0666 & ~$(umask))); }

# vetdd_inside_repo <root> <relative path>: true when the path has no control characters (paths
# travel one per line), no . or .. component, its last component is not a symbolic link, and its
# directory resolves under <root> (as given by pwd -P). A path whose directory does not exist opens
# nothing, so it passes; the caller reports the file missing.
vetdd_inside_repo() {
  local root="$1" rel="$2" parent dir
  case "$rel" in ''|/*|*$'\n'*|*$'\t'*|*[[:cntrl:]]*) return 1 ;; esac
  # By byte, without the display filter: C0, DEL, and the UTF-8 C1 controls.
  if printf '%s' "$rel" | LC_ALL=C grep -q -e "$(printf '[\001-\037\177]')" -e "$(printf '\302[\200-\237]')"; then
    return 1
  fi
  case "/$rel/" in */../*|*/./*) return 1 ;; esac
  [ ! -L "$root/$rel" ] || return 1
  parent="$(dirname -- "$root/$rel")"
  [ -e "$parent" ] || [ -L "$parent" ] || return 0
  dir="$(CDPATH='' cd -P -- "$parent" 2>/dev/null && pwd -P)" || return 1
  case "$dir/" in "$root"/*) return 0 ;; esac
  return 1
}

# VETDD_JS_TS_RE: the names of a JS or TS file (.js .jsx .mjs .cjs .ts .tsx .mts .cts, any ASCII letter
# case), the languages Stryker mutates: check-evidence rule 9a scans such an oracle file for a focused
# test, and rule 10c asks a slice whose final oracle has one for its mutation audit. One extended
# regular expression that grep -E and jq read alike (the letter case is spelled out, so neither needs a
# flag that folds case another way), defined here only. .vue and .svelte are not in it.
VETDD_JS_TS_RE='\.([cCmM]?[jJtT][sS]|[jJtT][sS][xX])$'

# vetdd_is_js_ts <path>: true when the path names a JS or TS file (VETDD_JS_TS_RE).
vetdd_is_js_ts() { printf '%s' "$1" | LC_ALL=C grep -Eq -- "$VETDD_JS_TS_RE"; }

# VETDD_STRYKER_RE: the names of a file StrykerJS mutates, any ASCII letter case: the JS and TS ones
# above and .vue .svelte .html .htm (getFormat in @stryker-mutator/instrumenter 10.0.0); Stryker stops
# the whole run on any other file named in --mutate (#74). mutate-ranges.sh prints only these.
VETDD_STRYKER_RE='\.([cCmM]?[jJtT][sS]|[jJtT][sS][xX]|[vV][uU][eE]|[sS][vV][eE][lL][tT][eE]|[hH][tT][mM][lL]?)$'

# vetdd_stryker_mutates <path>: true when the path names a file Stryker mutates (VETDD_STRYKER_RE).
vetdd_stryker_mutates() { printf '%s' "$1" | LC_ALL=C grep -Eq -- "$VETDD_STRYKER_RE"; }

# A slice abandoned in a swarm or an arena (a stall, a conflict, a lane that lost) keeps its evidence;
# the parent marks it with `worktree.sh abandon`, which writes .vetdd/evidence/<slice>/abandoned:
# {"cause": "stall"|"conflict"|"lost", "replaced_by": "<slice id>" (optional), "recorded_at": "<UTC Z>"}.
# vetdd_abandoned <root> <slice>: true when anything is at that name (a link or a malformed mark too),
# so a script that refuses an abandoned slice never runs on one.
vetdd_abandoned() { [ -e "$1/.vetdd/evidence/$2/abandoned" ] || [ -L "$1/.vetdd/evidence/$2/abandoned" ]; }

# VETDD_ABANDONED_JQ: over the mark slurped (jq -s) with --arg slice, "<cause>" or "<cause>, replaced by
# <id>" when it is exactly what worktree.sh abandon writes, else an error.
VETDD_ABANDONED_JQ='
  def sid: type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._-]*$");
  if length == 1 and (.[0] | type) == "object"
     and (.[0] | keys - ["cause", "replaced_by", "recorded_at"] | length) == 0
     and (.[0].cause == "stall" or .[0].cause == "conflict" or .[0].cause == "lost")
     and (.[0].recorded_at | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"))
     and ((.[0] | has("replaced_by") | not) or (.[0].replaced_by | sid and . != $slice))
  then .[0] | .cause + (if has("replaced_by") then ", replaced by " + .replaced_by else "" end)
  else error("not a mark") end'

# vetdd_drop_judge_env_keys <meta.json> <out>: <meta.json> with the judge's own settings that name a
# model maker (VETDD_DEVIN_*, VETDD_CODEX_*) left out of every env_keys list, written to <out>. A run
# recorded under them says nothing about the run by those names, and the judge's blind check refuses
# them; VETDD_JUDGE_* names none and stays. A file holding none of them is copied as it is (byte for
# byte), and one jq cannot read too (the checks after it judge it). The record itself is not changed.
VETDD_JUDGE_ENV_RE='^VETDD_(DEVIN|CODEX)_'
vetdd_drop_judge_env_keys() {
  if jq -e --arg re "$VETDD_JUDGE_ENV_RE" '[.. | objects | .env_keys? | arrays | .[] | strings | select(test($re))] | length > 0' \
      "$1" > /dev/null 2>&1; then
    jq --arg re "$VETDD_JUDGE_ENV_RE" '(.. | objects | select(.env_keys? | type == "array") | .env_keys) |= map(select(type != "string" or (test($re) | not)))' \
      "$1" > "$2"
  else
    cp -- "$1" "$2"
  fi
}

# vetdd_judge_providers_now <scripts dir>: the providers judge.sh would read now, as models.sh
# --providers prints them (unset: openai), only cognition, openai, or cognition,openai; exits 2 with
# models.sh's message when VETDD_JUDGE_PROVIDERS is invalid. A layout calls it before it builds
# anything and puts the value in front of the judge.sh command it prints, so that command, run later
# in another shell, sends to the same providers (never back to the unset default).
vetdd_judge_providers_now() {
  local v
  v="$("$1/models.sh" --providers)" || return 2
  case "$v" in cognition|openai|cognition,openai) printf '%s\n' "$v" ;; *) return 2 ;; esac
}

# vetdd_judge_choices <scripts dir> <program name>: after a printed judge.sh command, name how the
# providers SKILL.md Q4 authorized reach it: judge.sh sends only to those in VETDD_JUDGE_PROVIDERS
# (unset: openai, so codex judges and Devin is never started). The line shows the value judge.sh
# would read now and the three forms to run.
vetdd_judge_choices() {
  local now
  now="$("$1/models.sh" --providers 2>/dev/null)" || now="invalid"
  [ -n "${VETDD_JUDGE_PROVIDERS+set}" ] || now="$now (unset)"
  printf '%s: judge.sh sends only to the providers Q4 authorized, read from VETDD_JUDGE_PROVIDERS (now: %s): run it with VETDD_JUDGE_PROVIDERS=cognition,openai for Devin with codex as the fallback, cognition for Devin only, or openai (as unset) for codex only\n' "$2" "$now"
}
