use strict;
use Test::More tests => 3;

use CHI;
use CHI::Constants qw(CHI_Meta_Namespace);

my %datastore;
my $cache =
  CHI->new( driver => 'Memory', datastore => \%datastore, max_size => 1024 );
$cache->set( 'stored', 'value' );
$cache->get("missing $_") for 1 .. 10;

my $lru = $datastore{ CHI_Meta_Namespace() }{lru};
my $last_used = $lru->{ $cache->namespace }{last_used};
ok( exists $last_used->{stored}, 'a stored key has an access number' );
ok( !grep( { /^missing/ } keys %$last_used ),
    'a key that was looked up but never stored has none' );

$cache->clear;
ok( !exists $lru->{ $cache->namespace }, 'clear removes the LRU state' );
