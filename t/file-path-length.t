use strict;
use warnings;
use Test::More;
use CHI;
use CHI::Driver::File;
use File::Basename qw(basename dirname);
use File::Spec::Functions qw(catdir catfile rel2abs);
use File::Temp qw(tempdir);
use Cwd qw(getcwd);

{
    package Local::DirectFile;
    use Moo;
    extends 'CHI::Driver::File';
    sub generate_temporary_filename { return undef }
}

# RT #78590. Simulate small limits even on hosts with a large PATH_MAX.
my $tmp = tempdir( CLEANUP => 1 );
sub cache {
    return CHI->new(
        driver => 'File', root_dir => $tmp, namespace => 'MetaCPAN',
        on_set_error => 'die', on_get_error => 'die', @_
    );
}

sub overhead {
    my ($c) = @_;
    return length( rel2abs( $c->path_to_key('x') ) ) - 1;
}

my $c = cache();
is( $c->max_key_length, 248, 'public default unchanged' );
is( basename( $c->path_to_key('a b') ), 'a+20b.dat', 'legacy escaping' );
my $small = cache( max_key_length => 10 );
is( $small->max_key_length, 10, 'explicit limit unchanged' );
is( $small->transform_key('a' x 11), $small->digest_key('a' x 11),
    'explicit limit still applies before path handling' );

{
    no warnings 'redefine';
    my $limit = overhead($c) + 81;
    local *CHI::Driver::File::_path_max = sub { $limit };
    for my $depth ( 0, 1, 2, 4 ) {
        my $driver = cache(
            depth => $depth, namespace => "A B$depth",
            file_extension => '.cache',
            root_dir => catdir( $tmp, 'nested' ),
        );
        my $available = $limit - overhead($driver) - 1;
        my $fit = 'a' x $available;
        my $long = $fit . 'b';
        my $digest = $driver->digest_key($long);
        my $path = $driver->path_to_key($fit);
        is( length($path), $limit - 1, "depth $depth: last usable path" );
        is( basename($path), "$fit.cache", 'usable filename unchanged' );
        my $dir;
        my $short = $driver->path_to_key( $long, \$dir );
        is( $short, $driver->path_to_key($digest), 'digest and bucket match' );
        is( $dir, dirname($short), 'store uses the shortened directory' );
        is( $driver->path_to_key( $long . 'c' ),
            $driver->path_to_key( $driver->digest_key( $long . 'c' ) ),
            'above limit also digested' );
        $driver->set( $fit, 'short' );
        $driver->set( $long, 'long' );
        is( $driver->get($fit), 'short', 'fitting key still accessible' );
        is( $driver->get($long), 'long', 'long key round trip' );
        is_deeply( [ sort $driver->get_keys ], [ sort( $fit, $digest ) ],
            'enumerates usable keys' );
        is( $driver->get($digest), 'long', 'enumerated digest can be read' );
        $driver->remove($long);
        ok( !-e $short, 'remove deletes the same file' );
        $driver->set( $long, 'again' );
        $driver->clear;
        ok( !-d $driver->path_to_namespace, 'clear removes both entries' );
    }

    for my $key ( ' ' x 32, "\x{2603}" x 12 ) {
        my $escaped = $c->escape_key( $c->transform_key($key) );
        is( basename( $c->path_to_key( $c->transform_key($key) ) ),
            $c->digest_key($escaped) . '.dat', 'measure after escaping' );
        $c->set( $key, 'escaped' );
        is( $c->get($key), 'escaped', 'escaped key round trip' );
        $c->remove($key);
    }

    my $cwd = getcwd();
    chdir $tmp or die $!;
    my $relative = cache( root_dir => '.' );
    my $key = 'r' x 90;
    is( basename( $relative->path_to_key($key) ), $c->digest_key($key) . '.dat',
        'relative root includes working directory in path budget' );
    $relative->set( $key, 42 );
    is( $c->get($key), 42, 'absolute root reads relative write' );
    $relative->remove($key);
    chdir $cwd or die $!;

    # An existing path may be accessible even above the reported limit.
    $limit = 4096;
    $c->set( $key, 'legacy' );
    my $legacy = $c->path_to_key($key);
    $limit = overhead($c) + 81;
    is( $c->path_to_key($key), $legacy, 'preserve accessible existing path' );
    is( $c->get($key), 'legacy', 'read old entry' );
    $c->set( $key, 'updated' );
    is( $c->get($key), 'updated', 'update old entry' );
    $c->remove($key);
    ok( !-e $legacy, 'remove old entry' );

    $limit = overhead($c) + 32;
    eval { $c->set( $key, 1 ) };
    like( $@, qr/cache path too long even after key digestion/i, 'digest cannot fit' );
    $limit = overhead($c) + 33;
    eval { $c->set( $key, 1 ) };
    like( $@, qr/temporary cache path too long/i, 'temporary name cannot fit' );
    my $direct = cache( driver => '+Local::DirectFile' );
    $direct->set( $key, 7 );
    is( $direct->get($key), 7, 'direct writes only need room for the digest' );
    $direct->remove($key);

    SKIP: {
        skip 'Digest::SHA unavailable', 3 unless eval { require Digest::SHA; 1 };
        $limit = overhead($c) + 81;
        my $custom = cache( max_key_length => 100, key_digester => 'SHA-256' );
        is( $custom->max_key_length, 100, 'path limit leaves configured maximum intact' );
        my $digest = $custom->digest_key($key);
        is( basename( $custom->path_to_key($key) ), "$digest.dat",
            'path fallback honors configured digester' );
        $custom->set( $key, 8 );
        is( $custom->get($digest), 8, 'custom digest resolves to the same bucket' );
        $custom->remove($key);
    }
}

{
    no warnings 'redefine';
    local *CHI::Driver::File::_path_max = sub { undef };
    local *CHI::Driver::File::_name_max = sub { 60 };
    my $driver = cache( file_extension => '.long' );
    is( basename( $driver->path_to_key('x' x 55) ), ('x' x 55) . '.long',
        'filename exactly NAME_MAX' );
    is( basename( $driver->path_to_key('x' x 56) ),
        $driver->digest_key('x' x 56) . '.long', 'extension exceeds NAME_MAX' );
}

for my $namespace ( 'X', 'YZ', 'n' x 220 ) {
    # A 220-character namespace alone can exceed the Windows path limit.
    next if $^O eq 'MSWin32' && length($namespace) > 2;
    my $driver = cache( namespace => $namespace );
    $driver->set( 'key', 1 );
    $driver->clear;
    ok( !-d $driver->path_to_namespace, 'clear handles namespace length ' . length($namespace) );
}

if ( $^O eq 'MSWin32' ) {
    my $available = 259 - overhead($c);
    SKIP: {
        skip 'test root too long for Windows boundary test', 4 if $available < 40;
        my $fit = 'w' x $available;
        $c->set( $fit, 'fits' );
        is( $c->get($fit), 'fits', '259-character path works' );
        $c->set( $fit . 'w', 'long' );
        is( $c->get( $fit . 'w' ), 'long', '260-character path works via digest' );
        $c->set( 'z' x 248, 'maximum' );
        is( $c->get('z' x 248), 'maximum', 'default maximum round trip' );
        $c->clear;
        ok( !-d $c->path_to_namespace, 'clear handles paths at Windows limit' );
    }
}
done_testing();
