use strict;
use warnings;
use Test::More;
use MailboxMirror::IMAPClient;

my $client = MailboxMirror::IMAPClient->new();
my %capabilities;
{
    no warnings 'redefine';
    local *Mail::IMAPClient::has_capability = sub { $capabilities{$_[1]} };
    local *Mail::IMAPClient::_imap_command_do = sub { $_[2] };

    my $options = { addcrlf => 0 };
    my $small = "APPEND INBOX {3}\r\nabc\r\n";
    my $fast = "APPEND INBOX {3+}\r\nabc\r\n";
    is($client->_imap_command_do($options, $small), $small, 'Server without a literal extension');
    for my $capability ('LITERAL+', 'LITERAL-') {
        %capabilities = ($capability => $capability);
        is($client->_imap_command_do($options, $small), $fast, "$capability skips the continuation");
    }
    %capabilities = ('LITERAL+' => 'LITERAL+', APPENDLIMIT => 2);
    is($client->_imap_command_do($options, $small), $small, 'Body exceeds the advertised append limit');
    $capabilities{APPENDLIMIT} = 'APPENDLIMIT';
    is($client->_imap_command_do($options, $small), $small, 'Only a mailbox-specific append limit is available');
    delete $capabilities{APPENDLIMIT};
    my $large = "APPEND INBOX {4097}\r\n" . ('x' x 4097) . "\r\n";
    is($client->_imap_command_do($options, $large), $large, 'Large bodies keep the continuation');
    my $folder_literal = "APPEND {3}\r\nfoo {3}\r\nabc\r\n";
    is($client->_imap_command_do($options, $folder_literal), $folder_literal, 'Folder literals keep the continuation');
}

{
    no warnings 'redefine';
    local *Mail::IMAPClient::fetch = sub {
        return [
            '1 UID FETCH 42 (FLAGS RFC822.SIZE INTERNALDATE)',
            '* 5 FETCH (UID 42 FLAGS (\Seen) RFC822.SIZE 900 INTERNALDATE "14-Feb-2020 12:34:56 +0000")',
            '* 5 FETCH (UID 42 FLAGS (\Flagged) MODSEQ (146))',
            '1 OK FETCH done',
        ];
    };

    my $imap = Mail::IMAPClient->new(Uid => 1);
    my $messages = $imap->fetch_hash([42], 'FLAGS', 'RFC822.SIZE', 'INTERNALDATE', {42 => undef});
    is($messages->{42}{FLAGS}, '\Flagged', 'Use the updated flags from the later response');
    is($messages->{42}{'RFC822.SIZE'}, 900, 'A partial FETCH preserves the known message size');
    is($messages->{42}{INTERNALDATE}, '14-Feb-2020 12:34:56 +0000', 'A partial FETCH preserves the internal date');
}

done_testing();
