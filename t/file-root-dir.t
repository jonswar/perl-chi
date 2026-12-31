use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use CHI;

{
    package Local::Path;
    use overload '""' => sub { ${ $_[0] } };
}

my $dir = tempdir( CLEANUP => 1 );
my $path = bless \$dir, 'Local::Path';
my $cache = CHI->new( driver => 'File', root_dir => $path );
ok( !ref( $cache->root_dir ), 'root_dir stores a string' );
is( $cache->root_dir, $dir, 'uses the overloaded path' );
$cache->set( 'key', 'value' );
my $plain = CHI->new( driver => 'File', root_dir => $dir );
is( $plain->get('key'), 'value', 'string and object share the same directory' );

SKIP: {
    skip 'Path::Tiny is optional', 2 unless eval { require Path::Tiny; 1 };
    my $tiny = Path::Tiny::path($dir);
    my $other = CHI->new( driver => 'File', root_dir => $tiny );
    is( $other->root_dir, "$tiny", 'accepts Path::Tiny directly' );
    is( $other->get('key'), 'value', 'Path::Tiny reads the same cache' );
}

for my $invalid ( undef, [], {}, bless( {}, 'Local::NoOverload' ) ) {
    eval { CHI->new( driver => 'File', root_dir => $invalid ) };
    like( $@, qr/root_dir/, 'rejects ' . ( ref($invalid) || 'undef' ) );
}

done_testing();
