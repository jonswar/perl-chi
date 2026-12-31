use strict;
use warnings;
use Test::More tests => 6;
use CHI;

{
    package CHI::Driver::MultiProbe;
    use Moo;
    extends 'CHI::Driver::Memory';

    our @calls;
    sub store_multi {
        my $self = shift;
        push @calls, [@_];
    }
}

my $cache = CHI->new( driver => 'MultiProbe', global => 0, max_key_length => 10 );
eval { $cache->set_multi() };
like( $@, qr/^must specify key_values/, 'missing key_values rejected' );
eval { $cache->set_multi(undef) };
like( $@, qr/^must specify key_values/, 'undefined key_values rejected' );
is( scalar @CHI::Driver::MultiProbe::calls, 0, 'invalid calls never reach store_multi' );
@CHI::Driver::MultiProbe::calls = ();

$cache->set_multi( {} );
is_deeply( shift @CHI::Driver::MultiProbe::calls, [ {} ], 'empty hash is valid' );

my $key = 'x' x 50;
$cache->set_multi( { $key => [1] }, 'never' );
is_deeply( shift @CHI::Driver::MultiProbe::calls, [ { $key => [1] }, 'never' ],
    'override receives original keys, values and options' );

my $memory = CHI->new( driver => 'Memory', global => 0, max_key_length => 10 );
$memory->set_multi( { $key => [1] }, 'never' );
is_deeply( $memory->get($key), [1], 'default implementation still processes entries' );
