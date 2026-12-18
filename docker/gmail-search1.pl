#!/usr/bin/env perl
use strict;
use warnings;
use Mail::IMAPClient;

sub read_secret {
    my ($path) = @_;
    open my $fh, '<', $path or die "Failed to open password file $path: $!\n";
    my $secret = <$fh>;
    close $fh;
    die "Empty password file $path\n" unless defined $secret;
    $secret =~ s/\r?\n$//;
    return $secret;
}

sub connect_imap {
    my ($host, $port, $ssl, $user, $password) = @_;
    my $use_ssl = (!defined($ssl) || $ssl eq '' || $ssl eq 'true') ? 1 : 0;
    my $resolved_port = (defined($port) && $port ne '') ? int($port) : ($use_ssl ? 993 : 143);
    my $client = Mail::IMAPClient->new(
        Server   => $host,
        Port     => $resolved_port,
        Ssl      => $use_ssl,
        User     => $user,
        Password => $password,
        Uid      => 1,
        Timeout  => 30,
    ) or die "IMAP connection to $host failed: $@\n";
    return $client;
}

sub parse_list_entry {
    my ($line) = @_;
    return unless defined $line;
    $line =~ s/\r?\n$//;
    return unless $line =~ /^\*\s+LIST\s+\(([^)]*)\)\s+(?:"(?:\\.|[^"\\])*"|NIL|\S+)\s+(.+)$/i;
    my ($attrs, $name) = ($1, $2);
    if ($name =~ /^"(.*)"$/) {
        $name = $1;
        $name =~ s/\\(["\\])/$1/g;
    }
    return ($attrs, $name);
}

sub normalize_mid {
    my ($value) = @_;
    return '' unless defined $value;
    $value =~ s/^\s+|\s+$//g;
    return lc($value);
}

sub extract_header_mid {
    my ($headers) = @_;
    return '' unless ref($headers) eq 'HASH';
    for my $key (keys %{$headers}) {
        next unless lc($key) eq 'message-id';
        my $values = $headers->{$key};
        if (ref($values) eq 'ARRAY' && @{$values}) {
            return normalize_mid($values->[0]);
        }
    }
    return '';
}

sub find_matching_mids_in_folder {
    my ($imap, $folder, $target_mids) = @_;
    my %found;
    return \%found unless %{$target_mids};
    return \%found unless $imap->examine($folder);

    my @searchable;
    for my $mid (sort keys %{$target_mids}) {
        next if $mid eq '' || $mid =~ /[\x00-\x1f\x7f]/;
        push @searchable, $mid;
    }

    my $chunk_size = 10;
    for (my $offset = 0; $offset < @searchable; $offset += $chunk_size) {
        my $end = $offset + $chunk_size - 1;
        $end = $#searchable if $end > $#searchable;
        my @chunk = @searchable[$offset .. $end];

        my @terms;
        for my $mid (@chunk) {
            my $escaped = $mid;
            $escaped =~ s/\\/\\\\/g;
            $escaped =~ s/"/\\"/g;
            push @terms, qq{HEADER Message-ID "$escaped"};
        }

        my $query = pop @terms;
        while (@terms) {
            $query = 'OR (' . pop(@terms) . ") ($query)";
        }

        my @matched_uids = $imap->search($query);
        if ($@) {
            # Fallback to single-term searches if a server rejects nested OR syntax.
            @matched_uids = ();
            for my $mid (@chunk) {
                my $escaped = $mid;
                $escaped =~ s/\\/\\\\/g;
                $escaped =~ s/"/\\"/g;
                my @single = $imap->search(qq{HEADER Message-ID "$escaped"});
                push @matched_uids, @single unless $@;
            }
        }
        next unless @matched_uids;

        my $parsed = $imap->parse_headers(\@matched_uids, 'Message-Id') || {};
        for my $uid (@matched_uids) {
            my $mid = extract_header_mid($parsed->{$uid});
            $found{$mid} = 1 if $mid ne '' && $target_mids->{$mid};
        }
    }

    return \%found;
}

sub compact_uid_set {
    my @uids = sort { $a <=> $b } @_;
    my @ranges;
    my ($start, $prev);
    for my $uid (@uids) {
        if (!defined $start) {
            $start = $prev = $uid;
        } elsif ($uid == $prev + 1) {
            $prev = $uid;
        } else {
            push @ranges, ($start == $prev ? "$start" : "$start:$prev");
            $start = $prev = $uid;
        }
    }
    push @ranges, ($start == $prev ? "$start" : "$start:$prev") if defined $start;
    return join(',', @ranges);
}

die "Usage: $0 <passfile1> <passfile2>\n" unless @ARGV == 2;
my ($passfile1, $passfile2) = @ARGV;

my $imap2 = connect_imap(
    $ENV{HOST2}, $ENV{PORT2}, $ENV{SSL2}, $ENV{USER2}, read_secret($passfile2)
);

my ($all_mail_folder, @extra_check_folders);
for my $line ($imap2->list(undef, '*')) {
    my ($attrs, $name) = parse_list_entry($line);
    next unless defined $name;
    if ($attrs =~ /(?:^|\s)\\All(?:\s|$)/i) {
        $all_mail_folder //= $name;
    } elsif ($attrs =~ /(?:^|\s)\\(?:Trash|Junk)(?:\s|$)/i) {
        push @extra_check_folders, $name;
    }
}

if (!defined $all_mail_folder) {
    eval { $imap2->logout };
    exit 0;
}

my $imap1 = connect_imap(
    $ENV{HOST1}, $ENV{PORT1}, $ENV{SSL1}, $ENV{USER1}, read_secret($passfile1)
);

my $inbox1 = 'INBOX';
for my $line ($imap1->list(undef, '*')) {
    my (undef, $name) = parse_list_entry($line);
    if (defined($name) && lc($name) eq 'inbox') {
        $inbox1 = $name;
        last;
    }
}

$imap1->examine($inbox1) or die "Failed to examine host1 $inbox1: $@\n";

my @candidate_uids;
if (defined($ENV{MAXAGE_DAYS}) && $ENV{MAXAGE_DAYS} ne '') {
    my $cutoff = time() - (86400 * int($ENV{MAXAGE_DAYS}));
    @candidate_uids = $imap1->sentsince($cutoff);
    die "Host1 SENTSINCE failed: $@\n" if $@;
} else {
    @candidate_uids = $imap1->messages();
    die "Host1 MESSAGES failed: $@\n" if $@;
}

@candidate_uids = grep { defined($_) && /^\d+$/ } @candidate_uids;
if (!@candidate_uids) {
    eval { $imap1->logout };
    eval { $imap2->logout };
    print 'BEFORE 01-Jan-1970';
    exit 0;
}

my $parsed1 = $imap1->parse_headers(\@candidate_uids, 'Message-Id') || {};
eval { $imap1->logout };

my %uid_mid;
my %candidate_mids;
for my $uid (@candidate_uids) {
    my $mid = extract_header_mid($parsed1->{$uid});
    $uid_mid{$uid} = $mid;
    $candidate_mids{$mid} = 1 if $mid ne '';
}

if (!%candidate_mids) {
    eval { $imap2->logout };
    exit 0;
}

my %skip_mids;
for my $folder ($all_mail_folder, @extra_check_folders) {
    my $found = find_matching_mids_in_folder($imap2, $folder, \%candidate_mids);
    @skip_mids{keys %{$found}} = values %{$found};
}

if (($ENV{SYNC_FLAGS} // 'true') ne 'false' && %skip_mids) {
    my $in_inbox = find_matching_mids_in_folder($imap2, 'INBOX', \%skip_mids);
    delete @skip_mids{keys %{$in_inbox}};
}

eval { $imap2->logout };

my @keep_uids = grep { $uid_mid{$_} eq '' || !$skip_mids{ $uid_mid{$_} } } @candidate_uids;
if (@keep_uids == @candidate_uids) {
    exit 0;
}

if (!@keep_uids) {
    print 'BEFORE 01-Jan-1970';
} else {
    print 'UID ' . compact_uid_set(@keep_uids);
}
exit 0;
