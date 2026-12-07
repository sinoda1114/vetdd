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
# later, inside it. The last candidate wins and is printed verbatim. Input past 1 MiB is cut to its
# last 1 MiB (the verdict is the reply's end), and after 500 brackets that never close the scan stops,
# so a hostile output cannot make it run for long.
vetdd_last_json_object() {
  perl -MJSON::PP -e '
    local $/; my $s = <STDIN>; $s = "" unless defined $s; my $max = 1 << 20;
    $s = substr($s, -$max) if length($s) > $max;
    my ($n, $i, $best, $open) = (length $s, 0, undef, 0);
    my $json = JSON::PP->new;
    while ($i < $n) {
      my $c = substr($s, $i, 1);
      if ($c ne "{" && $c ne "[") { $i++; next }
      my ($d, $ins, $esc, $j) = (0, 0, 0, -1);
      for (my $k = $i; $k < $n; $k++) {
        my $ch = substr($s, $k, 1);
        if ($ins) {
          if ($esc) { $esc = 0 } elsif ($ch eq "\\") { $esc = 1 } elsif ($ch eq "\"") { $ins = 0 }
          next;
        }
        if ($ch eq "\"") { $ins = 1 }
        elsif ($ch eq "{" || $ch eq "[") { $d++ }
        elsif ($ch eq "}" || $ch eq "]") { $d--; if ($d == 0) { $j = $k; last } }
      }
      if ($j < 0) { last if ++$open >= 500; $i++; next }
      my $span = substr($s, $i, $j - $i + 1);
      my $v = eval { $json->decode($span) };
      if (defined $v) { $best = $span if ref $v eq "HASH"; $i = $j + 1; next }
      $i++;
    }
    defined $best or exit 1;
    print $best, "\n";' < "$1"
}
