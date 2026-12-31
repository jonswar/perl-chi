use strict;
use warnings;
use Test::More;
use CHI;
use File::Temp qw(tempdir);
use File::Spec::Functions qw(catdir catfile tmpdir);
use Fcntl qw(:DEFAULT :flock);

plan skip_all => 'DB_File is optional' unless eval { require DB_File; 1 };

my $tmp = tempdir( CLEANUP => 1 );
my $root = catdir( $tmp, 'private' );
sub cache {
    return CHI->new(
        driver => 'DB_File', root_dir => $root,
        on_get_error => 'die', on_set_error => 'die', @_
    );
}

is( CHI->new( driver => 'DB_File' )->root_dir,
    catdir( tmpdir(), 'chi-driver-db_file-' . $> ), 'per-user default' );
my $c = cache();
is( $c->get('missing'), undef, 'missing database' );
my $db = $c->_base . '.db';
my $lock = $c->_base . '.lock';
ok( !-e $db, 'read miss does not create database' );
$c->remove('absent');
$c->set( 'key', "a\0b" );
$c->remove('absent');
is( cache()->get('key'), "a\0b", 'binary value persisted' );
my @ns = ( '../escape', 'A', 'a', '', "\x{2603}", "\xe9", "\xc3\xa9" );
for my $ns (@ns) {
    my $other = cache( namespace => $ns );
    $other->set( 'key', $ns );
}
is_deeply( [ sort $c->get_namespaces ], [ sort( 'Default', @ns ) ],
    'distinct reversible namespace names' );
is_deeply( [ map { cache( namespace => $_ )->get('key') } @ns ], \@ns,
    'namespace isolation' );
eval { cache( namespace => 'a' x 121 )->clear };
like( $@, qr/namespace exceeds/, 'reject overlong names without truncation' );
$c->set( "\x{2603}", 1 );
$c->set( "\xe2\x98\x83", 2 );
is_deeply( [ sort $c->get_keys ], [ sort( 'key', "\x{2603}", "\xe2\x98\x83" ) ],
    'Unicode and byte keys stay distinct' );

SKIP: {
    skip 'Path::Tiny unavailable', 1 unless eval { require Path::Tiny; 1 };
    is( cache( root_dir => Path::Tiny::path($root) )->get('key'), "a\0b",
        'accept a path object' );
}

# Probe the actual lock from a second handle while DB_File is in use.
for my $flags ( O_RDONLY, O_RDWR ) {
    $c->_with_db( $flags, sub {
        sysopen( my $probe, $lock, O_RDWR ) or die $!;
        ok( !flock( $probe, LOCK_EX | LOCK_NB ), 'exclusive lock blocked' );
        is( flock( $probe, LOCK_SH | LOCK_NB ) ? 1 : 0,
            $flags == O_RDONLY ? 1 : 0, 'only readers share locks' );
        return 1;
    } );
}
eval { $c->_with_db( O_RDWR, sub { die "action failed\n" } ) };
is( $@, "action failed\n", 'propagate operation failure' );
{
    sysopen( my $probe, $lock, O_RDWR ) or die $!;
    ok( flock( $probe, LOCK_EX | LOCK_NB ), 'exception releases lock' );
}

sub rejected {
    my ( $cache, $reason ) = @_;
    eval { $cache->fetch('key') };
    like( $@, qr/Unsafe cache|Multiple links/, $reason );
}

if ( $^O ne 'MSWin32' ) {
    for my $path ( $root, $lock, $db ) {
        my $mode = $path eq $root ? 0700 : 0600;
        is( ( stat $path )[2] & 0777, $mode, 'private permissions' );
        chmod( $mode | 0040, $path ) or die $!;
        rejected( $c, 'reject group-readable path on subsequent access' );
        chmod( $mode, $path ) or die $!;
        my $saved = "$path.saved";
        rename( $path, $saved ) or die $!;
        symlink( $saved, $path ) or die $!;
        rejected( $c, 'reject symlink' );
        unlink($path) or die $!;
        rename( $saved, $path ) or die $!;
    }
    link( $db, "$db.link" ) or die $!;
    rejected( $c, 'reject hard-linked database' );
    unlink("$db.link") or die $!;
}

$c->clear;
ok( -f $lock && !-e $db, 'clear preserves the lock file' );
is( cache( namespace => 'A' )->get('key'), 'A', 'clear is namespace-local' );
$c->set( 'again', 1 );
is( $c->get('again'), 1, 'reopen after clear' );
done_testing();
