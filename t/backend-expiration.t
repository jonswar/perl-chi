use strict;
use warnings;
use CHI;
use Test::More;

# RT #106092: capture the exact optional arguments, including the
# distinction between an omitted TTL and a TTL of zero.
{
    package Local::RecordingMemory;
    use Moo;
    extends 'CHI::Driver::Memory';

    has writes => ( is => 'ro', default => sub { [] } );

    sub store {
        my ( $self, $key, $data, @ttl ) = @_;
        push @{ $self->writes }, \@ttl;
        return $self->SUPER::store( $key, $data );
    }
}

sub cache {
    return CHI->new(
        driver => '+Local::RecordingMemory', global => 0,
        on_set_error => 'die', @_
    );
}

local $CHI::Driver::Test_Time = 1_600_000_000;
my $now = $CHI::Driver::Test_Time;
my $default = cache();
$default->set( 'key', 'value', 5 );
is_deeply( $default->writes, [[]], 'backend expiration is off by default' );

for my $case (
    [ 0, 5, [], 'explicitly disabled' ],
    [ 1, 'never', [], 'no TTL for non-expiring entries' ],
    [ 1, 'now', [0], 'immediate expiration' ],
    [ 1, 0, [0], 'zero duration' ],
    [ 1, { expires_at => $now - 3 }, [-3], 'past deadline' ],
    [ 1, { expires_at => $now + 0.5 }, [1], 'subsecond TTL stays positive' ],
    [ 2, { expires_at => $now + 0.25 }, [1], 'round only after multiplying' ],
    [ 1, 1, [1], 'one second' ],
    [ 1.25, 5, [7], 'round 6.25 up to seven seconds' ],
    [ 1.25, 4, [5], 'exact integer product stays unchanged' ],
    [ 1.25, 0, [0], 'scaled zero stays zero' ],
    [ 1.25, { expires_at => $now - 1 }, [-1.25], 'negative fraction' ],
    [ 0.5, 1, [1], 'multiplier below one' ],
    [ 0.5, { expires_at => $now - 1 }, [-0.5], 'negative subsecond TTL unchanged' ],
    [ -1, 5, [-5], 'legacy negative multiplier remains accepted' ],
    [ 1, 2_592_000, [2_592_000], '30 days remain relative' ],
    [ 1, 2_592_001, [2_592_001], 'over 30 days remains relative' ],
    [ 1, { expires_in => 20, expires_variance => 0.5 }, [20], 'final deadline' ],
  ) {
    my ( $factor, $options, $expected, $name ) = @$case;
    my $cache = cache( expires_on_backend => $factor );
    $cache->set( 'key', 'value', $options );
    is_deeply( $cache->writes, [$expected], $name );
}

{
    local $CHI::Driver::Test_Time = $now;
    my $cache = cache( expires_on_backend => 1.25 );
    $cache->set( 'key', 'value', 5 );
    is_deeply( $cache->writes, [[7]], 'backend receives seven seconds' );
    $CHI::Driver::Test_Time += 4;
    is( $cache->get('key'), 'value', 'valid before the CHI deadline' );
    $CHI::Driver::Test_Time++;
    is( $cache->get('key'), undef, 'backend rounding does not extend CHI validity' );
}

my $cache = cache( expires_on_backend => 1.25 );
$cache->set( 'key', 'value', 8 );
my $obj = $cache->get_object('key');
is( $obj->expires_at, $now + 8, 'multiplier leaves CHI deadline unchanged' );
$CHI::Driver::Test_Time += 3;
$cache->set_object( 'key', $obj );
$cache->expire('key');
is( $cache->get( 'key', busy_lock => 10 ), undef, 'expired entry misses' );
is_deeply( $cache->writes, [ [10], [7], [-1.25], [13] ],
    'rewrites, expire and busy_lock use the remaining time at each write' );

done_testing();
