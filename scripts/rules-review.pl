#!/usr/bin/perl
# rules-review.pl — corrections given in two sessions become a rule candidate (aib 1.9.0).
#
#   perl rules-review.pl [--rules FILE] [--aliases FILE] [--decisions FILE] [--min SIM]
#                        -- SESSION.md...
#       One line of JSON: {schema, scanned, min, candidates:[...]}.
#   perl rules-review.pl --append-learned RULES.md --line TEXT
#       Add TEXT as the last bullet of "## Learned" (created at the end if absent),
#       written to a temp file and renamed, with the file's mode kept.
#
# A correction is a top-level bullet under "## Corrections" in a session file,
# written as a gist: "[HH:MM] 조건: <when> / 행동: <what> (→ <what was done>)".
# Two corrections of DIFFERENT sessions pair when their grams (the same tokens
# and bigrams as handoff-rank.pl, plus a gram per wiki/Aliases.md concept they
# name) overlap: IDF-weighted Dice, the IDF taken from the other corrections and
# the RULES bullets (leaving the pair out, so a small barrack scores like a large
# one). Pairs with the same direction join one candidate; pairs whose action goes
# the other way ("빼" vs "넣어") are a "conflict" — a changed mind or an exception,
# for the user to settle, never merged. A candidate whose rule is already in
# RULES.md is "ineffective": the rule is there and the correction came again.
#
# Corrections leave the pool when a decision consumed them (decisions file, local)
# or when a RULES bullet cites their session as its source and says the same
# thing (so an adopted rule stops its candidate on every machine). A candidate
# like one the user rejected is not shown again.
#
# Lexical pairing cannot see paraphrases with no shared words, or every change of
# direction; the agent in the session covers those (protocol step 6). No LLM, no
# network. Reads files only, except --append-learned.
use strict;
use warnings;
use utf8;
use File::Basename qw(dirname);
use File::Spec;
use Encode qw(encode decode);
use Digest::SHA qw(sha1_hex);
use JSON::PP ();
require File::Spec->catfile(dirname(File::Spec->rel2abs(__FILE__)), 'handoff-rank.pl');

# min: pair similarity (2026-12-14, 12 sample corrections: same meaning 0.65-0.76, same words
# the other way 0.58, related but different 0.29-0.32, unrelated <= 0.03, a paraphrase
# with no shared words 0.22 — missed). ineffective: a RULES bullet at least this close.
# part_min: each of condition and action, when both corrections have them.
my %R = (rules => '', aliases => '', decisions => '', min => 0.4, part_min => 0.2, rules_min => 0.1, ineffective => 0.3,
         append => '', line => undef);

sub usage { print STDERR "rules-review: $_[0]\n"; exit 2 }

sub args {
    my @a = @_;
    my @files;
    while (@a) {
        my $x = shift @a;
        if    ($x eq '--')               { @files = @a; last }
        elsif ($x eq '--rules')          { $R{rules} = shift(@a) // '' }
        elsif ($x eq '--aliases')        { $R{aliases} = shift(@a) // '' }
        elsif ($x eq '--decisions')      { $R{decisions} = shift(@a) // '' }
        elsif ($x eq '--min')            { $R{min} = 0 + (shift(@a) // 0.4) }
        elsif ($x eq '--append-learned') { $R{append} = shift(@a) // '' }
        elsif ($x eq '--line')           { $R{line} = dec_text(shift @a) }
        else                             { usage("unknown argument: $x") }
    }
    return @files;
}

sub clean { my $t = $_[0] // ''; $t =~ s/\s+/ /g; $t =~ s/^ | $//g; return $t }

# "[10:20] 조건: A / 행동: B (→ C)" → ("A", "B"); unstructured text → ("", text).
sub gist {
    my $t = clean($_[0]);
    $t =~ s/^\[\d{1,2}:\d{2}\]\s*//;
    $t =~ s/\s*\(→[^()]*\)\s*$//;
    return clean($t);
}
sub split_ca {
    my ($t) = @_;
    return (clean($1), clean($2)) if $t =~ m{^(?:조건|condition|when)\s*:\s*(.*?)\s*/\s*(?:행동|action|do)\s*:\s*(.+)$}i;
    return ('', $t);
}

# Direction of an action: -1 when it says to leave something out or not do it.
# Korean puts the deciding verb last ("빼지 말고 넣어라" → 넣어라), English first.
my $FILLER = qr/^(?:것|하기|해|해라|하라|하세요|합니다|주세요|줘|주기|줄|돼|된다|됩니다|할것|함)$/;
my $NEG_KO = qr/^(?:빼|말|않|금지|제외|없|생략|지우|삭제|피하|버리)|^마(?:라|세요|요|십시오)?$|^안$/;
my %NEG_EN = map { $_ => 1 } qw(don dont never avoid no not remove drop exclude skip stop without);
sub polarity {
    my ($action) = @_;
    my @t = tokens($action);
    my @ko = grep { /\p{Hangul}/ } @t;
    while (@ko > 1 && $ko[-1] =~ $FILLER) { pop @ko }
    return -1 if @ko && $ko[-1] =~ $NEG_KO;
    my @en = grep { /^[a-z]+$/ } @t;
    return -1 if grep { $NEG_EN{$_} } @en[0 .. ($#en < 1 ? $#en : 1)];
    return 1;
}

# Plain grams plus one gram per alias concept the text names.
sub gram_set {
    my ($text, $groups) = @_;
    my @toks = tokens($text);
    my %g = map { $_ => 1 } grams_of_tokens(@toks);
    for my $i (0 .. $#$groups) {
        for my $term (@{ $groups->[$i] }) { if (seq_match($term->{toks}, \@toks)) { $g{"\x{0}alias$i"} = 1; last } }
    }
    return \%g;
}

sub header_of {
    my ($lines) = @_;
    my %h;
    for my $l (@$lines) {
        last if $l =~ /^##\s/;
        $h{$1} //= clean($2) if $l =~ /^\s*[-*]\s+\*\*([A-Za-z]+)\*\*\s*:\s*(.*)$/;
    }
    return \%h;
}

sub client_short {
    my ($c) = @_;
    # Gemini: only past records from before its support was removed still name it.
    return $c =~ /claude/i ? 'Claude' : $c =~ /codex/i ? 'Codex' : $c =~ /gemini/i ? 'Gemini' : ($c eq '' ? '?' : $c);
}

sub corrections_of {
    my ($raw) = @_;
    my $path = dec_path($raw);
    (my $sid = $path) =~ s{^.*/}{};
    return () unless $sid =~ s/\.md$// && $sid =~ /^[a-z]+-[A-Za-z0-9-]+$/;
    my $text = read_file_text($raw);
    return () unless defined $text;
    my @lines = split /\r?\n/, $text, -1;
    my $h = header_of(\@lines);
    my $date = $sid =~ /^[a-z]+-(\d{4})(\d{2})(\d{2})/ ? "$1-$2-$3" : (($h->{Started} // '') =~ /^(\d{4}-\d{2}-\d{2})/ ? $1 : '');
    my (@top, %kids);
    for my $b (parse_bullets(\@lines, 'other')) {
        next unless $b->{h2} =~ /^Corrections\b/;
        if ($b->{parent}) { push @{ $kids{ $b->{parent} } }, $b->{text}; next }
        push @top, $b;
    }
    my @out;
    for my $b (@top) {
        my $g = gist(join(' ', $b->{text}, @{ $kids{$b} // [] }));
        next if $g eq '' || $g =~ /<언제>|<무엇을/;
        my ($cond, $act) = split_ca($g);
        my $hash = substr(sha1_hex(encode('UTF-8', lc $g)), 0, 12);
        push @out, { sid => $sid, path => $path, line => $b->{line} + 0, date => $date, client => client_short($h->{Client} // ''),
                     text => $g, condition => $cond, action => $act, polarity => polarity($act), hash => $hash, key => "$sid:$hash",
                     continues => [ ($h->{Continues} // '') =~ /\b([a-z]+-[A-Za-z0-9-]*\d[A-Za-z0-9-]*)\b/g ] };
    }
    return @out;
}

sub read_decisions {
    my ($file) = @_;
    my (%consumed, @rejected);
    return (\%consumed, \@rejected) unless $file && -f $file && open(my $fh, '<:raw', $file);
    my $json = JSON::PP->new->utf8;
    while (my $l = <$fh>) {
        my $d = eval { $json->decode($l) } or next;
        next unless ref $d eq 'HASH';
        $consumed{$_} = 1 for @{ $d->{corrections} // [] };
        push @rejected, $d->{text} if ($d->{action} // '') eq 'reject' && defined $d->{text};
    }
    close $fh;
    return (\%consumed, \@rejected);
}

# Similarity of one text to each RULES bullet, the way `aib rules check` scores it:
# IDF over the RULES bullets, score / best possible score.
sub rules_scorer {
    my ($rules_chunks, $groups) = @_;
    my %df;
    for my $c (@$rules_chunks) { $df{$_}++ for keys %{ $c->{grams} } }
    my $n = @$rules_chunks;
    my $idf = sub { my $d = $df{ $_[0] } // 0; return log(1 + ($n - $d + 0.5) / ($d + 0.5)) };
    return sub {
        my ($text) = @_;
        my ($fired, $plain) = fire_aliases([tokens($text)], @$groups);
        my $m = max_score($idf, $fired, $plain);
        return () unless $m > 0;
        my @s;
        for my $c (@$rules_chunks) {
            my ($s) = score_chunk($c, $idf, $fired, $plain);
            push @s, { chunk => $c, similarity => 0 + sprintf('%.2f', $s / $m) } if $s > 0;
        }
        return sort { $b->{similarity} <=> $a->{similarity} || $a->{chunk}{line} <=> $b->{chunk}{line} } @s;
    };
}

sub sources_of { my ($text) = @_; return $text =~ /source\s*:\s*(.+)$/i ? (split /[\s,]+/, $1) : () }

sub candidates {
    my @files = @_;
    my @groups = load_aliases($R{aliases});
    my @rules = ($R{rules} && -f $R{rules}) ? file_chunks($R{rules}) : ();
    my $score_rules = rules_scorer(\@rules, \@groups);
    my ($consumed, $rejected) = read_decisions($R{decisions});

    my (%seen_session, @all);
    for my $f (@files) { my @c = corrections_of($f); $seen_session{ $_->{sid} } = 1 for @c; push @all, @c }
    # A session that continues another and repeats one of its corrections word for
    # word copied it from the handoff: that is not the user correcting again.
    my %hashes_of;
    $hashes_of{ $_->{sid} }{ $_->{hash} } = 1 for @all;
    @all = grep { my $c = $_; !grep { $hashes_of{$_}{ $c->{hash} } } @{ $c->{continues} } } @all;
    # sessions: files given (aib passes only those with a Corrections bullet).
    my %session_count = (sessions => scalar(grep { -f $_ } @files), with_corrections => scalar(keys %seen_session));

    # An adopted rule cites its sessions; their corrections that say the same are done.
    my %cited;
    for my $r (@rules) { push @{ $cited{$_} }, $r for sources_of($r->{text}) }
    my @pool;
    for my $c (@all) {
        next if $consumed->{ $c->{key} };
        if (my $rs = $cited{ $c->{sid} }) {
            my %mine = map { ($_->{path} . ':' . $_->{line}) => 1 } @$rs;
            next if grep { $mine{ $_->{chunk}{path} . ':' . $_->{chunk}{line} } && $_->{similarity} >= $R{rules_min} } $score_rules->($c->{text});
        }
        # Without the 조건:/행동: labels every structured correction shares.
        $c->{grams} = gram_set($c->{condition} ne '' ? "$c->{condition} $c->{action}" : $c->{text}, \@groups);
        if ($c->{condition} ne '') { $c->{cgrams} = gram_set($c->{condition}, \@groups); $c->{agrams} = gram_set($c->{action}, \@groups) }
        push @pool, $c;
    }

    # Document frequencies over the pool and the RULES bullets.
    my @docs = ((map { $_->{grams} } @pool), (map { gram_set($_->{text}, \@groups) } @rules));
    my %df;
    for my $d (@docs) { $df{$_}++ for keys %$d }
    my $n = @docs;
    my $sim = sub {
        # $outside: neither text is one of @docs (rejected texts), so nothing to leave out.
        my ($p, $q, $outside) = @_;
        my $n2 = $outside ? $n : $n - 2;
        my $w = sub { my $g = shift; my $d = $df{$g} // 0;
                      $d -= ($p->{grams}{$g} ? 1 : 0) + ($q->{grams}{$g} ? 1 : 0) unless $outside;
                      return log(1 + ($n2 - $d + 0.5) / ($d + 0.5)) };
        my $dice = sub {
            my ($x, $y) = @_;
            my ($both, $sa, $sb) = (0, 0, 0);
            for my $g (keys %$x) { my $v = $w->($g); $sa += $v; $both += $v if $y->{$g} }
            $sb += $w->($_) for keys %$y;
            return ($sa + $sb) > 0 ? 2 * $both / ($sa + $sb) : 0;
        };
        # Both structured: the condition and the action must each overlap too, so one
        # long shared half (same action, other condition) does not carry the pair.
        if ($p->{cgrams} && $q->{cgrams}) {
            return 0 if $dice->($p->{cgrams}, $q->{cgrams}) < $R{part_min} || $dice->($p->{agrams}, $q->{agrams}) < $R{part_min};
        }
        return $dice->($p->{grams}, $q->{grams});
    };

    # Complete linkage over pairs that point the same way: two groups join only when
    # every pair across them is close enough, so A~B and B~C never chain A and C
    # into one rule (single linkage put 291 synthetic corrections in one group).
    # Pairs within one session count for closeness, not as a repeat: that needs two
    # sessions.
    my (%close, @edges, @conflict_edges, %best_edge, %posting);
    # Only pairs that share a gram can score above 0 (inverted index, exact).
    for my $i (0 .. $#pool) { push @{ $posting{$_} }, $i for keys %{ $pool[$i]{grams} } }
    for my $i (0 .. $#pool) {
        my %near;
        for my $g (keys %{ $pool[$i]{grams} }) { $near{$_} = 1 for grep { $_ > $i } @{ $posting{$g} } }
        for my $j (sort { $a <=> $b } keys %near) {
            my $s = $sim->($pool[$i], $pool[$j]);
            next if $s < $R{min};
            if ($pool[$i]{polarity} == $pool[$j]{polarity}) { $close{"$i,$j"} = 1; push @edges, [$i, $j, $s] }
            elsif ($pool[$i]{sid} ne $pool[$j]{sid})       { push @conflict_edges, [$i, $j, $s] }
        }
    }
    my @of = (0 .. $#pool);
    my %cluster = map { $_ => [$_] } 0 .. $#pool;
    my $is_close = sub { my ($x, $y) = sort { $a <=> $b } @_; return $close{"$x,$y"} };
    for my $e (sort { $b->[2] <=> $a->[2] || $a->[0] <=> $b->[0] || $a->[1] <=> $b->[1] } @edges) {
        my ($ci, $cj) = ($of[ $e->[0] ], $of[ $e->[1] ]);
        next if $ci == $cj;
        my $ok = 1;
        OUTER: for my $x (@{ $cluster{$ci} }) { for my $y (@{ $cluster{$cj} }) { unless ($is_close->($x, $y)) { $ok = 0; last OUTER } } }
        next unless $ok;
        push @{ $cluster{$ci} }, @{ delete $cluster{$cj} };
        $of[$_] = $ci for @{ $cluster{$ci} };
    }
    for my $e (@edges) {
        my ($i, $j, $s) = @$e;
        next if $pool[$i]{sid} eq $pool[$j]{sid} || $of[$i] != $of[$j];
        for my $k ($i, $j) { $best_edge{$k} = $s if $s > ($best_edge{$k} // 0) }
    }
    my $find = sub { return $of[ $_[0] ] };

    my $round = sub { 0 + sprintf('%.2f', $_[0]) };
    my $by_date = sub { $pool[$a]{date} cmp $pool[$b]{date} || $pool[$a]{sid} cmp $pool[$b]{sid} || $pool[$a]{line} <=> $pool[$b]{line} };
    my $source_json = sub { my $c = $pool[$_[0]]; return { map { $_ => $c->{$_} } qw(sid path line date client text key) } };
    my $cid = sub { return 'c' . substr(sha1_hex(join(',', sort map { $pool[$_]{key} } @_)), 0, 8) };
    my $rule_text = sub { my $c = $pool[$_[0]]; return $c->{condition} ne '' ? "$c->{condition}: $c->{action}" : $c->{action} };
    my $similar_rules = sub {
        my @s = $score_rules->($_[0]);
        my $top = @s ? $s[0]{similarity} : 0;
        @s = grep { $_->{similarity} >= $R{rules_min} && $_->{similarity} >= $top / 2 } @s;
        splice(@s, 3) if @s > 3;
        return [ map { { line => $_->{chunk}{line} + 0, similarity => $_->{similarity}, text => $_->{chunk}{text} } } @s ];
    };
    my $rejected_like = sub {
        my ($text) = @_;
        my $g = { grams => gram_set($text, \@groups) };
        return grep { $sim->($g, { grams => gram_set($_, \@groups) }, 1) >= $R{min} } @$rejected;
    };

    my (@out, %cluster_id);
    for my $root (keys %cluster) {
        my @m = sort $by_date @{ $cluster{$root} };
        my %sids = map { $pool[$_]{sid} => 1 } @m;
        next if keys(%sids) < 2;
        my $latest = $m[-1];
        my $rule = $rule_text->($latest);
        next if $rejected_like->($rule);
        my $sr = $similar_rules->($rule);
        my $best = 0; for (@m) { $best = $best_edge{$_} if ($best_edge{$_} // 0) > $best }
        my $id = $cid->(@m);
        $cluster_id{$root} = $id;
        push @out, { id => $id, kind => (@$sr && $sr->[0]{similarity} >= $R{ineffective} ? 'ineffective' : 'repeat'),
                     rule => $rule, condition => $pool[$latest]{condition}, action => $pool[$latest]{action},
                     similarity => $round->($best), sessions => scalar(keys %sids), sources => [ map { $source_json->($_) } @m ],
                     similar_rules => $sr, conflicts_with => [], latest => $pool[$latest]{date} };
    }

    # One conflict per pair of sides, shown with the closest pair of corrections.
    my %conf;
    for my $e (sort { $b->[2] <=> $a->[2] } @conflict_edges) {
        my ($i, $j, $s) = @$e;
        my $k = join '|', sort ($find->($i), $find->($j));
        next if $conf{$k};
        $conf{$k} = 1;
        my @m = sort $by_date ($i, $j);
        my $latest = $m[-1];
        my $rule = $rule_text->($latest);
        next if $rejected_like->($rule);
        my $id = $cid->(@{ $cluster{ $find->($i) } }, @{ $cluster{ $find->($j) } });
        for my $side ($find->($i), $find->($j)) {
            next unless $cluster_id{$side};
            push @{ $_->{conflicts_with} }, $id for grep { $_->{id} eq $cluster_id{$side} } @out;
        }
        push @out, { id => $id, kind => 'conflict', rule => $rule, condition => $pool[$latest]{condition}, action => $pool[$latest]{action},
                     similarity => $round->($s), sessions => 2, sources => [ map { $source_json->($_) } @m ],
                     similar_rules => $similar_rules->($rule), conflicts_with => [], latest => $pool[$latest]{date} };
    }

    @out = sort { $b->{latest} cmp $a->{latest} || $a->{id} cmp $b->{id} } @out;
    delete $_->{latest} for @out;
    return { schema => 1, min => $R{min} + 0,
             scanned => { sessions => $session_count{sessions} + 0, with_corrections => $session_count{with_corrections} + 0,
                          corrections => scalar(@all), open => scalar(@pool) },
             candidates => \@out };
}

sub append_learned {
    my ($file, $line) = @_;
    usage('--line is required') unless defined $line && clean($line) ne '';
    my $text = -f $file ? read_file_text($file) : '';
    usage("cannot read $file") unless defined $text;
    my @lines = split /\n/, $text, -1;
    pop @lines if @lines && $lines[-1] eq '';
    my ($start, $end) = (-1, scalar @lines);
    for my $i (0 .. $#lines) {
        if ($start < 0) { $start = $i if $lines[$i] =~ /^##\s+Learned\s*$/; next }
        if ($lines[$i] =~ /^##?\s/) { $end = $i; last }
    }
    my $new = '- ' . clean($line);
    if ($start < 0) {
        push @lines, '' if @lines && $lines[-1] ne '';
        push @lines, '## Learned', $new;
    } else {
        my $at = $end;
        $at-- while $at - 1 > $start && $lines[$at - 1] =~ /^\s*$/;
        splice @lines, $at, 0, $new;
    }
    my $out = join("\n", @lines) . "\n";
    my $mode = (stat $file)[2];
    my $tmp = "$file.tmp.$$";
    open(my $fh, '>:raw', $tmp) or usage("cannot write $tmp");
    print $fh encode('UTF-8', $out);
    close($fh) or do { unlink $tmp; usage("cannot write $tmp") };
    chmod($mode & 07777, $tmp) if defined $mode;
    rename($tmp, $file) or do { unlink $tmp; usage("cannot replace $file") };
    return 0;
}

sub run {
    my @files = args(@ARGV);
    return append_learned($R{append}, $R{line}) if $R{append} ne '';
    print JSON::PP->new->utf8->canonical(1)->encode(candidates(@files)), "\n";
    return 0;
}

exit run() unless caller;
1;
