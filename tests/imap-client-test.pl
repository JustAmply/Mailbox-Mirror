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
done_testing();
