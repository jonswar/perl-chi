use strict;
use warnings;
use Test::More tests => 24;
use CHI;
use File::Temp qw(tempdir);

my $wide = "profile:\x{121}";
my $bytes = "profile:\xc4\xa1";
for my $driver (qw(Memory RawMemory File)) {
    my $cache = CHI->new(
        driver => $driver,
        $driver eq 'File' ? ( root_dir => tempdir( CLEANUP => 1 ) )
                          : ( global => 0 ),
        max_size => 4096,
    );
    $cache->set( $wide, 'one' );
    is( $cache->get($bytes), undef, "$driver isolates reads" );
    $cache->set( $bytes, 'two' );
    is_deeply( $cache->get_multi_arrayref( [ $wide, $bytes ] ),
        [ 'one', 'two' ], "$driver isolates writes" );
    is_deeply( [ sort $cache->get_keys ], [ sort ( $wide, $bytes ) ],
        "$driver lists both original strings" );
    my $size = $cache->get_size;
    $cache->set( $bytes, 'two' );
    is( $cache->get_size, $size, "$driver counts replacements once" );
    $cache->expire($wide);
    is( $cache->get($wide), undef, "$driver expires the original key" );
    is( $cache->get($bytes), 'two', "$driver preserves the other key" );
    $cache->remove($bytes);
    is( $cache->get($bytes), undef, "$driver removes the byte string" );
    $cache->remove($wide);
    is( $cache->get_size, 0, "$driver removes both sizes" );
}
