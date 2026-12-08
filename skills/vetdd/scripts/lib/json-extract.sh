# vetdd_last_json_object <file>: print the last top-level JSON object in <file>, a model's free-text
# reply (prose, a Markdown fence, progress lines around the object), and return 0; return 1 when no
# object parses. Sourced by judge.sh for the Devin judge, which has no structured-output option.
#
# One pass along the text (perl, JSON::PP from perl's core). At each "{" or "[" it finds the bracket
# that closes it (either kind counts; brackets inside JSON strings, with backslash escapes, do not) and
# decodes that span. A span that is valid JSON is consumed whole, so nothing nested in it (an object in
# an array of diagnostics, an object inside the verdict) is ever a candidate; a valid object is a
# candidate. A span that is not valid JSON (prose such as `[progress: ... ]` or `Scores ["c1 is 2]`,
# whose unpaired quote would shift the string tracking) is not consumed: the scan goes on one byte
# later, inside it. The last candidate wins and is printed verbatim; with VETDD_JSON_KEYS (names
# separated by spaces) set, the last candidate holding all those keys wins over a later one that does
# not (a quoted "{}" after the verdict). Input past 1 MiB yields no
# object (return 1: the judge falls back): a cut would lose where an array opened, and its elements
# would read as top-level objects. The work is bounded, so a hostile output (closed but
# invalid nested brackets make every start scan to the end) cannot make it run for long: past 20
# million bytes walked, 8 MiB decoded, or 500 brackets that never close, it gives up and returns 1
# (no object: the judge falls back), never an object found before the end.
vetdd_last_json_object() {
  perl -MJSON::PP -e '
    my $max = 1 << 20; my $s = "";
    # At most one byte past the cap is read, so a huge output is never held in memory.
    while (length($s) <= $max) { my $r = read(STDIN, $s, $max + 1 - length($s), length($s)); last unless $r }
    exit 1 if length($s) > $max;
    my ($n, $i, $best, $open, $walked, $decoded) = (length $s, 0, undef, 0, 0, 0);
    my $json = JSON::PP->new; my @keys = split " ", ($ENV{VETDD_JSON_KEYS} // ""); my $keyed;
    while ($i < $n) {
      my $c = substr($s, $i, 1);
      if ($c ne "{" && $c ne "[") { $i++; next }
      my ($d, $ins, $esc, $j) = (0, 0, 0, -1);
      for (my $k = $i; $k < $n; $k++) {
        exit 1 if ++$walked > 20_000_000;
        my $ch = substr($s, $k, 1);
        if ($ins) {
          if ($esc) { $esc = 0 } elsif ($ch eq "\\") { $esc = 1 } elsif ($ch eq "\"") { $ins = 0 }
          next;
        }
        if ($ch eq "\"") { $ins = 1 }
        elsif ($ch eq "{" || $ch eq "[") { $d++ }
        elsif ($ch eq "}" || $ch eq "]") { $d--; if ($d == 0) { $j = $k; last } }
      }
      if ($j < 0) { exit 1 if ++$open >= 500; $i++; next }
      my $span = substr($s, $i, $j - $i + 1);
      $decoded += length $span; exit 1 if $decoded > 8 * (1 << 20);
      my $v = eval { $json->decode($span) };
      if (defined $v) {
        if (ref $v eq "HASH") { $best = $span; $keyed = $span if !grep { !exists $v->{$_} } @keys }
        $i = $j + 1; next }
      $i++;
    }
    # With keys given, only an object that has them all is the answer: in a broken verdict, a
    # nested object (conditions_check) still parses, and it is no verdict.
    if (@keys) { defined $keyed or exit 1; $best = $keyed }
    defined $best or exit 1;
    print $best, "\n";' < "$1"
}
