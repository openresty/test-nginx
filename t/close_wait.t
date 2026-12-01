use strict;
use warnings;

use File::Temp qw(tempdir);
use IO::Socket::INET;
use POSIX ();
use Test::More;
use Time::HiRes qw(sleep);
use Test::Nginx::Util;

plan skip_all => 'requires Linux /proc TCP and process descriptors'
    unless -r '/proc/net/tcp' && -d '/proc/self/fd'
        && -r "/proc/$$/task/$$/children";

my $root = tempdir(CLEANUP => 1);
my $listener = IO::Socket::INET->new(
    LocalAddr => '127.0.0.1', LocalPort => 0,
    Listen => 1, Proto => 'tcp') or die "listen: $!";
pipe(my $ready_reader, my $ready_writer) or die "pipe: $!";
pipe(my $done_reader, my $done_writer) or die "pipe: $!";

my $child = fork();
defined $child or die "fork: $!";
if ($child == 0) {
    close $ready_reader;
    close $done_writer;
    my $accepted = $listener->accept() or POSIX::_exit(1);
    print {$ready_writer} "ready\n";
    close $ready_writer;
    <$done_reader>;
    POSIX::_exit(0);
}

END {
    if (defined $child && $child > 0 && kill(0, $child)) {
        kill 'TERM', $child;
        waitpid $child, 0;
    }
}

close $ready_writer;
close $done_reader;
my $client = IO::Socket::INET->new(
    PeerAddr => '127.0.0.1', PeerPort => $listener->sockport,
    Proto => 'tcp') or die "connect: $!";
is(<$ready_reader>, "ready\n", 'server accepted the connection');
close $ready_reader;
close $listener;

my $warning = '';
{
    local $SIG{__WARN__} = sub { $warning .= shift };
    Test::Nginx::Util::check_nginx_close_wait($child, 'before close');
}
is($warning, '', 'an established socket is not reported');

close $client;
for (1 .. 100) {
    $warning = '';
    {
        local $SIG{__WARN__} = sub { $warning .= shift };
        Test::Nginx::Util::check_nginx_close_wait($child, 'after close');
    }
    last if $warning ne '';
    sleep 0.01;
}
like($warning, qr/after close - nginx PID $child has a CLOSE_WAIT TCP socket .*inode \d+.*local=.*remote=/,
     'reports the socket held by the nginx process before shutdown');

$warning = '';
{
    local $SIG{__WARN__} = sub { $warning .= shift };
    Test::Nginx::Util::check_nginx_close_wait($$, 'parent');
}
like($warning, qr/parent - nginx PID $child has a CLOSE_WAIT TCP socket/,
     'includes sockets held by worker child processes');

my $other = fork();
defined $other or die "fork: $!";
if ($other == 0) {
    sleep 10;
    POSIX::_exit(0);
}
$warning = '';
{
    local $SIG{__WARN__} = sub { $warning .= shift };
    Test::Nginx::Util::check_nginx_close_wait($other, 'other');
}
is($warning, '', 'does not report another process socket');
kill 'TERM', $other;
waitpid $other, 0;

my $pid_file = "$root/nginx.pid";
open my $out, '>', $pid_file or die "open $pid_file: $!";
print {$out} "$child\n";
close $out;
$warning = '';
{
    local $Test::Nginx::Util::PidFile = $pid_file;
    local $SIG{__WARN__} = sub { $warning .= shift };
    Test::Nginx::Util::kill_process($child, 1, 'shutdown', 1);
}
like($warning, qr/shutdown - nginx PID $child has a CLOSE_WAIT TCP socket/,
     'reports CLOSE_WAIT before sending the shutdown signal');
ok(!kill(0, $child), 'the nginx process was stopped');
close $done_writer;

done_testing();
