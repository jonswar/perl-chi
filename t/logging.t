use strict;
use warnings;
use Test::More;
use Log::Any::Test;
use CHI;

# RT #108426: verify the routing metadata as well as message contents.
my $log = Log::Any->get_logger( category => 'CHI' );
sub check_event {
    my ( $category, $level, $pattern, $name ) = @_;
    my @events = grep { $_->{message} =~ $pattern } @{ $log->msgs };
    is( scalar @events, 1, "$name logged once" );
    is( $events[0]{category}, $category, "$name category" );
    is( $events[0]{level}, $level, "$name level" );
}

CHI->stats->enable;
my $cache = CHI->new( driver => 'Memory', global => 0, namespace => 'foo' );
$log->clear;
$cache->set( 'bar', 123 );
$cache->get('bar');
$cache->get('missing');
CHI->stats->flush;
CHI->stats->disable;

check_event( 'CHI::Driver', 'debug', qr/cache set .*key='bar'/, 'set' );
check_event( 'CHI::Driver', 'debug', qr/cache get .*key='bar'.*HIT/, 'hit' );
check_event( 'CHI::Driver', 'debug', qr/cache get .*key='missing'.*MISS/, 'miss' );
check_event( 'CHI::Stats', 'info', qr/CHI stats: .*foo/, 'statistics' );

$log->clear;
CHI->new( driver => '+CHI::Test::Driver::Readonly', global => 0 )->set( 'key', 1 );
CHI->new( driver => '+CHI::Test::Driver::Writeonly', global => 0 )->get('key');
check_event( 'CHI::Driver', 'error', qr/error during cache set/, 'write error' );
check_event( 'CHI::Driver', 'error', qr/error during cache get/, 'read error' );

done_testing();
