package MailboxMirror::IMAPClient;

use strict;
use warnings;
use parent 'Mail::IMAPClient';

sub _imap_command_do {
    my $self = shift;
    if (@_ == 2 && ref $_[0] eq 'HASH' && defined $_[0]{addcrlf} && !$_[0]{addcrlf}
        && $_[1] =~ /\AAPPEND [^\r\n]+ \{([1-9][0-9]{0,3})\}\r\n/ && $1 <= 4096) {
        # Check capabilities per attempt, since a reconnect can change them.
        my $length = $1;
        if ($self->has_capability('LITERAL+') || $self->has_capability('LITERAL-')) {
            my ($limit) = $self->has_capability('APPENDLIMIT');
            if (!defined $limit || ($limit =~ /\A[0-9]+\z/ && $length <= $limit)) {
                my $append = $_[1];
                $append =~ s/\}\r\n/+}\r\n/;
                return $self->SUPER::_imap_command_do($_[0], $append);
            }
        }
    }

    return $self->SUPER::_imap_command_do(@_);
}

1;
