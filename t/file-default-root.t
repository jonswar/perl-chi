use strict;
use warnings;
use Test::More tests => 14;

use CHI;
use CHI::Driver::File;
use File::Temp qw(tempdir);

is( CHI->new( driver => 'File' )->root_dir,
    File::Spec->catdir( File::Spec->tmpdir, 'chi-driver-file-' . $> ),
    'default root includes the effective uid' );

my $tmp = tempdir( CLEANUP => 1 );
my $default;
{
    no warnings 'redefine';
    *CHI::Driver::File::_default_root_dir = sub { $default };
}

$default = "$tmp/root";
my $cache = CHI->new( driver => 'File', on_get_error => 'ignore',
    on_set_error => 'ignore' );
$cache->set( 'key', 'value' );
is( $cache->get('key'), 'value', 'default root supports a round trip' );

$default = "$tmp/open";
mkdir $default or die $!;
CHI->new( driver => 'File', root_dir => $default )->set( 'key', 'planted' );
is( CHI->new( driver => 'File', root_dir => $default )->get('key'),
    'planted', 'a root_dir given by the caller is used as is' );

SKIP: {
    skip 'Unix permissions are not checked on Windows', 11 if $^O eq 'MSWin32';
    my $root = $cache->root_dir;
    is( ( stat $root )[2] & 0777, 0700, 'default root is private' );
    chmod 0777, $default or die $!;
    my $open = CHI->new( driver => 'File', on_get_error => 'ignore' );
    ok( !defined $open->get('key'), 'reject a pre-existing public root' );
    for my $mode ( 0740, 0701, 0755 ) {
        chmod $mode, $root or die $!;
        ok( !defined $cache->get('key'), sprintf 'reject mode %04o', $mode );
    }
    $cache->set( 'key', 'changed' );
    for my $method (qw(remove clear get_keys get_namespaces)) {
        eval { $method eq 'remove' ? $cache->remove('key') : $cache->$method() };
        like( $@, qr/private directory/, "reject $method on an unsafe root" );
    }
    chmod 0700, $root or die $!;
    is( $cache->get('key'), 'value', 'blocked writes leave the value intact' );
    $default = "$tmp/link";
    symlink( $root, $default ) or skip "symlink unavailable: $!", 1;
    my $link = CHI->new( driver => 'File', on_get_error => 'ignore' );
    ok( !defined $link->get('key'), 'reject a symlink to a private root' );
}
