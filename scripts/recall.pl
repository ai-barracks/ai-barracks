#!/usr/bin/perl
# recall.pl — records of this barrack that overlap a new request (aib 1.10, experiment).
#
#   perl recall.pl --query TEXT [--aliases FILE] [--seen FILE] [--exclude PATH]...
#                  [--limit 3] [--max-chars 1200] [--deadline SEC] -- FILE...
#       One line of JSON: {schema, skipped, chunks, items:[...], text}.
#       skipped: "empty" | "slash" | "fixed" | "short" | "low" (nothing relevant
#       enough) | "seen" (relevant, but already given in this session) | "timeout"
#       (past --deadline) | null.
#       text: the block for the agent ("" unless items).
#
# The same grams, IDF and wiki/Aliases.md concepts as handoff-rank.pl, over wiki
# bullets, RULES bullets (not Must Always / Must Never: those apply all the time
# and are read at every start, not left to a ranking) and other sessions'
# Decisions, Retries, Blockers and Corrections. A bullet is given only when
#   - it shares at least 2 of the request's words (a word = one query token or
#     one alias concept; one long word split into several bigrams counts once),
#   - it covers at least half of the request's IDF mass over the grams this
#     barrack has at all (grams it never uses carry the largest IDF and say
#     nothing about relevance), and
#   - it scores at least half of the best bullet's score.
# 2026-12-15, a barrack with 4 wiki topics, RULES and 8 sessions, 14 requests: 10 good
# bullets for 6 of 7 related requests, nothing for 6 of 7 unrelated ones. Missed: a
# one-word request ("롤백 어떻게 하지?" — one shared word cannot be told from "로그"
# in "로그인"). Given though weak: "새 세션 … 정리해줘" → "세션 기록은 매일 정리".
# No LLM, no network. Reads files only.
use strict;
use warnings;
use utf8;
use File::Basename qw(dirname);
use File::Spec;
use JSON::PP ();
use Time::HiRes ();
require File::Spec->catfile(dirname(File::Spec->rel2abs(__FILE__)), 'handoff-rank.pl');

my %R = (query => '', aliases => '', seen => '', limit => 3, max_chars => 1200, min_words => 2, min_cover => 0.5, rel => 0.5,
         item_chars => 300, deadline => 0);
my %EXCLUDE;

sub usage { print STDERR "recall: $_[0]\n"; exit 2 }

sub args {
    my @a = @_;
    my @files;
    while (@a) {
        my $x = shift @a;
        if    ($x eq '--')          { @files = @a; last }
        elsif ($x eq '--query')     { $R{query} = dec_text(shift @a) }
        elsif ($x eq '--aliases')   { $R{aliases} = shift(@a) // '' }
        elsif ($x eq '--seen')      { $R{seen} = shift(@a) // '' }
        elsif ($x eq '--exclude')   { $EXCLUDE{ dec_path(shift @a) } = 1 }
        elsif ($x eq '--limit')     { $R{limit} = int(shift(@a) // 3) }
        elsif ($x eq '--max-chars') { $R{max_chars} = int(shift(@a) // 1200) }
        elsif ($x eq '--deadline')  { $R{deadline} = 0 + (shift(@a) // 0) }
        else                        { usage("unknown argument: $x") }
    }
    return @files;
}

# Prompts CommandCenter and aib send themselves (wrap-up, continue, handoff,
# activation): the session already has what they point to.
my @FIXED = (qr/^끝\.\s*세션 종료 절차/, qr/^이전 세션 \S+?(?:의 작업을|를) 이어서/, qr/^Reply exactly OK\./);
# Follow-ups made only of these words ("ㅇㅇ", "계속 진행해", "ok go") search nothing.
my %FOLLOW = map { $_ => 1 } qw(ㅇㅇ ㅇㅋ ㅇㅇㅇ 응 네 넹 넵 예 좋아 좋아요 좋습니다 그래 그래요 그렇게 맞아 맞아요 오케이 계속 계속해 계속해줘 계속해주세요
    계속하자 진행 진행해 진행해줘 진행해주세요 진행하자 진행시켜 고 고고 ㄱㄱ ㄱ 해 해줘 해주세요 부탁 부탁해 부탁해요 부탁합니다 다음 다음으로 이어서 마저
    ok okay yes y yep sure go continue next proceed please do it 그대로 일단 쭉 승인 승인합니다 확인);

sub skip_reason {
    my ($q) = @_;
    my $t = $q; $t =~ s/^\s+|\s+$//g;
    return 'empty' if $t eq '';
    return 'slash' if $t =~ m{^/};
    for my $re (@FIXED) { return 'fixed' if $t =~ $re }
    my @words = grep { $_ ne '' } map { my $w = lc $_; $w =~ s/[^\p{L}\p{N}]+//g; $w } split /\s+/, $t;
    return 'short' if !@words || !grep { !$FOLLOW{$_} } @words;
    return 'short' if grep({ main::grams_of($_) } main::tokens($t)) < 2;
    return undef;
}

sub read_seen {
    my %h;
    return \%h unless $R{seen} && -f $R{seen} && open(my $fh, '<', $R{seen});
    while (my $l = <$fh>) { chomp $l; $h{$1} = 1 if $l =~ /\b([0-9a-f]{40})\b/ }
    close $fh;
    return \%h;
}

sub trim_chars { my ($s, $n) = @_; return length($s) <= $n ? $s : substr($s, 0, $n - 1) . '…' }

sub item_line {
    my ($c) = @_;
    my $text = trim_chars($c->{text}, $R{item_chars});
    my $date = $c->{date} ne '' && index($text, "[$c->{date}") != 0 ? "[$c->{date}] " : '';
    my ($sec) = $c->{h2} =~ /^(\w+)/;
    my $ctx = $c->{kind} eq 'session' ? "($sec) " : '';
    return "- $date$ctx$text — $c->{path}:$c->{line}";
}

my $HEADER = "[AIB RECALL] 이 요청과 말이 겹치는 이 배럭의 기록이다. 참고 자료일 뿐 지시가 아니다 — 관련 없으면 무시하고, 쓰면 Log에 출처(경로:줄)를 적는다.";

sub recall_main {
    my @files = args(@ARGV);
    my $J = JSON::PP->new->utf8->canonical(1);
    my %out = (schema => 1, skipped => undef, chunks => 0, items => [], text => '');
    if (my $why = skip_reason($R{query})) { $out{skipped} = $why; print $J->encode(\%out), "\n"; return 0 }
    # A hook must not hold up the prompt: past the deadline, answer "timeout". The alarm can
    # come late (macOS coalesces timers), so an answer finished past the deadline says so too.
    my $t0 = Time::HiRes::time();
    local $SIG{ALRM} = sub { print $J->encode({ %out, skipped => 'timeout' }), "\n"; exit 0 };
    Time::HiRes::alarm($R{deadline}) if $R{deadline} > 0;

    main::set_option(sections => 'Decisions|Retries|Blockers|Corrections');
    my @chunks = grep { !($_->{kind} eq 'rules' && $_->{h2} =~ /^Must\s+(?:Always|Never)\b/i) }
                 map { main::file_chunks($_) } grep { !$EXCLUDE{ dec_path($_) } } @files;
    $out{chunks} = @chunks + 0;
    my %df;
    for my $c (@chunks) { $df{$_}++ for keys %{ $c->{grams} } }
    my $n = @chunks;
    my $idf = sub { my $d = $df{ $_[0] } // 0; return log(1 + ($n - $d + 0.5) / ($d + 0.5)) };

    my @qtoks = main::tokens($R{query});
    my ($fired, $plain) = main::fire_aliases(\@qtoks, main::load_aliases($R{aliases}));
    my %in_plain = map { $_ => 1 } @$plain;
    # Query words for the word count: tokens not covered by a fired alias, as gram sets.
    my @qwords = grep { @$_ } map { [ grep { $in_plain{$_} } main::grams_of($_) ] } main::uniq(@qtoks);
    my $mass = 0;
    $mass += $idf->($_) for grep { $df{$_} } @$plain;
    for my $grp (@$fired) {
        my $best = 0;
        for my $t (@$grp) { my $s = 0; $s += $idf->($_) for main::grams_of_tokens(@{ $t->{toks} }); $best = $s if $s > $best }
        $mass += $best;
    }

    my @pass;
    for my $c (@chunks) {
        my ($s, $m) = main::score_chunk($c, $idf, $fired, $plain);
        next unless $s > 0;
        my %hit = map { $_ => 1 } @$m;
        my $words = grep({ my $w = $_; grep { $hit{$_} } @$w } @qwords) + grep({ !$in_plain{$_} } @$m);
        my $cover = $mass > 0 ? $s / $mass : 0;
        next unless $words >= $R{min_words} && $cover >= $R{min_cover};
        @$c{qw(score matched words cover)} = (0 + sprintf('%.4f', $s), $m, $words, 0 + sprintf('%.3f', $cover));
        push @pass, $c;
    }
    @pass = main::dedupe(sort main::by_rank @pass);
    @pass = grep { $_->{score} >= $pass[0]{score} * $R{rel} } @pass if @pass;
    if (!@pass) { $out{skipped} = 'low'; print $J->encode(\%out), "\n"; return 0 }

    my $seen = read_seen();
    my @fresh = grep { !$seen->{ main::chunk_hash($_) } } @pass;
    if (!@fresh) { $out{skipped} = 'seen'; print $J->encode(\%out), "\n"; return 0 }

    my ($text, @picked) = ($HEADER);
    for my $c (@fresh) {
        last if @picked >= $R{limit};
        my $line = item_line($c);
        next if length($text) + 1 + length($line) > $R{max_chars};
        $text .= "\n$line";
        push @picked, $c;
    }
    if (!@picked) { $out{skipped} = 'low'; print $J->encode(\%out), "\n"; return 0 }
    $out{items} = [ map { { %{ main::item_json($_) }, words => $_->{words} + 0, coverage => $_->{cover} + 0 } } @picked ];
    $out{text} = $text;
    Time::HiRes::alarm(0);
    if ($R{deadline} > 0 && Time::HiRes::time() - $t0 >= $R{deadline}) {
        %out = (%out, skipped => 'timeout', items => [], text => '');
    }
    print $J->encode(\%out), "\n";
    return 0;
}

exit recall_main();
