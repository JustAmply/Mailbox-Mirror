package MailboxMirror::FolderCheckpoints;

use strict;
use warnings;
use Digest::SHA qw(sha256_hex);
use File::Basename qw(dirname);
use File::Temp ();
use JSON::PP qw(decode_json encode_json);

sub new {
    my ($class, $file, $version, $sync) = @_;
    return unless length $file;
    return if $sync->{synclabels} || $sync->{resynclabels};

    return unless $sync->{imap1}->has_capability('CONDSTORE')
        && $sync->{imap2}->has_capability('CONDSTORE');

    for my $imap ($sync->{imap1}, $sync->{imap2}) {
        $imap->_imap_command('ENABLE CONDSTORE') if $imap->has_capability('ENABLE');
    }

    my $prior = {};
    if (open my $input, '<', $file) {
        local $/;
        my $decoded = eval { decode_json(<$input> // '') };
        $prior = $decoded if ref $decoded eq 'HASH';
    }

    my @connection_settings = map { $sync->{$_} // '' }
        qw(host1 port1 user1 ssl1 tls1 host2 port2 user2 ssl2 tls2);
    my $identity = sha256_hex(encode_json([1, $version, @connection_settings]));
    return bless { file => $file, identity => $identity, prior => $prior, current => {} }, $class;
}

sub _select_revision {
    my ($response) = @_;
    # Keep both the message count and UID state alongside the server's mod-sequence.
    my $reply = join "\n", @$response;
    return if $reply =~ /^\* OK \[NOMODSEQ\]/mi;

    # Keep MODSEQ as a string. Servers can return unsigned 64-bit values.
    my ($messages) = $reply =~ /^\* ([0-9]+) EXISTS\b/mi;
    return unless defined $messages;
    my @values = ($messages);
    for my $field (qw(UIDVALIDITY UIDNEXT HIGHESTMODSEQ)) {
        my ($value) = $reply =~ /^\* OK \[\Q$field\E ([1-9][0-9]*)\]/mi;
        return unless defined $value;
        push @values, $value;
    }
    return join '/', @values;
}

sub has_checkpoints {
    my ($self) = @_;
    return scalar keys %{$self->{prior}};
}

sub revision {
    my ($self, $source, $destination, $source_select, $destination_select, $flags) = @_;
    my $source_revision = _select_revision($source_select);
    my $destination_revision = _select_revision($destination_select);
    return unless defined $source_revision && defined $destination_revision;
    return sha256_hex(encode_json([$self->{identity}, $source, $destination,
        $source_revision, $destination_revision, $flags]));
}

sub lookup {
    my ($self, $revision) = @_;
    my $counts = $self->{prior}{$revision};
    return unless ref $counts eq 'ARRAY' && @$counts == 2;
    return if grep { !defined($_) || ref($_) || !/\A[0-9]+\z/ } @$counts;
    $self->{current}{$revision} = $counts;
    return $counts;
}

sub remember {
    my ($self, $revision, $messages, $bytes) = @_;
    $self->{current}{$revision} = [$messages, $bytes];
    $self->{updated} = 1;
}

sub save {
    my ($self) = @_;
    return if !$self->{updated} && keys(%{$self->{current}}) == keys(%{$self->{prior}});

    my $file = $self->{file};
    my $saved = eval {
        my $output = File::Temp->new(DIR => dirname($file));
        print {$output} encode_json($self->{current}) or die "write: $!";
        close $output or die "close: $!";
        rename $output->filename, $file or die "rename: $!";
        1;
    };
    warn "Could not save folder checkpoints: $@\n" unless $saved;
}

1;
