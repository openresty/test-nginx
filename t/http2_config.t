use strict;
use warnings;

use File::Spec;
use File::Temp qw(tempdir);
use Test::More;
use Test::Base ();
use Test::Nginx::Util ();

my $directory = tempdir(CLEANUP => 1);
local $Test::Nginx::Util::ConfFile = File::Spec->catfile($directory, 'nginx.conf');
$Test::Nginx::Util::PidFile = File::Spec->catfile($directory, 'nginx.pid');
local $Test::Nginx::Util::UseHttp2 = 0;
local $Test::Nginx::Util::UseHttp3 = 0;
local $Test::Nginx::Util::ReusePort = 0;

for my $case (
    ['1.019009', ' http2;'],
    ['1.025000', ' http2;'],
    ['1.025001', ';http2 on;'],
    ['1.031008', ';http2 on;'],
) {
    my ($version, $http2_config) = @$case;
    local $Test::Nginx::Util::NginxVersion = $version;
    for my $http2 (0, 1) {
        my $block = Test::Base::Block->new;
        $block->set_value('name', "HTTP/2 config for $version");
        $block->set_value('http2', '') if $http2;
        Test::Nginx::Util::write_config_file($block, '', {});

        open my $config, '<', $Test::Nginx::Util::ConfFile
            or die "cannot read generated config: $!";
        local $/;
        my $text = <$config>;
        close $config;
        my ($listen) = $text =~ /^\s*(listen\s+[^\n]+)/m;
        my $port = $Test::Nginx::Util::ServerPort;
        my $expected = "listen          $port;";
        if ($http2) {
            $expected = "listen          $port$http2_config";
        }
        is($listen, $expected, "$version with HTTP/2 $http2");
    }
}

done_testing();
