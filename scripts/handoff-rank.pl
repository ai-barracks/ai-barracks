#!/usr/bin/perl
# handoff-rank.pl — rank Markdown bullets of a barrack against a query (aib 1.7.0).
#
#   perl handoff-rank.pl --query TEXT [--aliases FILE] [--limit N] [--per-group M]
#                        [--flat] [--exclude PATH]... [--sessions-sections A|B] -- FILE...
#   perl handoff-rank.pl --dump -- FILE...   (every chunk's id and content hash, no scoring)
#   perl handoff-rank.pl --summary SESSION.md (Task, last 5 Log, Decisions, Blockers, Retries, Corrections)
#
# Grams: lowercased script runs (Hangul, Han, kana, ASCII words, other letters).
# ASCII words of 2+ chars are one gram; other runs give character bigrams.
# Score: BM25 IDF ln(1 + (N - df + 0.5)/(df + 0.5)) summed over query grams in
# the chunk. An alias line ("- a, b c, d") is one concept: it fires when one of
# its terms matches the query as contiguous tokens, and then counts once per
# chunk (its best matching term). Output: one line of JSON on stdout.
# No LLM, no network. Reads files only.
use strict;
use warnings;
use utf8;
use Encode qw(decode encode FB_DEFAULT);
use Unicode::Normalize qw(NFC);
use JSON::PP ();
use Digest::SHA qw(sha1_hex);

my %OPT = (query => '', aliases => '', limit => 5, per_group => 3, flat => 0, dump => 0, exclude => {},
           sections => 'Decisions|Retries|Blockers');

sub dec_text { my $s = decode('UTF-8', $_[0] // '', FB_DEFAULT); $s =~ s/^\x{FEFF}//; return NFC($s) }
sub dec_path { my $p = decode('UTF-8', $_[0] // '', FB_DEFAULT); $p =~ s{^\./}{}; return $p }
sub die_usage { print STDERR "handoff-rank: $_[0]\n"; exit 2 }

sub parse_args {
    my @a = @_;
    my @files;
    while (@a) {
        my $x = shift @a;
        if    ($x eq '--')          { @files = @a; last }
        elsif ($x eq '--query')     { $OPT{query} = dec_text(shift @a) }
        elsif ($x eq '--aliases')   { $OPT{aliases} = shift(@a) // '' }
        elsif ($x eq '--limit')     { $OPT{limit} = int(shift(@a) // 5) }
        elsif ($x eq '--per-group') { $OPT{per_group} = int(shift(@a) // 3) }
        elsif ($x eq '--flat')      { $OPT{flat} = 1 }
        elsif ($x eq '--dump')      { $OPT{dump} = 1 }
        elsif ($x eq '--summary')   { $OPT{summary} = shift(@a) // '' }
        elsif ($x eq '--exclude')   { $OPT{exclude}{ dec_path(shift @a) } = 1 }
        elsif ($x eq '--sessions-sections') { $OPT{sections} = shift(@a) // ''; die_usage('bad --sessions-sections') unless $OPT{sections} =~ /^\w+(?:\|\w+)*$/ }
        else                        { die_usage("unknown argument: $x") }
    }
    return @files;
}

sub tokens {
    my $t = lc($_[0] // '');
    return ($t =~ /(\p{Hangul}+|\p{Han}+|[\p{Hiragana}\p{Katakana}]+|[a-z0-9]+|[^\W\d_a-z\p{Hangul}\p{Han}\p{Hiragana}\p{Katakana}]+)/g);
}

sub grams_of {
    my ($w) = @_;
    if ($w =~ /^[a-z0-9]+$/) { return length($w) >= 2 ? ($w) : () }
    return () if length($w) < 2;
    return map { substr($w, $_, 2) } 0 .. length($w) - 2;
}

sub uniq { my %s; return grep { !$s{$_}++ } @_ }
sub grams_of_tokens { return uniq(map { grams_of($_) } @_) }

# A term token matches a text token when equal (ASCII) or a prefix (other scripts,
# so 리모트 matches 리모트가 and 끊겼 matches 끊겼다).
sub tok_eq { my ($a, $b) = @_; return $a =~ /^[a-z0-9]+$/ ? $a eq $b : index($b, $a) == 0 }

# Start indexes where the term's tokens appear contiguously in @$toks.
sub seq_match {
    my ($term, $toks) = @_;
    my $k = @$term;
    return () if !$k || $k > @$toks;
    my @hits;
    for my $i (0 .. @$toks - $k) {
        my $ok = 1;
        for my $j (0 .. $k - 1) { $ok = 0, last unless tok_eq($term->[$j], $toks->[$i + $j]) }
        push @hits, $i if $ok;
    }
    return @hits;
}

sub load_aliases {
    my ($file) = @_;
    return () unless $file && -f $file && open(my $fh, '<:raw', $file);
    local $/;
    my $text = dec_text(<$fh> // '');
    close $fh;
    my @groups;
    for my $line (split /\r?\n/, $text) {
        next unless $line =~ /^\s*[-*]\s+(.+)$/;
        my @terms = grep { @{ $_->{toks} } } map { my $s = $_; $s =~ s/^\s+|\s+$//g; { str => $s, toks => [tokens($s)] } } split /,/, $1;
        push @groups, \@terms if @terms;
    }
    return @groups;
}

sub kind_of {
    my ($p) = @_;
    return 'session' if $p =~ m{(?:^|/)sessions/[^/]+$};
    return 'rules'   if $p =~ m{(?:^|/)RULES\.md$};
    return 'wiki'    if $p =~ m{(?:^|/)wiki/};
    return 'other';
}
sub is_session_name { return $_[0] =~ m{(?:^|/)[a-z]+-\d{8}-\d{4,6}(?:-[0-9a-f]{8})?\.md$} }
# Session files: only these H2 sections (aib recall, 1.10, adds Corrections).
# %OPT is this file's lexical: a script that `require`s it sets options here.
sub set_option { $OPT{ $_[0] } = $_[1] }
sub section_ok { my ($kind, $h2) = @_; return $kind ne 'session' || $h2 =~ /^(?:$OPT{sections})\b/ }
sub first_date { my ($s) = @_; return ($s // '') =~ /(\d{4}-\d{2}-\d{2})/ ? $1 : '' }

# Bullets of one file: {line, text, h1, h2, h2date, parent}. Skips fenced code and
# HTML comments; indented non-bullet lines continue the current bullet.
sub parse_bullets {
    my ($lines, $kind) = @_;
    my ($h1, $h2, $h2date, $fence, $comment, $cur) = ('', '', '', '', 0, undef);
    my (@out, @stack);
    for my $i (0 .. $#$lines) {
        my $l = $lines->[$i];
        if ($comment) { $comment = 0 if $l =~ /-->/; next }       # a fence inside a comment is text
        if (!$fence && $l =~ /^\s*<!--/) { $comment = 1 unless $l =~ /-->/; $cur = undef; next }
        # A fence ends with its own character, at least as many, and nothing after it.
        if ($l =~ /^\s*(`{3,}|~{3,})(.*)$/) {
            my ($mark, $rest) = ($1, $2);
            if (!$fence) { $fence = $mark }
            elsif (substr($mark, 0, 1) eq substr($fence, 0, 1) && length($mark) >= length($fence) && $rest =~ /^\s*$/) { $fence = '' }
            $cur = undef; next;
        }
        next if $fence;
        if ($l =~ /^#\s+(.*)$/)  { $h1 = $1 if $h1 eq ''; ($cur, @stack) = (undef); next }
        if ($l =~ /^##\s+(.*)$/) { ($h2, $h2date) = ($1, first_date($1)); ($cur, @stack) = (undef); next }
        if ($l =~ /^#{3,}\s/)    { ($cur, @stack) = (undef); next }
        if ($l =~ /^(\s*)[-*]\s+(.*)$/) {
            my $ind = length $1;
            pop @stack while @stack && $stack[-1]{indent} >= $ind;
            # parent = top-level ancestor (summary grouping); ancestors = every level above.
            $cur = { line => $i + 1, indent => $ind, text => $2, h1 => $h1, h2 => $h2, h2date => $h2date,
                     parent => (@stack ? $stack[0] : undef), ancestors => [@stack] };
            push @stack, $cur;
            push @out, $cur if section_ok($kind, $h2);
            next;
        }
        if ($cur && $l =~ /^(\s+)(\S.*)$/ && length($1) > $cur->{indent}) { $cur->{text} .= " $2"; next }
        $cur = undef;
        @stack = () if $l =~ /^\S/;
    }
    return @out;
}

sub read_file_text {
    my ($raw) = @_;
    open(my $fh, '<:raw', $raw) or return undef;
    local $/;
    my $b = <$fh>;
    close $fh;
    return dec_text($b // '');
}

sub norm_text { my $t = lc $_[0]; $t =~ s/\s+/ /g; $t =~ s/^ | $//g; return $t }

sub file_chunks {
    my ($raw) = @_;
    my $path = dec_path($raw);
    return () if $OPT{exclude}{$path};
    my $kind = kind_of($path);
    return () if $kind eq 'session' && !is_session_name($path);
    my $text = read_file_text($raw);
    return () unless defined $text;
    my $fdate = ($kind eq 'session' && $path =~ /-(\d{4})(\d{2})(\d{2})-/) ? "$1-$2-$3" : '';
    my @chunks;
    for my $b (parse_bullets([split /\r?\n/, $text, -1], $kind)) {
        my $body = $b->{text};
        $body =~ s/\s+/ /g; $body =~ s/^ | $//g;
        my $ptext = join(' > ', map { $_->{text} } @{ $b->{ancestors} });
        my $date = first_date($body) || first_date($ptext) || $b->{h2date} || $fdate;
        my @toks = tokens("$b->{h1} $b->{h2} $ptext $body");
        (my $parent = $ptext) =~ s/\s+/ /g;
        push @chunks, { path => $path, line => $b->{line}, kind => $kind, text => $body, date => $date, parent => $parent,
                        h2 => $b->{h2}, topic => ($b->{h1} ne '' ? $b->{h1} : $path), toks => \@toks,
                        grams => { map { $_ => 1 } grams_of_tokens(@toks) } };
    }
    return @chunks;
}

# Which alias groups the query fires, and the query token indexes they cover.
sub fire_aliases {
    my ($qtoks, @groups) = @_;
    my (@fired, %covered);
    for my $g (@groups) {
        my $hit = 0;
        for my $t (@$g) {
            for my $i (seq_match($t->{toks}, $qtoks)) { $hit = 1; $covered{$_} = 1 for $i .. $i + @{ $t->{toks} } - 1 }
        }
        push @fired, $g if $hit;
    }
    my @plain = grams_of_tokens(map { $qtoks->[$_] } grep { !$covered{$_} } 0 .. $#$qtoks);
    return (\@fired, \@plain);
}

sub score_chunk {
    my ($c, $idf, $fired, $plain) = @_;
    my ($score, @matched) = (0);
    for my $g (@$plain) { next unless $c->{grams}{$g}; $score += $idf->($g); push @matched, $g }
    for my $grp (@$fired) {
        my ($best, $bterm) = (0, undef);
        for my $t (@$grp) {
            next unless seq_match($t->{toks}, $c->{toks});
            my $s = 0;
            $s += $idf->($_) for grams_of_tokens(@{ $t->{toks} });
            ($best, $bterm) = ($s, $t->{str}) if $s > $best;
        }
        if ($bterm) { $score += $best; push @matched, $bterm }
    }
    return ($score, [sort(uniq(@matched))]);
}

# Best score a chunk could get for this query: every plain gram plus each fired
# alias group's best term (used by `aib rules check` to normalize).
sub max_score {
    my ($idf, $fired, $plain) = @_;
    my $m = 0;
    $m += $idf->($_) for @$plain;
    for my $grp (@$fired) {
        my $best = 0;
        for my $t (@$grp) { my $s = 0; $s += $idf->($_) for grams_of_tokens(@{ $t->{toks} }); $best = $s if $s > $best }
        $m += $best;
    }
    return $m;
}

sub by_rank { return $b->{score} <=> $a->{score} || $b->{date} cmp $a->{date} || $a->{path} cmp $b->{path} || $a->{line} <=> $b->{line} }

# Integrity hash for stale detection: the exact text (case kept) plus the context
# that gives it meaning (H2 heading, parent bullet). Search uses norm_text instead.
sub chunk_hash { my ($c) = @_; return sha1_hex(encode('UTF-8', join("\n", $c->{h2}, $c->{parent}, $c->{text}))) }

sub item_json {
    my ($c) = @_;
    return { id => "$c->{path}:$c->{line}", path => $c->{path}, line => $c->{line} + 0, date => $c->{date}, kind => $c->{kind},
             text => $c->{text}, parent => $c->{parent}, score => $c->{score} + 0, matched => $c->{matched}, hash => chunk_hash($c) };
}

sub dedupe { my %seen; return grep { !$seen{ norm_text($_->{text}) }++ } @_ }

# Distinct dates first, then fill by score; RULES bullets by score only.
sub select_items {
    my ($m, @items) = @_;
    @items = dedupe(@items);
    return @items[0 .. ($m < @items ? $m : @items) - 1] if $items[0]{kind} eq 'rules' || $m >= @items;
    my (%seen, %taken, @pick);
    for my $i (0 .. $#items) {
        last if @pick >= $m;
        my $d = $items[$i]{date};
        next if $d ne '' && $seen{$d}++;
        push @pick, $i; $taken{$i} = 1;
    }
    for my $i (0 .. $#items) { last if @pick >= $m; push @pick, $i unless $taken{$i} }
    return map { $items[$_] } sort { $a <=> $b } @pick;
}

sub group_output {
    my (@scored) = @_;
    my %by;
    push @{ $by{ $_->{path} } }, $_ for @scored;
    my @groups = sort { $b->{score} <=> $a->{score} || $a->{path} cmp $b->{path} }
                 map { { path => $_, topic => $by{$_}[0]{topic}, score => $by{$_}[0]{score}, items => $by{$_} } } keys %by;
    splice(@groups, $OPT{limit}) if @groups > $OPT{limit};
    return [ map { { path => $_->{path}, topic => $_->{topic}, score => $_->{score} + 0,
                     items => [ map { item_json($_) } select_items($OPT{per_group}, @{ $_->{items} }) ] } } @groups ];
}

# Session summary with the same Markdown rules as the search (fences, multi-line
# comments, continuation lines); nested bullets join their top-level bullet.
sub session_summary {
    my ($raw) = @_;
    my $text = read_file_text($raw);
    die_usage("cannot read $raw") unless defined $text;
    my (%sec, %kids, @tops, %head);   # %head: the header's own Task, Done, Check (before the first section)
    for my $b (parse_bullets([split /\r?\n/, $text, -1], 'other')) {
        my $body = $b->{text}; $body =~ s/\s+/ /g; $body =~ s/^ | $//g;
        if (!$b->{parent} && $b->{h2} eq '' && $b->{text} =~ /^\*\*(Task|Done|Check)\*\*:\s*(.*?)\s*$/s) {
            # As written (a command in Check keeps its spaces), on one line.
            my ($name, $value) = ($1, $2); $value =~ s/\s*\n\s*/ /g;
            $head{$name} //= [$b, $value]; next;
        }
        if ($b->{parent}) { push @{ $kids{ $b->{parent} } }, $body; next }
        push @tops, [$b, $body];
    }
    for my $t (@tops) {
        my ($b, $body) = @$t;
        my ($name) = $b->{h2} =~ /^(Log|Decisions|Blockers|Retries|Corrections)\b/ or next;
        my $k = $kids{$b} ? ' — ' . join(' / ', @{ $kids{$b} }) : '';
        push @{ $sec{$name} }, $body . $k;
    }
    my @log = @{ $sec{Log} // [] };
    splice(@log, 0, @log - 5) if @log > 5;
    my $field = sub {
        my ($b, $v) = @{ $head{ $_[0] } // return '' };
        return $kids{$b} ? join(' — ', grep { length } $v, join(' / ', @{ $kids{$b} })) : $v;
    };
    my ($task, $done, $check) = map { $field->($_) } qw(Task Done Check);
    $_ = $_ eq '(pending)' ? '' : $_ for $done, $check;
    return { task => $task, done => $done, check => $check, log => \@log, decisions => $sec{Decisions} // [], blockers => $sec{Blockers} // [],
             retries => $sec{Retries} // [], corrections => $sec{Corrections} // [] };
}

sub main {
    my @files = parse_args(@ARGV);
    if (defined $OPT{summary}) { print JSON::PP->new->utf8->canonical(1)->encode(session_summary($OPT{summary})), "\n"; return 0 }
    my @chunks = map { file_chunks($_) } @files;
    if ($OPT{dump}) {
        my @d = map { { id => "$_->{path}:$_->{line}", hash => chunk_hash($_) } } @chunks;
        print JSON::PP->new->utf8->canonical(1)->encode({ chunks => \@d }), "\n";
        return 0;
    }
    my %df;
    for my $c (@chunks) { $df{$_}++ for keys %{ $c->{grams} } }
    my $n = @chunks;
    my $idf = sub { my $d = $df{ $_[0] } // 0; return log(1 + ($n - $d + 0.5) / ($d + 0.5)) };
    my @qtoks = tokens($OPT{query});
    my ($fired, $plain) = fire_aliases(\@qtoks, load_aliases($OPT{aliases}));
    my @scored;
    for my $c (@chunks) {
        my ($s, $m) = score_chunk($c, $idf, $fired, $plain);
        next unless $s > 0;
        @$c{qw(score matched)} = (0 + sprintf('%.4f', $s), $m);
        push @scored, $c;
    }
    @scored = sort by_rank @scored;
    my @expanded = uniq(@qtoks, map { map { $_->{str} } @$_ } @$fired);
    my %out = (query_expanded => \@expanded, chunks => $n + 0);
    $out{max_score} = 0 + sprintf('%.4f', max_score($idf, $fired, $plain));
    if ($OPT{flat}) { my @top = dedupe(@scored); splice(@top, $OPT{limit}) if @top > $OPT{limit}; $out{items} = [ map { item_json($_) } @top ] }
    else            { $out{groups} = group_output(@scored) }
    print JSON::PP->new->utf8->canonical(1)->encode(\%out), "\n";
    return 0;
}

# Run as a script; `require`d (scripts/rules-review.pl, aib 1.9.0) it only defines the subs.
exit main() unless caller;
1;
