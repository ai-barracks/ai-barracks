#!/usr/bin/perl
# Helpers of `aib git auto` (docs/rfcs/v1.20-git-auto.md) that bash cannot do safely:
#   run <seconds> <out> -- <argv>     a program with a time limit, none of aib's locks inherited (124: cut off)
#   flock <fd> <seconds>              the kernel's lock on an open file (1: somebody has it)
#   names                             NUL separated paths on stdin, in the work tree: what must not be committed
#   scan-tree <old> <new>             what a commit from <old> to <new> would add
#   scan-range <remote> <local> <max> what a push would send, every commit of it
#   settle <old> <new> <prefix>       fingerprint of the change without the session records ("-": nothing else)
#   lock-index <index.lock> <token>   git's own lock, made only when there is none
#   put-index <new> <index>           the new index in place of the old one
#   wt <base> <folder> <commit|push> <ack>  why WatchTower's work holds this back, or nothing
# names and the scans print {"reason":…,"files":[…]} and exit 3 when something was found. A found value
# is never printed: only the file and the rule.
use strict; use warnings;
use Fcntl qw(:DEFAULT :flock :mode);
use Errno qw(EWOULDBLOCK EINTR EEXIST);
use JSON::PP; use Digest::SHA qw(sha256_hex); use IPC::Open2; use IO::Handle;

my $MAX_BYTES = 10 * 1024 * 1024;
my @RULES = (
    ['private-key', qr/-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY(?: BLOCK)?-----(?:\s|\\[nr]|[A-Za-z-]+: [^\n]*\n)*[A-Za-z0-9+\/]{20}/],
    ['aws-key', qr/\b(?:AKIA|ASIA)[A-Z0-9]{16}\b(?<!EXAMPLE)/],
    ['github-token', qr/\b(?:gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{50,})/],
    ['gitlab-token', qr/\bglpat-[A-Za-z0-9_-]{20,}/],
    ['anthropic-key', qr/\bsk-ant-[A-Za-z0-9_-]{24,}/],
    ['openai-key', qr/\bsk-(?!ant-)(?=[A-Za-z_-]*[0-9])(?=[a-z0-9_-]*[A-Z])[A-Za-z0-9_-]{32,}/],
    ['slack-token', qr/\bxox[abeprs]-[A-Za-z0-9-]{20,}/],
    ['google-key', qr/\bAIza[A-Za-z0-9_-]{35}/],
    ['stripe-key', qr/\b[sr]k_live_[A-Za-z0-9]{20,}/],
    ['npm-token', qr/\bnpm_[A-Za-z0-9]{36}\b/],
);

sub name_rule {
    my ($path, $head) = @_;
    (my $n = lc $path) =~ s{.*/}{}s;
    return 'env-file' if $n =~ /^\.env(?:\..+)?$/ && $n !~ /\.(?:example|sample|template)$/;
    return 'key-file' if $n =~ /\.(?:pem|p12|pfx|ppk|keystore|jks)$/;
    return 'key-file' if $n =~ /\.key$/ && $head->() !~ /^PK/;    # a Keynote document is a zip
    return 'key-file' if $n =~ /^id_(?:rsa|dsa|ecdsa|ed25519)(?:_sk)?$/;
    return 'credentials' if $n =~ /^(?:credentials(?:\..*)?|client_secret.*\.json|service[-_]?account.*\.json|\.netrc|\.pypirc|\.git-credentials)$/;
    return undef;
}

sub secrets { my ($text) = @_; my %s;
    for my $r (@RULES) { while ($$text =~ /($r->[1])/g) { $s{"$r->[0]\0$1"} = $r->[0] } }
    return \%s;
}

sub finish { my ($found) = @_;     # [reason, "file (rule)"]…
    exit 0 unless @$found;
    my %seen; my $reason = (grep { $_->[0] eq 'sensitive' } @$found) ? 'sensitive' : $found->[0][0];
    my @files = grep { !$seen{$_}++ } map { $_->[1] } @$found;
    my $n = @files; @files = (@files[0 .. 19], '… ' . ($n - 20) . ' more') if $n > 20;
    utf8::decode($_) for @files;
    print JSON::PP->new->utf8->canonical->encode({reason => $reason, files => \@files}), "\n";
    exit 3;
}

sub git_out { open(my $p, '-|', 'git', @_) or exit 2; binmode $p; local $/; my $o = <$p>; close($p) or exit 2; return defined $o ? $o : ''; }

# ([old mode, new mode, old blob, new blob, status, path]…)
sub changes {
    my @f = split /\0/, git_out('diff-tree', '-r', '-z', '--raw', '--no-renames', '--no-abbrev', '--no-commit-id', @_); my @c;
    while (@f) { my ($meta, $path) = splice(@f, 0, 2); $meta =~ s/^:// or exit 2; push @c, [split(/ /, $meta), $path] }
    return @c;
}

my ($to, $from, $pid, %size, %held);
sub blob {     # a reference to its bytes; undef: larger than the limit
    my ($id) = @_;
    $pid ||= open2($from, $to, 'git', 'cat-file', '--batch');
    binmode $from;
    unless (defined $size{$id}) { my $s = git_out('cat-file', '-s', $id); chomp $s; $size{$id} = $s }
    return undef if $size{$id} > $MAX_BYTES;
    print {$to} "$id\n"; $to->flush;
    my $h = <$from>; exit 2 unless defined $h && $h =~ /^\S+ blob (\d+)$/;
    my ($n, $b, $got) = ($1, '', 0);
    while ($got < $n + 1) { my $r = read($from, $b, $n + 1 - $got, $got); exit 2 unless $r; $got += $r }
    chop $b; return \$b;
}
sub held { my ($id) = @_; return $held{$id} ||= do { my $b = blob($id); $b ? secrets($b) : {} } }

# What is wrong with one change: ([reason, rule]…)
sub wrong { my ($c, $links) = @_; my ($om, $nm, $old, $new, $st, $path) = @$c;
    return () if $st eq 'D';
    return $links ? ['nested_repo', 'repository'] : () if $nm eq '160000';
    my $b = blob($new) or return ['too_large', 'over 10 MB'];
    my @w; my $rule = name_rule($path, sub { substr($$b, 0, 2) }); push @w, ['sensitive', $rule] if $rule;
    my $now = held($new); my $before = $old =~ /^0+$/ || $om eq '160000' ? {} : held($old);
    my %r = map { $now->{$_} => 1 } grep { !$before->{$_} } keys %$now;
    return (@w, map { ['sensitive', $_] } sort keys %r);
}

my %do;
$do{run} = sub { my ($t, $out, undef, @cmd) = @_;
    my $kid = fork; exit 127 unless defined $kid;
    if (!$kid) {
        setpgrp(0, 0); open(STDIN, '<', '/dev/null'); open(STDOUT, '>', $out) or exit 127; open(STDERR, '>&', \*STDOUT);
        require POSIX; POSIX::close($_) for 3 .. 63;
        exec { $cmd[0] } @cmd or exit 127;
    }
    my $cut = 0;
    my $stop = sub { kill('TERM', -$kid); sleep 2; kill('KILL', -$kid) };
    local $SIG{ALRM} = sub { $cut = 1; $stop->() };
    local $SIG{TERM} = sub { $stop->(); exit 143 }; local $SIG{INT} = $SIG{TERM}; local $SIG{HUP} = $SIG{TERM};
    alarm $t; 1 while waitpid($kid, 0) == -1 && $! == EINTR; my $s = $?; alarm 0;
    exit($cut ? 124 : $s & 127 ? 128 + ($s & 127) : $s >> 8);
};
$do{flock} = sub { my ($fd, $wait) = @_; require Time::HiRes;
    open(my $f, ">&=", $fd) or exit 2; my $end = Time::HiRes::time() + $wait;
    until (flock($f, LOCK_EX | LOCK_NB)) {
        exit 2 unless $! == EWOULDBLOCK || $! == EINTR;
        exit 1 if Time::HiRes::time() >= $end; Time::HiRes::sleep(0.05);
    }
};
$do{names} = sub { binmode STDIN; local $/ = "\0"; my @found;
    while (my $p = <STDIN>) { chomp $p; next unless length $p;
        if ($p =~ s{/$}{}) { push @found, ['nested_repo', "$p (repository)"]; next }
        my @s = lstat $p or next;            # deleted: nothing goes in
        my $rule = name_rule($p, sub { open(my $f, '<:raw', $p) or return ''; read($f, my $h, 2); defined $h ? $h : '' });
        push @found, ['sensitive', "$p ($rule)"] if $rule;
        push @found, ['too_large', "$p (over 10 MB)"] if S_ISREG($s[2]) && $s[7] > $MAX_BYTES;
    }
    finish(\@found);
};
$do{'scan-tree'} = sub { my @found;
    for my $c (changes(@_)) { push @found, map { [$_->[0], "$c->[5] ($_->[1])"] } wrong($c, 1) }
    finish(\@found);
};
$do{'scan-range'} = sub { my ($r, $s, $max) = @_;
    my @commits = split /\n/, git_out('rev-list', '--parents', "$r..$s");
    finish([['too_many', scalar(@commits) . ' commits']]) if @commits > $max;
    my @found;
    for (@commits) { my ($c, @p) = split / /; my %n; my $short = substr($c, 0, 9);
        # New in a merge is what no parent had.
        for my $from (@p ? @p : undef) {
            my %once;
            for my $ch ($from ? changes($from, $c) : changes('--root', $c)) {
                $once{"$_->[0]\0$ch->[5] ($_->[1])"} = 1 for wrong($ch, 0);
            }
            $n{$_}++ for keys %once;
        }
        push @found, map { [split /\0/, $_, 2] } grep { $n{$_} == (@p || 1) } sort keys %n;
        my $m = git_out('log', '-1', '--format=%B', $c);
        my $s = secrets(\$m); my %r = map { $_ => 1 } values %$s;
        push @found, map { ['sensitive', "commit $short message ($_)"] } sort keys %r;
    }
    finish(\@found);
};
$do{settle} = sub { my ($old, $new, $prefix) = @_; my $at = length $prefix ? "$prefix/" : '';
    my @c = grep { $_->[5] !~ m{^\Q$at\E(?:sessions/|SESSIONS\.md$)} } changes($old, $new);
    print @c ? sha256_hex(join("\0", map { @$_ } @c)) : '-', "\n";
};
$do{'lock-index'} = sub { my ($lock, $token) = @_;
    # Never there without the token: killed in between, nobody could tell whose it is.
    my $tmp = "$lock.aib-auto"; unlink $tmp;
    sysopen(my $f, $tmp, O_WRONLY | O_CREAT | O_EXCL, 0644) or exit 2;
    print {$f} "$token\n" or exit 2; close($f) or exit 2;
    my $ok = link($tmp, $lock); my $there = $! == EEXIST; unlink $tmp;
    exit 0 if $ok; exit 1 if $there;
    sysopen($f, $lock, O_WRONLY | O_CREAT | O_EXCL, 0644) or exit 1;      # a disk without hard links
    print {$f} "$token\n"; close($f) or exit 2;
};
$do{'put-index'} = sub { my ($new, $index) = @_; my $tmp = "$index.aib-auto";
    my @s = stat $index or exit 2; unlink $tmp;
    open(my $i, '<:raw', $new) or exit 2; sysopen(my $o, $tmp, O_WRONLY | O_CREAT | O_EXCL, 0600) or exit 2; binmode $o;
    while (1) {
        my $n = read($i, my $b, 1 << 20); exit 2 unless defined $n;       # an error is not the end of the file
        last unless $n; print {$o} $b or exit 2;
    }
    $o->flush && $o->sync or exit 2; close($o) or exit 2; chmod($s[2] & 07777, $tmp);
    rename($tmp, $index) or exit 2;
};
$do{wt} = sub { my ($base, $folder, $kind, $ack) = @_;
    exit 0 unless -d $base;
    my $dir = "$base/occupancy";
    if (!-d $dir) { my @t = glob_dir("$base/tasks"); print "wt_unknown\n" if @t; exit 0 }
    my $why = '';
    for my $f (grep { /\.json$/ } glob_dir($dir)) {
        my $j = eval { open(my $h, '<:raw', "$dir/$f") or die; local $/; decode_json(<$h>) };
        my $ok = ref $j eq 'HASH' && ($j->{schema} || 0) == 1 && defined $j->{folder} && ($j->{phase} || '') =~ /^(?:running|grading|waiting|paused|done|stopped)$/;
        if (!$ok) { next unless -e "$dir/$f"; print "wt_unknown\n"; exit 0 }
        my $o = $j->{folder}; utf8::encode($o) if utf8::is_utf8($o); s{/+$}{} for $o, $folder;
        next unless "$o/" =~ m{^\Q$folder\E/} || "$folder/" =~ m{^\Q$o\E/};
        if ($j->{phase} !~ /^(?:done|stopped)$/) { $why = 'wt_busy' }
        elsif ($kind eq 'push') { my $end = $j->{ended_at}; $end = (stat "$dir/$f")[9] || time unless defined $end; $why ||= 'wt_unreviewed' if $end > $ack }
    }
    print "$why\n" if $why;
};
sub glob_dir { opendir(my $d, $_[0]) or return (); return grep { !/^\./ } readdir $d }

my $cmd = shift @ARGV; exit 2 unless defined $cmd && $do{$cmd};
$do{$cmd}->(@ARGV); exit 0;
