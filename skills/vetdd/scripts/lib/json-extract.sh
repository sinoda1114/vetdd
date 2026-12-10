# vetdd_last_json_object <file>: print the reply in <file> and return 0 only when the whole of it, the
# whitespace around it aside, is one JSON object: the output contract of the Devin judge
# (references/judge-prompt.md: the final message is the JSON object alone, no Markdown fence, no text
# before or after it). Anything else (prose or a fence around the object, a second value after it, a
# list, a broken or cut-off object, a corrected verdict written after a provisional one) is no answer:
# return 1, and the judge falls back or stops. Nothing is searched for inside the text: a reply that
# does not keep the contract is never read for a verdict, so no guess about what the model meant can
# pick a wrong one. Sourced by judge.sh for the Devin judge, which has no structured-output option.
#
# One repair is made, and only when the whole text then parses as one object: \' (an escape JSON does
# not have; swe-2-1-high wrote it inside strings, measured 2026-12-09) is read as a plain quote. It
# changes what a string holds, never where one starts or ends (outside a string a backslash is no JSON
# either way); an escaped backslash before a quote (\\') is left alone. The object is printed as it
# parsed, with that repair, so the output is valid JSON. Input past 1 MiB is no answer (one byte past
# the cap is read at most, so a huge output is never held in memory).
vetdd_last_json_object() {
  perl -MJSON::PP -e '
    my $max = 1 << 20; my $s = "";
    while (length($s) <= $max) { my $r = read(STDIN, $s, $max + 1 - length($s), length($s)); last unless $r }
    exit 1 if length($s) > $max;
    # JSON whitespace only (space, tab, newline, carriage return), as RFC 8259 has it.
    $s =~ s/\A[ \t\n\r]+//; $s =~ s/[ \t\n\r]+\z//;
    exit 1 unless substr($s, 0, 1) eq "{" && substr($s, -1) eq "}";
    my $json = JSON::PP->new;
    my $v = eval { $json->decode($s) };
    if (!defined $v && index($s, "\\\x27") >= 0) {
      (my $fx = $s) =~ s/(?<!\\)((?:\\\\)*)\\\x27/$1\x27/g;
      $v = eval { $json->decode($fx) };
      $s = $fx if defined $v;
    }
    exit 1 unless ref $v eq "HASH";
    print $s, "\n";' < "$1"
}
