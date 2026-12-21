use strict;
use Test::More tests => 4;

use CHI;

my $cache = CHI->new( driver => 'Memory', global => 0 );

my $wide = "wide \x{263a}";
$cache->set( $wide, 'value' );
$cache->expire($wide);
ok( !defined $cache->get($wide), 'expire works for a key with wide characters' );

my $ref = { user => 'alice' };
$cache->set( $ref, 'value' );
$cache->expire($ref);
ok( !defined $cache->get($ref), 'expire works for a reference key' );

my $short = CHI->new( driver => 'Memory', global => 0, max_key_length => 40 );
my $long = 'x' x 60;
$short->set( $long, 'value' );
$short->expire($long);
ok( !defined $short->get($long),
    'expire works for a key longer than max_key_length' );

$cache->set( $wide, 'value', { expires_at => time - 10 } );
$cache->get( $wide, busy_lock => 30 );
is( $cache->get( $wide, busy_lock => 30 ), 'value',
    'busy_lock holds the entry for a key with wide characters' );
