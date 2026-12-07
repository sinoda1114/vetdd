# vetdd_last_json_object <file>: print the last top-level JSON object in <file>, a model's free-text
# reply (prose, a Markdown fence, progress lines around the object), and return 0; return 1 when no
# object parses. Sourced by judge.sh for the Devin judge, which has no structured-output option.
#
# The scan is byte-wise (LC_ALL=C) and goes once along the text. At each "{" or "[" it walks to the
# bracket that closes it (either kind counts; brackets inside JSON strings, with backslash escapes, do
# not) and goes on after that span, so nothing nested in a span (an object in an array of diagnostics,
# an object inside the verdict) is ever a candidate; a span that starts with "{" is one. A bracket
# that never closes (prose such as "a stray {") is passed over and the scan goes on from the next
# byte. Candidates are tried from the last one back, and the first that jq reads as an object is
# printed verbatim. Spans are separated by the byte 0x1e (record separator), which valid JSON never
# holds raw.
vetdd_last_json_object() {
  local spans c
  spans="$(LC_ALL=C awk '
    { s = s $0 "\n" }
    END {
      n = length(s); i = 1; cnt = 0
      while (i <= n) {
        c = substr(s, i, 1)
        if (c != "{" && c != "[") { i++; continue }
        depth = 0; ins = 0; esc = 0; fin = 0
        for (j = i; j <= n; j++) {
          ch = substr(s, j, 1)
          if (ins) {
            if (esc) esc = 0
            else if (ch == "\\") esc = 1
            else if (ch == "\"") ins = 0
            continue
          }
          if (ch == "\"") ins = 1
          else if (ch == "{" || ch == "[") depth++
          else if (ch == "}" || ch == "]") { depth--; if (depth == 0) { fin = j; break } }
        }
        if (fin) { if (c == "{") obj[++cnt] = substr(s, i, fin - i + 1); i = fin + 1 } else i++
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
