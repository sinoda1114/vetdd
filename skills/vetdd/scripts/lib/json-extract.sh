# vetdd_last_json_object <file>: print the last top-level JSON object in <file>, a model's free-text
# reply (prose, a Markdown fence, progress lines around the object), and return 0; return 1 when no
# object parses. Sourced by judge.sh for the Devin judge, which has no structured-output option.
#
# The scan is byte-wise (LC_ALL=C). From each "{" it walks to the brace that closes it, skipping braces
# inside JSON strings (with backslash escapes), and takes that span as one candidate; the scan goes on
# after the span, so an object nested in a candidate is never a candidate itself. A "{" that never
# closes (prose such as "a stray {") is dropped and the scan restarts one byte after it. Candidates are
# tried from the last one back, and the first that jq reads as an object is printed verbatim.
# Spans are separated by the byte 0x1e (record separator), which valid JSON never holds raw.
vetdd_last_json_object() {
  local spans c
  spans="$(LC_ALL=C awk '
    { s = s $0 "\n" }
    END {
      n = length(s); pos = 1; cnt = 0
      while (pos <= n) {
        st = index(substr(s, pos), "{"); if (!st) break
        st = pos + st - 1
        depth = 0; ins = 0; esc = 0; fin = 0
        for (i = st; i <= n; i++) {
          c = substr(s, i, 1)
          if (ins) {
            if (esc) esc = 0
            else if (c == "\\") esc = 1
            else if (c == "\"") ins = 0
            continue
          }
          if (c == "\"") ins = 1
          else if (c == "{") depth++
          else if (c == "}") { depth--; if (depth == 0) { fin = i; break } }
        }
        if (fin) { obj[++cnt] = substr(s, st, fin - st + 1); pos = fin + 1 } else pos = st + 1
      }
      for (k = cnt; k >= 1; k--) printf "%s\036", obj[k]
    }' "$1")" || return 1
  while IFS= read -r -d $'\036' c; do
    if printf '%s' "$c" | jq -e 'type == "object"' >/dev/null 2>&1; then
      printf '%s\n' "$c"
      return 0
    fi
  done <<< "$spans"
  return 1
}
