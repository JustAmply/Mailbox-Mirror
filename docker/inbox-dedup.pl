#!/usr/bin/env perl
use strict;
use warnings;
use Mail::IMAPClient;

sub secret {
    open my $fh, '<', $_[0] or die "open $_[0]: $!\n";
    my $s = <$fh>;
    close $fh;
    die "empty secret $_[0]\n" unless defined $s;
    $s =~ s/\r?\n$//;
    return $s;
}

sub imap {
    my ($h, $p, $ssl, $u, $pw) = @_;
    my $tls = (!defined $ssl || $ssl eq '' || $ssl eq 'true') ? 1 : 0;
    my $port = ($p && $p ne '' ? int($p) : ($tls ? 993 : 143));
    my $delay = defined($ENV{INBOX_DEDUP_RETRY_DELAY}) ? int($ENV{INBOX_DEDUP_RETRY_DELAY}) : 3;
    my $err = '';
    for my $attempt (1 .. 2) {
        my $c = Mail::IMAPClient->new(
            Server   => $h,
            Port     => $port,
            Ssl      => $tls,
            User     => $u,
            Password => $pw,
            Uid      => 1,
            Timeout  => 30,
        );
        return $c if $c;
        $err = $@ // 'unknown error';
        sleep $delay if $attempt == 1 && $delay > 0;
    }
    die "IMAP connect $h failed: $err\n";
}

sub list_folders {
    my ($c) = @_;
    my @out;
    for my $l ($c->list(undef, '*')) {
        die "IMAP LIST failed\n" unless defined $l;
        $l =~ s/\r?\n$//;
        next unless $l =~ /^\*\s+LIST\s+\(([^)]*)\)\s+(?:"(?:\\.|[^"\\])*"|NIL|\S+)\s+(.+)$/i;
        my ($attr, $name) = ($1, $2);
        if ($name =~ /^"(.*)"$/) { ($name = $1) =~ s/\\(["\\])/$1/g; }
        push @out, [$attr, $name];
    }
    die "No folders in IMAP LIST response\n" unless @out;
    return @out;
}

sub fetch_headers {
    my ($client, $uids) = @_;
    my $headers = $client->parse_headers($uids, 'Message-Id');
    # A missing Message-ID yields an empty hash. A missing UID means FETCH was incomplete.
    die "Incomplete IMAP header fetch\n"
        unless $headers && !grep { !defined $headers->{$_} } @$uids;
    return $headers;
}

sub mid_of {
    my ($h) = @_;
    for my $k (keys %{$h || {}}) {
        next unless lc($k) eq 'message-id';
        my $v = $h->{$k}[0] // '';
        $v =~ s/^\s+|\s+$//g;
        return lc($v);
    }
    return '';
}

sub compact_uids {
    my @r;
    my ($s, $p);
    for my $u (sort { $a <=> $b } @_) {
        if (!defined $s) { $s = $p = $u; }
        elsif ($u == $p + 1) { $p = $u; }
        else { push @r, ($s == $p ? $s : "$s:$p"); $s = $p = $u; }
    }
    push @r, ($s == $p ? $s : "$s:$p") if defined $s;
    return join(',', @r);
}

die "Usage: $0 <passfile1> <passfile2>\n" unless @ARGV == 2;

my $c1 = imap($ENV{HOST1}, $ENV{PORT1}, $ENV{SSL1}, $ENV{USER1}, secret($ARGV[0]));
my ($inbox1) = map { $_->[1] } grep { lc($_->[1]) eq 'inbox' } list_folders($c1);
$c1->examine($inbox1 // 'INBOX') or die "examine host1 failed: $@\n";

local $@;
my @uids = (
    ($ENV{MAXAGE_DAYS} // '') ne ''
        ? $c1->sentsince(time() - 86400 * int($ENV{MAXAGE_DAYS}))
        : $c1->messages()
);
die "host1 search failed\n" if $@ || grep { !defined || !/^\d+$/ } @uids;
if (!@uids) { eval { $c1->logout }; print 'BEFORE 01-Jan-1970'; exit 0; }

my $h1 = fetch_headers($c1, \@uids);
eval { $c1->logout };
my %uid_mid = map { $_ => mid_of($h1->{$_}) } @uids;
my %need = map { $_ => 1 } grep { $_ ne '' && !/[\x00-\x1f\x7f]/ } values %uid_mid;
exit 0 unless %need;

# Avoid leaving the destination connection idle during a slow source scan.
my $c2 = imap($ENV{HOST2}, $ENV{PORT2}, $ENV{SSL2}, $ENV{USER2}, secret($ARGV[1]));
my @check = map { $_->[1] } grep { $_->[0] =~ /(?:^|\s)\\(?:All|Archive|Trash|Junk)(?:\s|$)/i } list_folders($c2);

my %seen;
for my $box (@check) {
    last if keys(%seen) == keys(%need);
    $c2->examine($box) or die "Destination EXAMINE failed\n";
    my @mids = grep { !$seen{$_} } sort keys %need;
    while (my @chunk = splice(@mids, 0, 10)) {
        my @terms = map { (my $e = $_) =~ s/([\\"])/\\$1/g; qq{HEADER Message-ID "$e"} } @chunk;
        my $q = pop @terms;
        $q = 'OR (' . pop(@terms) . ") ($q)" while @terms;
        my @hits = $c2->search($q);
        # Mail::IMAPClient returns (undef) on failure and () for a valid miss.
        if (grep { !defined } @hits) {
            @hits = ();
            for my $m (@chunk) {
                (my $e = $m) =~ s/([\\"])/\\$1/g;
                my @one = $c2->search(qq{HEADER Message-ID "$e"});
                die "Destination SEARCH failed\n" if grep { !defined } @one;
                push @hits, @one;
            }
        }
        next unless @hits;
        my $h2 = fetch_headers($c2, \@hits);
        for my $u (@hits) { my $m = mid_of($h2->{$u}); $seen{$m} = 1 if $need{$m}; }
    }
}
eval { $c2->logout };

my @keep = grep { $uid_mid{$_} eq '' || !$seen{$uid_mid{$_}} } @uids;
exit 0 if @keep == @uids;
print @keep ? 'UID ' . compact_uids(@keep) : 'BEFORE 01-Jan-1970';
