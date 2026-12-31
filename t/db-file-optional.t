use strict;
use warnings;
use Test::More;

# Simulate a Perl build without DB_File even on systems that provide it.
BEGIN { $INC{'DB_File.pm'} = undef }
use CHI;

my $cache = CHI->new( driver => 'Memory', global => 0 );
$cache->set( 'key', 'value' );
is( $cache->get('key'), 'value', 'other drivers work without DB_File' );
eval { CHI->new( driver => 'DB_File' ) };
like( $@, qr/DB_File\.pm/, 'missing backend reported when selected' );
done_testing();
