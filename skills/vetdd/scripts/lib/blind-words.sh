# Blinding word lists and matchers shared by check-blind.sh and sanitize-candidates.sh.
# bash 3.2 compatible; the matchers are POSIX awk. Word files hold one lower-case word per line.

# modes/eval.md rule 1: words that reveal an evaluation to a candidate.
VETDD_FORBIDDEN_WORDS="eval test judge experiment rubric score compare benchmark candidate arena variant baseline"
# Model and vendor names; a word ending in "-" is a prefix, redacted with the whole name after it
# (gpt-6.2-sol). swe- names Cognition's SWE models (the default judge, swe-2-1-high, since 2026-12-07),
# so no part of the name (-1-high) is left to tell the version or the setting. swe- matches only
# in a model id's shape (swe_id below, dotted too: SWE-2.1; before a file extension or a suffix too:
# swe-2-1-high.log, swe-2-1-high_report.md, swe-1.5-preview; and swe-grep): SWE-bench, a product
# name, and SWE-1234, SWE-42, or SWE-42-fix-login, issue keys, are left as written.
# VETDD_REDACT_WORDS are the ones sanitize-candidates.sh redacts. VETDD_MAKER_WORDS (devin, cognition,
# windsurf: the default judge's tool and maker, as codex and openai name the fallback's) are not
# redacted, since they are also a name, a word, or a file name a product uses (cognition.ts):
# check-blind.sh refuses them, and a product that uses one passes it with --allow-words <glob>:<word>.
VETDD_REDACT_WORDS="claude opus sonnet haiku fable codex gpt- grok anthropic openai swe-"
VETDD_MAKER_WORDS="devin cognition windsurf"
VETDD_MODEL_WORDS="$VETDD_REDACT_WORDS $VETDD_MAKER_WORDS"
# Words that reveal a candidate's origin or the expected outcome to the judge (principle 6).
# The judge knows it is judging, so the evaluation words above are not hidden from it.
VETDD_ORIGIN_WORDS="variant baseline winner"
# The origin words a final verdict (one delivered change, check-blind.sh --final) still checks:
# product code says variant and baseline (a button variant, a CSS baseline), but "winner" can steer
# the judge, so a product that uses it passes it with --allow-words <glob>:winner.
VETDD_FINAL_ORIGIN_WORDS="winner"

# vetdd_word_file <file> <word>...: write the words, lower-cased, longest first (so a longer word
# that contains a shorter one is redacted whole).
# Byte-wise (LC_ALL=C), as the matchers read the file: under a UTF-8 locale the macOS awk stops at an
# invalid UTF-8 byte and drops every word after it, and its tolower would fold É, which the
# matchers' tolower leaves, so the word would never match (#50).
vetdd_word_file() (
  export LC_ALL=C
  f="$1"; shift
  printf '%s\n' "$@" | awk '{ gsub(/^[ \t]+|[ \t\r]+$/, ""); if ($0 != "" && $0 !~ /^#/) print length($0) "\t" tolower($0) }' \
    | sort -rn -k1,1 | cut -f2- | awk '!seen[$0]++' > "$f"
)

# VETDD_AWK_LEAD: the awk function lead(s, p), shared by both matchers: 1 when the text before
# position p of s (lower-cased) ends at a word boundary. That is the line start, a character that
# is not a letter or digit, or the end of an escape that a transcript or a log puts before a word:
# \n \r \t (a backslash and the letter), \uXXXX (four hex digits), or an ANSI color code (a raw
# ESC, or the text \033 \x1b \e \u001b, then "[", digits and ";", and "m"). So
# {"text":"ok\n/Users/..."} and "\u001b[2m/Users/..." both have a boundary before "/Users".
# The matchers skip lead() for a word that starts with "/" or "\/" (an absolute path): a path
# may follow a URL prefix (/@fs/Users/..., file://localhost/Users/...), and a false hit there only
# redacts or refuses more.
# Plain POSIX awk: fixed-length substrings, no {n} intervals.
VETDD_AWK_LEAD='
    # swe_id(s, p): 1 when the name that starts at p of s (lower-cased) is a SWE model id. The name
    # runs to a character that is no letter, digit, "_", ".", or "-"; a trailing "." ends a sentence.
    # A model id is swe-grep (a name with no version), or swe- and a version (one or two digits, more
    # "-" or "." and one or two digits: swe-1, swe-1.5, swe-2-1) followed by:
    #   nothing, or a file extension (swe-2.1, swe-2-1.log);
    #   a setting, and then anything (swe-2-1-high, swe-2-1-high-fast, swe-2-1-high_report.md);
    #   with a version of two parts or more, "_" or "-" and anything (swe-1.5-preview, swe-2.1-codex).
    # A version of one number is a model only as SWE-1 or SWE-2, the ones Cognition has released
    # (swe-1, swe-1-lite, swe-2-high); any other (SWE-7, SWE-42-high-priority, SWE-3-high) is an
    # issue key. SWE-bench and issue keys (a number of three digits or more, SWE-1234; one number and
    # words, SWE-42-fix-login) are no model id.
    function swe_id(s, p,   n, t, r, v) {
      n = p
      while (substr(s, n, 1) ~ /[a-z0-9_.-]/) n++
      t = substr(s, p, n - p)
      sub(/[.]+$/, "", t)
      if (t ~ /^swe-grep([._-]|$)/) return 1
      if (!match(t, /^swe-[0-9][0-9]?([.-][0-9][0-9]?)*/)) return 0
      v = substr(t, 5, RLENGTH - 4); r = substr(t, RLENGTH + 1)
      if (r ~ /^[0-9]/) return 0
      if (v !~ /[.-]/ && v != "1" && v != "2") return 0
      if (r == "" || r ~ /^[.][a-z][a-z0-9]*([.][a-z0-9]+)*$/) return 1
      if (r ~ /^-(lite|mini|low|medium|high|xhigh|max|fast)([._-]|$)/) return 1
      return (v ~ /[.-]/ && r ~ /^[_-]/)
    }
  function lead(s, p,   b, q) {
    if (p <= 1) return 1
    b = substr(s, p - 1, 1)
    if (b !~ /[[:alnum:]]/) return 1
    if (b ~ /[nrt]/ && p > 2 && substr(s, p - 2, 1) == "\\") return 1
    if (p > 6 && substr(s, p - 6, 2) == "\\u" \
        && substr(s, p - 4, 4) ~ /^[0-9a-f][0-9a-f][0-9a-f][0-9a-f]$/) return 1
    if (b != "m") return 0
    q = p - 2
    while (q > 0 && substr(s, q, 1) ~ /[0-9;]/) q--
    if (q < 1 || substr(s, q, 1) != "[") return 0
    q--
    if (q >= 1 && substr(s, q, 1) == "\033") return 1
    if (q >= 2 && substr(s, q - 1, 2) == "\\e") return 1
    if (q >= 4 && (substr(s, q - 3, 4) == "\\033" || substr(s, q - 3, 4) == "\\x1b")) return 1
    return (q >= 6 && substr(s, q - 5, 6) == "\\u001b")
  }'

# vetdd_find_words <word-file> <label> <tag>: read text on stdin; print "<label>:<tag or line>: <word>"
# for each word found on a line. Whole-word: a boundary before the word (lead() above: no letter or
# digit, unless it ends an escape), no letter after it (a plural "s" is allowed). A prefix word
# ("gpt-") needs only the leading boundary. Byte-wise (LC_ALL=C): the words are ASCII, and an
# invalid UTF-8 byte must not make awk drop the line.
vetdd_find_words() {
  LC_ALL=C awk -v label="$2" -v tag="$3" "$VETDD_AWK_LEAD"'
    function hit(s, w,   p, off, a, n) {
      off = 0
      while ((p = index(substr(s, off + 1), w)) > 0) {
        p += off; n = p + length(w)
        if (w == "swe-" && !swe_id(s, p)) { off = p; continue }
        if (w ~ /-$/) a = ""
        else { a = substr(s, n, 1); if (a == "s") a = substr(s, n + 1, 1) }
        if ((w ~ /^(\/|\\\/)/ || lead(s, p)) && a !~ /[[:alpha:]]/) return 1
        off = p
      }
      return 0
    }
    FNR == NR { W[++nw] = $0; next }
    { s = tolower($0); for (i = 1; i <= nw; i++) if (hit(s, W[i])) print label ":" (tag != "" ? tag : FNR) ": " W[i] }
  ' "$1" -
}

# vetdd_redact <word-file> <file>: print <file> with every case-insensitive, whole-word occurrence
# of each word replaced by [redacted], using the same boundaries as vetdd_find_words (a plural "s"
# is redacted with its word); a prefix word ("gpt-") also takes the version that follows it. Text
# already inside "[redacted]" is never matched again.
# Byte-wise (LC_ALL=C), like vetdd_find_words.
# Exit 0 when something changed, 3 when nothing did, anything else on error.
vetdd_redact() {
  LC_ALL=C awk "$VETDD_AWK_LEAD"'
    # One segment that holds no "[redacted]"; its edges count as boundaries. The escape before a
    # word stays (ok\n[redacted]).
    function seg(s, w,   low, out, p, m, n, a, ok, off, done) {
      out = ""; low = tolower(s); off = 0; done = 0
      while ((p = index(substr(low, off + 1), w)) > 0) {
        p += off; m = p + length(w); n = m
        ok = (w ~ /^(\/|\\\/)/ || lead(low, p))
        if (w ~ /-$/) {
          if (w == "swe-" && !swe_id(low, p)) ok = 0
          if (ok) {
            while (substr(s, n, 1) ~ /[A-Za-z0-9_.-]/) n++
            while (n > m && substr(s, n - 1, 1) == ".") n--
          }
        } else {
          a = substr(low, m, 1)
          if (a == "s" && substr(low, m + 1, 1) !~ /[[:alpha:]]/) { n = m + 1; a = substr(low, n, 1) }
          ok = ok && a !~ /[[:alpha:]]/
        }
        if (ok) {
          out = out substr(s, done + 1, p - 1 - done) "[redacted]"; changed = 1
          done = n - 1; off = n - 1
        } else off = p
      }
      return out substr(s, done + 1)
    }
    function redact(s,   i, out, rest, q) {
      for (i = 1; i <= nw; i++) {
        out = ""; rest = s
        while ((q = index(rest, "[redacted]")) > 0) {
          out = out seg(substr(rest, 1, q - 1), W[i]) "[redacted]"
          rest = substr(rest, q + 10)
        }
        s = out seg(rest, W[i])
      }
      return s
    }
    FNR == NR { W[++nw] = $0; next }
    { print redact($0) }
    END { exit changed ? 0 : 3 }
  ' "$1" "$2"
}

# vetdd_word_lines <file>: print the words of a word file (--extra-words, blind-words.txt) one per
# line, as check-blind.sh and judge.sh read them: every CR and the blanks around a word dropped,
# blank lines and "#" comments left out.
# Byte-wise (LC_ALL=C), so an invalid UTF-8 byte does not make sed drop the file. Exit non-zero
# when the file cannot be read.
vetdd_word_lines() (
  set -o pipefail
  export LC_ALL=C
  tr -d '\r' < "$1" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | awk '$0 != "" && $0 !~ /^#/'
)

# vetdd_allow_words_error <value> [<extra word>...]: check one --allow-words value,
# <glob>:<word>[,<word>]... (split at the last ":"): no control character or new line, a glob, at
# least one word, no empty word (a leading, trailing, or doubled comma), each word letters, digits,
# and . _ - only and one of the lists here (or an extra word). Print why it is wrong and return 1,
# or return 0. check-blind.sh, judge-layout.sh, arena-layout.sh, judge.sh, and
# sanitize-candidates.sh all call it, so a typo is a usage error before anything is written.
vetdd_allow_words_error() {
  local v="$1" glob list w lw known x ok
  shift
  # A control character, a new line above all, is refused first: read and grep below see one line,
  # check-blind.sh would take every line's words.
  # The value is not echoed: a new line in it would split the message and could fake a line.
  case "$v" in *[[:cntrl:]]*) printf "%s\n" "--allow-words has a control character or a new line"; return 1 ;; esac
  case "$v" in *:*) ;; *) printf "%s\n" "--allow-words '$v' has no ':<word>' (<glob>:<word>[,<word>]...)"; return 1 ;; esac
  glob="${v%:*}"; list="${v##*:}"
  [ -n "$glob" ] || { printf "%s\n" "--allow-words '$v' has no glob before ':'"; return 1; }
  [ -n "$(printf '%s' "$list" | tr -d ',')" ] || { printf "%s\n" "--allow-words '$v' has no word after ':'"; return 1; }
  case ",$list," in *,,*) printf "%s\n" "--allow-words '$v' has an empty word (a leading, trailing, or doubled comma)"; return 1 ;; esac
  known=" $(printf '%s ' $VETDD_ORIGIN_WORDS $VETDD_MODEL_WORDS $VETDD_FORBIDDEN_WORDS | tr 'A-Z' 'a-z') "
  local words=()
  IFS=, read -r -a words <<EOF_W
$list
EOF_W
  for w in ${words[@]+"${words[@]}"}; do
    printf '%s' "$w" | grep -Eq '^[A-Za-z0-9._-]+$' || { printf "%s\n" "--allow-words '$v': '$w' is not a word (letters, digits, . _ -)"; return 1; }
    lw="$(printf '%s' "$w" | tr 'A-Z' 'a-z')"
    # An extra word is matched whole: one with a space inside ("my feature") makes neither half known.
    ok=0
    case "$known" in *" $lw "*) ok=1 ;; esac
    for x in "$@"; do
      [ "$ok" -eq 0 ] || break
      # LC_ALL=C: under a UTF-8 locale the macOS tr stops at an invalid UTF-8 byte (#50).
      [ "$(printf '%s' "$x" | LC_ALL=C tr 'A-Z' 'a-z')" != "$lw" ] || ok=1
    done
    [ "$ok" -eq 1 ] || { printf "%s\n" "--allow-words '$v': '$w' is not a checked word"; return 1; }
  done
  return 0
}
