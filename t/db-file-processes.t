use strict;
use warnings;
use Test::More;
use CHI;
use File::Temp qw(tempdir);
use Fcntl qw(:flock);

plan skip_all => 'DB_File is optional' unless eval { require DB_File; 1 };

my ( $root, $worker ) = @ARGV;
$root ||= tempdir( CLEANUP => 1 );
my $cache = CHI->new(
    driver => 'DB_File', root_dir => $root,
    on_set_error => 'die', on_get_error => 'die'
);
my $count = 20;
if ( defined $worker ) {
    $| = 1;
    print "ready\n";
    for my $i ( 1 .. $count ) {
        my $key = "$worker-$i";
        $cache->set( $key, $key x 1024 );
        $cache->append( 'shared', $worker ) or die "append failed";
        die "lost $key" unless $cache->get($key) eq $key x 1024;
    }
    print "done\n";
    exit 0;
}

# Start independent interpreters even on Windows, where fork is emulated.
# Hold the namespace lock until all writers have reached the start gate.
$cache->set( 'shared', 'start' );
my $gate = $cache->_lock(LOCK_EX);
my @pipes;
for my $id ( 1 .. 4 ) {
    open( my $pipe, '-|', $^X, '-Ilib', $0, $root, $id ) or die $!;
    push @pipes, $pipe;
}
for my $pipe (@pipes) {
    is( scalar <$pipe>, "ready\n", 'worker started' );
}
close($gate) or die $!;
for my $pipe (@pipes) {
    is( scalar <$pipe>, "done\n", 'worker read back its writes' );
    ok( close($pipe), 'worker exited successfully' );
}
is( scalar $cache->get_keys, 4 * $count + 1, 'all concurrent inserts persisted' );
my $shared = $cache->get('shared');
is( join( '', sort split //, substr( $shared, 5 ) ),
    join( '', map { $_ x $count } 1 .. 4 ), 'no lost concurrent appends' );
for my $id ( 1 .. 4 ) {
    my @keys = map { "$id-$_" } 1 .. $count;
    is_deeply( [ map { $cache->get($_) } @keys ], [ map { $_ x 1024 } @keys ],
        "all values from worker $id are intact" );
}
done_testing();
