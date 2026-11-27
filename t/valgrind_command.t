use strict;
use warnings;

use Cwd qw(getcwd);
use File::Temp qw(tempdir);
use POSIX ();
use Test::More;
use Test::Nginx::Util;

my $original_dir = getcwd();
my $temp_dir = tempdir(CLEANUP => 1);
chdir $temp_dir or die "failed to chdir to $temp_dir: $!";

{
    local $Test::Nginx::Util::UseValgrind = 1;
    local $Test::Nginx::Util::ValgrindQuick = 1;

    is(Test::Nginx::Util::_build_valgrind_command('nginx', 1),
       'valgrind -q --tool=memcheck --leak-check=no --track-origins=no '
       . '--read-inline-info=no --num-callers=30 --error-exitcode=1 '
       . '--exit-on-first-error=yes nginx',
       'quick mode uses the fast Memcheck options');
}

{
    local $Test::Nginx::Util::UseValgrind = '--tool=helgrind';
    local $Test::Nginx::Util::ValgrindQuick = 1;

    is(Test::Nginx::Util::_build_valgrind_command('nginx', 1),
       'valgrind -q --tool=memcheck --leak-check=no --track-origins=no '
       . '--read-inline-info=no --num-callers=30 --error-exitcode=1 '
       . '--exit-on-first-error=yes nginx',
       'quick mode overrides custom Valgrind options');
}

{
    local $Test::Nginx::Util::UseValgrind = 1;
    local $Test::Nginx::Util::ValgrindQuick = 1;
    my $warning = '';

    local $SIG{__WARN__} = sub { $warning .= shift };

    is(Test::Nginx::Util::_build_valgrind_command('nginx', 0),
       'valgrind -q --tool=memcheck --leak-check=no --track-origins=no '
       . '--read-inline-info=no --num-callers=30 --error-exitcode=1 nginx',
       'quick mode supports Valgrind without exit-on-first-error');
    like($warning, qr/does not support --exit-on-first-error/,
         'quick mode warns about unavailable exit-on-first-error');
}

{
    open my $suppress, '>', 'valgrind.suppress'
        or die "failed to create valgrind.suppress: $!";
    close $suppress;

    local $Test::Nginx::Util::UseValgrind = 1;
    local $Test::Nginx::Util::ValgrindQuick = 1;

    like(Test::Nginx::Util::_build_valgrind_command('nginx', 1),
         qr/--suppressions=valgrind\.suppress nginx\z/,
         'quick mode uses the project suppression file');
}

{
    local $Test::Nginx::Util::UseValgrind = 1;
    local $Test::Nginx::Util::ValgrindQuick = 0;

    like(Test::Nginx::Util::_build_valgrind_command('nginx', 1),
         qr/--leak-check=full .*--gen-suppressions=all/,
         'numeric Valgrind mode keeps the existing full configuration');
}

{
    local $Test::Nginx::Util::UseValgrind = '--tool=helgrind';
    local $Test::Nginx::Util::ValgrindQuick = 0;

    is(Test::Nginx::Util::_build_valgrind_command('nginx', 1),
       'valgrind -q --tool=helgrind nginx',
       'custom Valgrind options are unchanged outside quick mode');
}

chdir $original_dir or die "failed to chdir to $original_dir: $!";

{
    package TestBlock;

    sub name { return 'valgrind cleanup'; }
}

my %children;
END {
    local $?;
    for my $pid (keys %children) {
        kill 'TERM', $pid;
        waitpid $pid, 0;
    }
}

sub check_signal {
    my ($name, $cleanup, $expected) = @_;
    pipe(my $reader, my $writer) or die "pipe: $!";
    my $pid = fork();
    defined $pid or die "fork: $!";

    if ($pid == 0) {
        close $reader;
        Test::More->builder->no_ending(1);
        $SIG{TERM} = sub {
            syswrite($writer, "TERM\n");
            POSIX::_exit(0);
        };
        $SIG{QUIT} = sub {
            syswrite($writer, "QUIT\n");
            POSIX::_exit(0);
        };
        syswrite($writer, "ready\n");
        sleep 30;
        POSIX::_exit(1);
    }

    $children{$pid} = 1;
    close $writer;
    is(scalar <$reader>, "ready\n", "$name: child is ready");

    {
        local $Test::Nginx::Util::UseValgrind = 1;
        local $Test::Nginx::Util::UseHup = 0;
        local $Test::Nginx::Util::ChildPid = $pid;
        local $Test::Nginx::Util::RandPorts;
        local $ENV{TEST_NGINX_FAST_SHUTDOWN};
        delete $ENV{TEST_NGINX_FAST_SHUTDOWN};
        local @Test::Nginx::Util::CleanupHandlers;
        local @Test::Nginx::Util::TestCleanupHandlers;
        no warnings 'redefine';
        local *Test::Nginx::Util::check_listen_ports = sub {};
        $cleanup->($pid);
    }

    is(scalar <$reader>, "$expected\n", "$name: receives $expected");
    close $reader;
    waitpid $pid, 0;
    delete $children{$pid};
}

check_signal('per-test Valgrind fallback', sub {
    Test::Nginx::Util::cleanup_test(bless {}, 'TestBlock');
}, 'TERM');

check_signal('final Valgrind fallback', sub {
    Test::Nginx::Util::cleanup();
}, 'TERM');

check_signal('normal nginx cleanup', sub {
    Test::Nginx::Util::kill_process($_[0], 1, 'normal cleanup');
}, 'QUIT');

done_testing();
