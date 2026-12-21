use strict;
use warnings;
use Test::More tests => 16;
use CHI;
use CHI::Constants qw(CHI_Meta_Namespace);

for my $driver (qw(Memory RawMemory)) {
    my %data;
    my ( $a, $b, $peer ) = map {
        CHI->new(
            driver => $driver, datastore => \%data,
            namespace => $_, max_size => 4096,
        )
    } qw(a b b);

    $b->set( shared => 'B' );
    $b->set( other  => 'other' );
    my $lru = $data{ CHI_Meta_Namespace() }{lru};
    $a->set( shared => 'A' );
    is( $lru->{a}{counter}, 1, "$driver starts A independently" );
    $a->get('shared');
    is( $lru->{a}{last_used}{shared}, 2, "$driver records a read" );
    is( $b->discard_policy_lru->(), 'shared', "$driver preserves B's LRU order" );
    $a->remove('shared');
    ok( !exists $lru->{a}{last_used}{shared} && $lru->{b}{counter} == 2,
        "$driver remove affects only A" );
    $a->set( shared => 'A' );
    $a->clear;
    ok( !exists $lru->{a} && $lru->{b}{counter} == 2,
        "$driver clear affects only A" );
    is( $peer->get('shared'), 'B', "$driver preserves B's value" );
    is( $lru->{b}{counter}, 3, "$driver shares the counter across instances" );
    is( $b->discard_policy_lru->(), 'other', "$driver sees the peer's read" );
}
