#!/usr/bin/env perl
# aib items (1.17): marked lines of the session records, joined by @ID, plus what is known
# of each session. Reads only; run in the barrack's folder by scripts/items.sh.
# Design: docs/rfcs/v1.17-items.md. Core modules only.
use strict;
use warnings;
use utf8;
use File::Basename qw(dirname);
use Digest::SHA qw(sha1_hex);
use Encode qw(encode decode);
use JSON::PP;
use POSIX qw(strftime);
use Time::Local qw(timelocal);
require(dirname(__FILE__) . '/handoff-rank.pl');   # parse_bullets, read_file_text, norm_text

my $SECTIONS  = qr/^(?:Log|Decisions|Blockers)\b/;
my $STAMP     = qr/\[(?:(?:(\d{4})-)?(\d\d)-(\d\d) )?(\d\d):(\d\d)\]/;
my $MARK      = qr/\[(ask|answer|result|gap|stop)(?:\s+@([0-9a-z]+))?\]/i;
my $MAX_BYTES = 4 * 1024 * 1024;
my $BACKWARDS = 6 * 3600;   # an earlier clock time than this much before the last one: the next day
my @ISSUES;

sub issue { push @ISSUES, { source => $_[0], reason => $_[1] }; return }
sub short_id { return substr(sha1_hex(encode('UTF-8', join("\n", @_))), 0, 7) }
sub iso { return defined $_[0] ? strftime('%Y-%m-%dT%H:%M', localtime $_[0]) : undef }
sub regular { return -f $_[0] && !-l $_[0] }

sub epoch {
    my ($y, $m, $d, $h, $min) = @_;
    return eval { timelocal(0, $min, $h, $d, $m - 1, $y) };
}

# The header's own fields: top-level bullets before the first section, as aib reads them.
sub header {
    my ($bullets) = @_;
    my %f;
    for my $b (@$bullets) {
        next if $b->{parent} || $b->{h2} ne '';
        next unless $b->{text} =~ /^\*\*([A-Za-z]+)(?:\*\*:|:\*\*)\s*(.*?)\s*$/s;
        my ($name, $value) = ($1, $2);
        $value =~ s/\s*\n\s*/ /g;
        $f{$name} //= $value;
    }
    for my $k (keys %f) { delete $f{$k} if $f{$k} =~ /^\((?:pending|없음)\)$/ || $f{$k} eq '' }
    return \%f;
}

# When a line says it was written. A bare [HH:MM] takes the running date of its section;
# a clock that goes back a long way has passed midnight.
sub stamp {
    my ($text, $run, $start) = @_;
    return undef unless $$text =~ s/^$STAMP\s*//;
    my ($y, $m, $d, $h, $min) = ($1, $2, $3, $4, $5);
    my $base = $$run // $start // return undef;
    my @b = localtime $base;
    my $t;
    if (defined $m) {
        $y //= $b[5] + 1900;
        $t = epoch($y, $m, $d, $h, $min) // return undef;
        $t = epoch($y + 1, $m, $d, $h, $min) if !defined $1 && $t < ($start // $t) - 180 * 86400;
    } else {
        $t = epoch($b[5] + 1900, $b[4] + 1, $b[3], $h, $min) // return undef;
        if ($t < $base - $BACKWARDS) { my @n = localtime($t + 26 * 3600); $t = epoch($n[5] + 1900, $n[4] + 1, $n[3], $h, $min) }
    }
    $$run = $t;
    return $t;
}

sub read_session {
    my ($path) = @_;
    my ($sid) = $path =~ m{([^/]+)\.md$} or return;
    if (-s $path > $MAX_BYTES) { issue($path, 'too large to read'); return }
    my $text = read_file_text($path);
    if (!defined $text) { issue($path, 'cannot be read'); return }
    my @bullets = parse_bullets([split /\r?\n/, $text, -1], 'other');
    my $head = header(\@bullets);
    my $start = ($head->{Started} // '') =~ /(\d{4})-(\d\d)-(\d\d)(?: (\d\d):(\d\d))?/ ? epoch($1, $2, $3, $4 // 0, $5 // 0) : undef;
    my (%run, %kids, @records, $last);
    for my $b (@bullets) {
        if ($b->{parent}) { my $t = $b->{text}; $t =~ s/\s+/ /g; push @{ $kids{ $b->{parent} } }, $t; next }
        next unless $b->{h2} =~ $SECTIONS;
        my $line = $b->{text}; $line =~ s/\s+/ /g; $line =~ s/ $//;
        my $at = stamp(\$line, \$run{ $b->{h2} }, $start);
        $last = { text => $line, at => iso($at) } if $b->{h2} =~ /^Log\b/ && $line ne '';
        next unless $line =~ s/^$MARK\s*//;
        my ($kind, $ref) = (lc $1, defined $2 ? lc $2 : undef);
        next if $line eq '';
        push @records, { id => short_id($sid, $kind, norm_text($line)), kind => $kind, text => $line, at => $at, session => $sid,
                         source => "$path:$b->{line}", ref => $ref, bullet => $b, start => $start // 0, line => $b->{line} };
    }
    $_->{details} = $kids{ delete $_->{bullet} } // [] for @records;
    return { id => $sid, path => $path, head => $head, start => $start, last => $last, records => \@records,
             mtime => (stat $path)[9], revision => substr(sha1_hex(encode('UTF-8', $text)), 0, 7) };
}

# --- Items: records joined by @ID, and by nothing else ---------------------------------
sub when { return $_[0]{at} // $_[0]{start} }
sub by_time { return when($a) <=> when($b) || $a->{session} cmp $b->{session} || $a->{line} <=> $b->{line} }

sub link_records {
    my %by;
    my @all = grep { my $r = $_; !$by{ $r->{id} } && ($by{ $r->{id} } = $r) } @_;   # the same line twice is one record
    for my $r (@all) {
        next unless defined $r->{ref};
        my $to = $by{ $r->{ref} };
        if (!$to || $to == $r) { issue($r->{source}, "no record \@$r->{ref}"); next }
        $r->{to} = $to;
    }
    my %tree;
    for my $r (@all) {
        my ($root, %seen) = ($r);
        while ($root->{to} && !$seen{ $root->{id} }++) { $root = $root->{to} }
        if ($root->{to}) { issue($r->{source}, 'records refer to each other in a circle'); $root = $r }
        push @{ $tree{ $root->{id} } }, $r;
    }
    return map { [$by{$_}, sort by_time @{ $tree{$_} }] } keys %tree;
}

sub item {
    my ($root, @records) = @_;
    my %closed;
    for my $r (@records) { $closed{ $r->{to}{id} } = 1 if $r->{to} && $r->{kind} =~ ($r->{to}{kind} eq 'ask' ? qr/^(?:answer|stop|ask)$/ : qr/^(?:answer|stop|result)$/) }
    my ($stopped) = reverse grep { $_->{kind} eq 'stop' && ($_ == $root || ($_->{to} && $_->{to} == $root)) } @records;
    my $open = sub { my ($kind) = @_; return [map { $_->{id} } grep { $_->{kind} eq $kind && !$closed{ $_->{id} } && !($stopped && when($_) <= when($stopped)) } @records] };
    my ($asks, $gaps) = ($open->('ask'), $open->('gap'));
    my ($main) = reverse grep { $_->{kind} ne 'gap' && $_->{kind} ne 'ask' } @records;
    my $state = @$asks ? 'ask' : !$main ? ($root->{kind} eq 'gap' && !@$gaps ? 'result' : 'gap')
              : { answer => 'answered', result => 'result', stop => 'stopped' }->{ $main->{kind} };
    my $shown = @$asks ? (grep { $_->{id} eq $asks->[-1] } @records)[0] : $root;
    return { id => $root->{id}, state => $state, text => $shown->{text}, details => $shown->{details}, origin => 'agent',
             at => iso($records[-1]{at}), session => $shown->{session}, source => $shown->{source}, open_asks => $asks, open_gaps => $gaps,
             revision => short_id(map { $_->{id} } @records), sort_at => when($records[-1]),
             records => [map { my $r = $_; +{ (map { $_ => $r->{$_} } qw(id kind text details session source)), at => iso($r->{at}), ref => $r->{to} ? $r->{to}{id} : undef } } @records] };
}

# --- Sessions: who said what -------------------------------------------------------------
sub side_json {
    my ($path) = @_;
    return undef unless regular($path) && -s $path <= 256 * 1024;
    my $v = eval { JSON::PP->new->utf8->decode(do { open my $fh, '<:raw', $path or die; local $/; <$fh> }) };
    if (ref $v ne 'HASH') { issue($path, 'not readable as JSON'); return undef }
    return $v;
}

sub same { return ($_[0] // '') eq ($_[1] // '') }
sub same_run { my ($a, $b) = @_; return !grep { !same($a->{$_}, $b->{$_}) } qw(at command result exit seconds) }

sub cross {
    my ($s, $run) = @_;
    my $c = side_json("sessions/.checks/$s->{id}.json") or return undef;
    return undef unless same($c->{session_id}, $s->{id}) && ($c->{verdict} // '') =~ /^(?:met|not_met|unclear)$/;
    my $h = $s->{head};
    my $stale = !same($c->{done}, $h->{Done}) || !same($c->{check}, $h->{Check}) || (same($c->{status}, 'active') && !same($h->{Status}, 'active'));
    if ($run && !$stale) {
        $stale = !exists $c->{run} ? ($run->{at} // '') ge ($c->{at} // '') : !$c->{run} || !same_run($c->{run}, $run);   # before 1.16.1: by time
    }
    return { origin => 'reviewer', by => $c->{by}, at => $c->{at}, verdict => $c->{verdict}, summary => $c->{summary}, stale => $stale ? JSON::PP::true : JSON::PP::false };
}

sub check_field {
    my ($check, $run) = @_;
    return undef unless defined $check;
    my ($after) = $check =~ /.*→\s*(.*)$/s;
    my $word = defined $after ? ($after =~ /^(통과|실패|생략|미실시)/ ? $1 : substr($after, 0, 24)) : undef;
    return { text => $check, result => $word, origin => $run && defined $run->{check_line} && $run->{check_line} eq $check ? 'aib_run' : 'agent' };
}

# The hook's last word on each session, and whether that process still runs (one ps).
sub live_states {
    my %live;
    for my $sid (@_) {
        my $l = side_json("sessions/.live/$sid.status") or next;
        $live{$sid} = $l if ($l->{state} // '') =~ /^[a-z_]+$/ && ($l->{pid} // '') =~ /^\d+$/;
    }
    my %started;
    my $pids = join(',', map { $_->{pid} } values %live);
    if ($pids ne '') { for (qx{LC_ALL=C ps -o pid=,lstart= -p $pids 2>/dev/null}) { my ($p, @t) = split; $started{$p} = "@t" } }
    return { map { my $l = $live{$_}; my $now = $started{ $l->{pid} };
        $_ => { origin => 'hook', state => $l->{state}, at => iso($l->{ts}), ts => $l->{ts},
                running => defined $now && (!$l->{lstart} || $l->{lstart} eq $now) ? JSON::PP::true : JSON::PP::false } } keys %live };
}

sub session {
    my ($s, $live) = @_;
    my $h = $s->{head};
    my $run = side_json("sessions/.checks/runs/$s->{id}.json");
    $run = undef if $run && !(same($run->{schema}, 1) && same($run->{session_id}, $s->{id}));
    return { id => $s->{id}, source => $s->{path}, client => $h->{Client}, started => $h->{Started}, ended => $h->{Ended}, status => $h->{Status},
             task => $h->{Task}, done => $h->{Done}, continues => $h->{Continues}, last => $s->{last}, revision => $s->{revision}, changed => iso($s->{mtime}),
             check => check_field($h->{Check}, $run), cross => cross($s, $run), live => $live,
             run => $run && { origin => 'aib_run', map { $_ => $run->{$_} } qw(at command result exit seconds) } };
}

sub main_items {
    my ($days, @paths) = @_;
    my $cutoff = time - $days * 86400;
    my @sessions = grep { defined } map { read_session($_) } grep { regular($_) } @paths;
    my @items = sort { $b->{sort_at} <=> $a->{sort_at} || $a->{id} cmp $b->{id} } map { item(@$_) } link_records(sort by_time map { @{ $_->{records} } } @sessions);
    @items = grep { $_->{sort_at} >= $cutoff || @{ $_->{open_asks} } } @items;   # an open question does not age out
    delete $_->{sort_at} for @items;
    my @recent = sort { $b->{mtime} <=> $a->{mtime} || $a->{id} cmp $b->{id} } grep { $_->{mtime} >= $cutoff } @sessions;
    my $linked = !-l 'sessions/.checks' && !-l 'sessions/.live' && !-l 'sessions/.checks/runs';
    issue('sessions', 'a linked .checks or .live folder was not read') unless $linked;
    my $live = $linked ? live_states(map { $_->{id} } @recent) : {};
    no warnings 'redefine';
    local *side_json = sub { return undef } unless $linked;
    my $out = { schema => 1, as_of => iso(time), items => \@items, sessions => [map { session($_, $live->{ $_->{id} }) } @recent], issues => \@ISSUES };
    print JSON::PP->new->utf8->canonical(1)->encode($out), "\n";
    return 0;
}

exit main_items(@ARGV) unless caller;
1;
