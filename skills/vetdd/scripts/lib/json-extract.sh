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
# not (a quoted "{}" after the verdict); the keys only rank, so the last object is still the answer when
# none has them all. An object inside a "{" span that does not parse (a verdict with a stray comma) is
# part of that broken object and no candidate, unless it has all the keys and the broken span is prose
# (it does not open with a quoted key, as "{so: ...}"). After the keyed object, a JSON-like list
# (closed and valid, closed with a trailing comma, or cut off) with an object that parses and names a
# key or a field (VETDD_JSON_FIELDS) is a correction written as a list: return 1, never the verdict
# before it. Nothing after a "{" that
# opens a key ("{" then a quoted key and ":") but never closes is a candidate (it is inside it). Input past 1 MiB yields no
# object (return 1: the judge falls back): a cut would lose where an array opened, and its elements
# would read as top-level objects. The work is bounded, so a hostile output (closed but
# invalid nested brackets make every start scan to the end) cannot make it run for long: past 20
# million bytes walked, 8 MiB decoded, or 500 brackets that never close, it gives up and returns 1
# (no object: the judge falls back), never an object found before the end. A "[" with a comma right
# after it ([, {...}], a list missing its first element), or with a bare word that is not JSON, a comma,
# and an object or a list after it ([NaN, {...}]), also returns 1: the reply is broken.
vetdd_last_json_object() {
  perl -MJSON::PP -e '
    my $max = 1 << 20; my $s = "";
    # At most one byte past the cap is read, so a huge output is never held in memory.
    while (length($s) <= $max) { my $r = read(STDIN, $s, $max + 1 - length($s), length($s)); last unless $r }
    exit 1 if length($s) > $max;
    my ($n, $i, $best, $open, $walked, $decoded) = (length $s, 0, undef, 0, 0, 0);
    my $json = JSON::PP->new; my @keys = split " ", ($ENV{VETDD_JSON_KEYS} // ""); my $keyed;
    # @fields (VETDD_JSON_FIELDS): the other fields of a reply (winner, confidence ...). An object after the
    # keyed one that has one of them, or a key, is a correction: the answer, never the verdict before it.
    my @fields = split " ", ($ENV{VETDD_JSON_FIELDS} // ""); my @named = (@keys, @fields);
    # $broken: where the last "{" span that did not parse ends. An object inside it (conditions_check
    # in a verdict with a stray comma) is part of that broken object, not a reply of its own.
    my $broken = -1;
    # $partial: the last object after the last keyed one that has some of the keys but not all (a
    # corrected verdict missing labels): it is the answer, for the schema check to refuse, never the
    # provisional verdict before it.
    my $partial;
    # $badlate: a "{" span after the last keyed object that does not parse or never closes but names
    # a key (a corrected verdict with a trailing comma, or cut off): the provisional verdict before it
    # is no answer.
    my $badlate = 0;
    # $inarr: where a JSON-like array that never closes starts (past the end: none); $arrend: where
    # the last JSON-like array that closes but does not parse ends. An object inside either is one of
    # its elements, never a reply of its own. JSON-like: as $jsonlike below (an element, or one cut
    # off right after it). Prose is not: "[reading files", "[3 files]", or a quote that
    # never closes where it should ("Scores ["c1 is 2]" runs on into the next line). A first element
    # that is an object closes like one but need not parse ([{"a":1,}, {...}]): its braces decide.
    my $inarr = $n + 1; my $arrend = -1;
    # $latearr: where the last JSON-like array at the top after the keyed object that closes but does
    # not parse ends ([{"winner":"c2"},], a trailing comma). An object that parses inside it and names
    # a key or a field is a corrected verdict written as an element: no answer, never the verdict
    # before it, as in an array that never closes. An element that does not parse (a broken
    # diagnostic) leaves the verdict the answer.
    my $latearr = -1;
    # $arrnames->(value): whether an array that parses holds, as an element or an element of an inner
    # array, an object with a key or a field (a corrected verdict written as a list).
    my $arrnames; $arrnames = sub {
      for my $e (@{$_[0]}) {
        return 1 if ref $e eq "HASH" && grep { exists $e->{$_} } @named;
        return 1 if ref $e eq "ARRAY" && $arrnames->($e);
      }
      return 0 };
    # $inobj: where a JSON-like object that never closes starts (past the end: none): "{", a quoted
    # key, and ":". Everything after it is inside it (a verdict nested in a result object cut off
    # before its closing brace), never a reply of its own. Prose ("{progress", "{x}") is not.
    my $inobj = $n + 1;
    # $ws->(position): where the whitespace that starts there ends. It is walked whole, never through
    # a window, so a long run of spaces cannot hide what follows it (counted as walked).
    my $ws = sub {
      my ($p) = @_; return $p if $p >= $n;
      pos($s) = $p; $s =~ /\G\s*/g; my $k = pos($s) // $p;
      $walked += $k - $p; exit 1 if $walked > 20_000_000;
      return $k };
    # $objlike: whether a JSON-like object starts at a position ("{", a quoted key, and ":"). A key
    # longer than its window cannot be told: it counts as one (nothing after it is taken).
    my $objlike = sub {
      my $k = $ws->($_[0] + 1);
      return 0 unless substr($s, $k, 1) eq "\"";
      my $win = substr($s, $k, 4096);
      return 1 if $win !~ /^"(?:[^"\\]|\\.)*"/ && $k + length($win) < $n && length($win) == 4096;
      return 0 unless $win =~ /^("(?:[^"\\]|\\.)*")/;
      my $after = $ws->($k + length $1);
      return substr($s, $after, 1) eq ":" };
    # $jbroken: where the last JSON-like "{" span that did not parse ends (a result object with a
    # trailing comma). Nothing inside it is a candidate, an object with all the keys included: only
    # a "{" span of prose ("{so: ...}") lets one through.
    my $jbroken = -1;
    # $nameskey->(text): whether a quoted key in the text (a quoted string, then ":") is a key or a
    # field. Each key is decoded as a JSON string first, so one written with escapes (w, then an
    # escaped i, then nner) still names winner; one that does not decode is compared as written.
    my $keyjson = JSON::PP->new->allow_nonref;
    # $nameskey <text> [<words>...]: whether <text> holds a quoted key ("<word>":) that is one of
    # <words> (default: the keys and the fields).
    my $nameskey = sub {
      my ($t, @w) = @_; @w = @named unless @w; my $seen = 0;
      while ($t =~ /"((?:[^"\\]|\\.)*)"\s*:/g) {
        exit 1 if ++$seen > 100_000;
        my $raw = $1; my $k = eval { $keyjson->decode("\"$raw\"") }; $k = $raw unless defined $k;
        return 1 if grep { $k eq $_ } @w;
      }
      return 0 };
    my $objend = sub {
      my ($q) = @_; my ($d, $ins, $esc) = (0, 0, 0); my $lim = $q + (1 << 18); $lim = $n if $lim > $n;
      for (my $k = $q; $k < $lim; $k++) {
        exit 1 if ++$walked > 20_000_000;
        my $ch = substr($s, $k, 1);
        if ($ins) { if ($esc) { $esc = 0 } elsif ($ch eq "\\") { $esc = 1 } elsif ($ch eq "\"") { $ins = 0 } next }
        if ($ch eq "\"") { $ins = 1 } elsif ($ch eq "{" || $ch eq "[") { $d++ }
        elsif ($ch eq "}" || $ch eq "]") { $d--; return $k + 1 if $d == 0 }
      }
      # Past the window with text left: whether it closes is not known (-2), not "never closes".
      return $lim < $n ? -2 : -1 };
    # $jsonlike->(position, closed): whether the "[" there opens a JSON-like array. Its first element
    # must read as JSON: an object or an array by its brackets (it need not parse: [[1,2,], {...}]),
    # anything else by decoding. A closed one: a comma, the closing bracket, or the start of another
    # value (a missing comma) follows it. One that never closes (cut off): every element after it, up
    # to the end or up to one that is an object or an array, reads as JSON after a comma, so prose
    # that runs on ("[1, 2 and 3 of the rubric", "["a.js" "b.js"") is no array.
    my $valstart = qr/[\[{"0-9-]|(?:true|false|null)\b/;
    my $jsonlike = sub {
      my ($p, $closed) = @_;
      # Whitespace is skipped whole ($ws), never read through a window, so a long run of spaces after
      # a bracket or an element cannot make an array read as prose.
      my $k = $ws->($p + 1);
      return 0 unless substr($s, $k, 6) =~ /^(?:[\[{"0-9-]|true\b|false\b|null\b)/;
      my $q;
      if (substr($s, $k, 1) eq "{"
          || (substr($s, $k, 1) eq "[" && substr($s, $ws->($k + 1), 6) =~ /^(?:[\[{"0-9\]-]|true\b|false\b|null\b)/)) {
        $q = $objend->($k);
        # A first element longer than the window: whether this is an array cannot be told, and an
        # object after it could be one of its elements, so no object is taken (the judge falls back).
        exit 1 if $q == -2;
        return 0 if $q < 0;
      } else {
        my $win = substr($s, $k, 1 << 18);
        $decoded += length $win; exit 1 if $decoded > 8 * (1 << 20);
        my ($v, $used) = eval { JSON::PP->new->allow_nonref->decode_prefix($win) };
        # A value cut off by the window (a string longer than it): as above, no object is taken.
        exit 1 if !defined $used && $k + length($win) < $n && $@ =~ /unexpected end/;
        return 0 unless defined $used;
        $q = $k + $used;
      }
      if ($closed) {
        my $t = $ws->($q);
        return $t >= $n || substr($s, $t, 6) =~ /^(?:[,\]]|$valstart)/ }
      for (1 .. 64) {
        my $t = $ws->($q);
        return 1 if $t >= $n;
        # An object or an array right after an element (a missing comma) is one of its elements, as
        # in a closed array; a quoted word after one ("a.js" "b.js") stays prose.
        return 1 if substr($s, $t, 1) =~ /[\[{]/;
        return 0 unless substr($s, $t, 1) eq ",";
        $q = $ws->($t + 1);
        return 1 if $q >= $n || substr($s, $q, 1) =~ /[\[{]/;
        my $win = substr($s, $q, 1 << 16);
        $decoded += length $win; exit 1 if $decoded > 8 * (1 << 20);
        my ($v, $used) = eval { JSON::PP->new->allow_nonref->decode_prefix($win) };
        exit 1 if !defined $used && $q + length($win) < $n && $@ =~ /unexpected end/;
        return 0 unless defined $used;
        $q += $used;
      }
      return 1 };
    while ($i < $n) {
      my $c = substr($s, $i, 1);
      if ($c ne "{" && $c ne "[") { $i++; next }
      # A "[" with a comma right after it (whitespace between aside) is a list whose first element is
      # missing ([, {...}]): the reply is broken, so it has no answer, never an object inside it.
      exit 1 if $c eq "[" && substr($s, $ws->($i + 1), 1) eq ",";
      # The same for a "[" whose first element is a bare word that is not JSON (NaN, undefined), then a
      # comma and an object or a list ([NaN, {...}]): a broken list, never prose with a verdict in it.
      if ($c eq "[") {
        pos($s) = $i + 1;
        if ($s =~ /\G\s*([^\s,\[\]{}"]+)\s*,\s*[\[{]/g) {
          $walked += pos($s) - $i; exit 1 if $walked > 20_000_000;
          my $w = $1;
          exit 1 unless eval { JSON::PP->new->allow_nonref->decode($w); 1 };
        }
      }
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
      # $top: this bracket is where a reply of its own could start (not inside an array, a JSON-like
      # object that never closes or does not parse). Only there does an object count as a candidate,
      # and only there does a broken one that names a key undo the verdict before it (a broken
      # diagnostic inside an array after the verdict does not).
      my $top = $i < $inarr && $i < $inobj && $i > $arrend && $i > $jbroken;
      if ($j < 0) {
        exit 1 if ++$open >= 500;
        # A "{" after the last keyed object that never closes but names a key (a corrected verdict
        # cut off before its closing brace) is no answer either: the provisional verdict is not kept.
        if ($c eq "{" && defined $keyed && $top) {
          my $rest = substr($s, $i); $walked += length $rest; exit 1 if $walked > 20_000_000;
          $badlate = 1 if $nameskey->($rest);
        }
        # The same inside a list or object that never closes, after the keyed object (a correction
        # cut off as an element of a cut-off list): one that names a field (winner, confidence) is no
        # answer; one that names only a key (eval_id in a diagnostic) keeps the verdict, as for a
        # broken element that closes.
        elsif ($c eq "{" && defined $keyed && @fields && ($i > $inarr || $i > $inobj)) {
          my $rest = substr($s, $i); $walked += length $rest; exit 1 if $walked > 20_000_000;
          $badlate = 1 if $nameskey->($rest, @fields);
        }
        # A JSON-like array that never closes was cut off: nothing after it is a candidate.
        $inarr = $i if $c eq "[" && $inarr > $n && $jsonlike->($i, 0);
        $inobj = $i if $c eq "{" && $inobj > $n && $objlike->($i);
        $i++; next }
      my $span = substr($s, $i, $j - $i + 1);
      $decoded += length $span; exit 1 if $decoded > 8 * (1 << 20);
      my $v = eval { $json->decode($span) };
      # A model writes \x27 escaped (\\\x27), which JSON does not have (swe-2-1-high did, measured
      # 2026-12-09): a span that parses with those taken back to a plain quote is that span, and is
      # printed so, as valid JSON. An escaped backslash before a quote (\\\\\x27) is left alone.
      if (!defined $v && index($span, "\\\x27") >= 0) {
        (my $fx = $span) =~ s/(?<!\\)((?:\\\\)*)\\\x27/$1\x27/g;
        $decoded += length $fx; exit 1 if $decoded > 8 * (1 << 20);
        $v = eval { $json->decode($fx) };
        $span = $fx if defined $v;
      }
      if (defined $v) {
        if (ref $v eq "HASH" && $top) {
          $best = $span if $i > $broken;
          my $have = grep { exists $v->{$_} } @keys;
          if (@keys && $have == @keys) { $keyed = $span; $partial = undef; $badlate = 0 }
          elsif (($have || grep { exists $v->{$_} } @fields) && $i > $broken) { $partial = $span }
        }
        # An object with a key or a field inside an array or object that never closes, after the
        # keyed one (a corrected verdict written as an element of a cut-off list): no answer, never
        # the provisional verdict before it.
        elsif (ref $v eq "HASH" && defined $keyed && ($i > $inarr || $i > $inobj || $i < $latearr)
          && grep { exists $v->{$_} } @named) { $badlate = 1 }
        # The same for an array that parses there (an inner list of a cut-off or broken list): it is
        # consumed whole, so its elements are looked at as in a list that parses (an object, or a list
        # in it, that names a key or a field directly; a key only under another object is not one),
        # whatever the syntax of the list around it.
        elsif (ref $v eq "ARRAY" && defined $keyed && ($i > $inarr || $i > $inobj || $i < $latearr) && $arrnames->($v)) { $badlate = 1 }
        # A list at the top after the keyed object that parses ([{"winner":"c2"}]) is consumed whole:
        # an object in it that names a key or a field is a corrected verdict, so no answer.
        elsif (ref $v eq "ARRAY" && defined $keyed && $top && $arrnames->($v)) { $badlate = 1 }
        $i = $j + 1; next }
      $broken = $j if $c eq "{" && $j > $broken;
      $jbroken = $j if $c eq "{" && $j > $jbroken && $objlike->($i);
      if ($c eq "[" && $j > $arrend && $jsonlike->($i, 1)) {
        $arrend = $j;
        $latearr = $j if $top && defined $keyed;
      }
      $badlate = 1 if $c eq "{" && $top && defined $keyed && $nameskey->($span);
      # A broken object inside a list after the keyed one (a list that is itself broken or cut off,
      # whose elements are walked one by one) that names a field (winner, confidence: words
      # only a verdict uses) is a corrected verdict that did not parse: no answer, never the provisional one.
      # One that names only a key (eval_id in a diagnostic) keeps the verdict, as before.
      $badlate = 1 if $c eq "{" && !$top && defined $keyed && @fields
        && ($i > $inarr || $i > $inobj || $i < $latearr) && $nameskey->($span, @fields);
      $i++;
    }
    # The keys only rank the candidates: an object missing one (a verdict without labels) is still
    # the answer when none has them all, for the schema check to refuse.
    exit 1 if $badlate;
    $best = defined $partial ? $partial : $keyed if @keys && defined $keyed;
    defined $best or exit 1;
    print $best, "\n";' < "$1"
}
