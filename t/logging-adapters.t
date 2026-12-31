use strict;
use warnings;
use Test::More;
use File::Temp qw(tempfile);
use CHI;

# Exercise the POD examples outside Log::Any::Test, which overrides adapters.
plan skip_all => 'Log::Any::Adapter unavailable'
  unless eval { require Log::Any::Adapter; 1 };

sub exercise_cache {
    my $cache = CHI->new( driver => 'Memory', global => 0 );
    $cache->set( 'bar', 123 );
    $cache->get('bar');
    $cache->get('missing');
}

sub check_output {
    my ( $output, $adapter ) = @_;
    like( $output, qr/cache set .*key='bar'/, "$adapter set" );
    like( $output, qr/cache get .*key='bar'.*HIT/, "$adapter hit" );
    like( $output, qr/cache get .*key='missing'.*MISS/, "$adapter miss" );
}

SKIP: {
    skip 'Stdout adapter unavailable', 5
      unless eval { require Log::Any::Adapter::Stdout; 1 };
    my $output = '';
    local *STDOUT;
    open STDOUT, '>', \$output or die $!;
    Log::Any::Adapter->set( { category => 'foo' }, 'Stdout', log_level => 'debug' );
    exercise_cache();
    is( $output, '', 'unrelated category receives no driver events' );

    my $filter = { category => 'CHI::Driver' };
    Log::Any::Adapter->set( $filter, 'Stdout', log_level => 'info' );
    exercise_cache();
    is( $output, '', 'INFO suppresses cache access messages' );
    Log::Any::Adapter->set( $filter, 'Stdout', log_level => 'debug' );
    exercise_cache();
    check_output( $output, 'Stdout' );
}

SKIP: {
    skip 'optional Log4perl backend or adapter unavailable', 3
      unless eval { require Log::Log4perl; require Log::Any::Adapter::Log4perl; 1 };
    my ( $fh, $file ) = tempfile( UNLINK => 1 );
    print {$fh} <<'CONF';
log4perl.logger.CHI.Driver = DEBUG, Screen
log4perl.appender.Screen = Log::Log4perl::Appender::Screen
log4perl.appender.Screen.layout = Log::Log4perl::Layout::SimpleLayout
CONF
    close $fh or die $!;
    my $output = '';
    local *STDERR;
    open STDERR, '>', \$output or die $!;
    Log::Log4perl->init($file);
    Log::Any::Adapter->set( { category => 'CHI::Driver' }, 'Log4perl' );
    exercise_cache();
    check_output( $output, 'Log4perl' );
}

done_testing();
