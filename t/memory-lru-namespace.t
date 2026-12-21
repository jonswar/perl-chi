use strict;
use warnings;
use Test::More tests => 12;
use CHI;
use CHI::Constants qw(CHI_Meta_Namespace);

for my $driver (qw(Memory RawMemory)) {
    my %data;
    my ( $a, $b ) = map {
        CHI->new(
            driver => $driver, datastore => \%data,
            namespace => $_, max_size => 4096,
        )
    } qw(a b);

    $b->set( shared => 'B' );
    $b->set( other  => 'other' );
    my $times = $data{ CHI_Meta_Namespace() }{last_used_time};
    # Set a deterministic order without sleeping between writes.
    $times->{b}{shared} = 1;
    $times->{b}{other}  = 2;
    $a->set( shared => 'A' );
    ok( $times->{a}{shared}, "$driver tracks writes separately" );
    $times->{a}{shared} = 3;
    $a->get('shared');
    cmp_ok( $times->{a}{shared}, '>', 3, "$driver updates the reader's time" );
    is( $b->discard_policy_lru->(), 'shared', "$driver preserves B's LRU order" );
    $a->remove('shared');
    ok( !exists $times->{a}{shared} && $times->{b}{shared} == 1,
        "$driver remove affects only A" );
    $a->set( shared => 'A' );
    $a->clear;
    ok( !exists $times->{a} && $times->{b}{shared} == 1,
        "$driver clear affects only A" );
    is( $b->get('shared'), 'B', "$driver preserves B's value" );
}
