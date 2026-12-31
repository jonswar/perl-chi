use strict;
use warnings;
use CHI;
use File::Spec::Functions qw(catfile);
use File::Temp qw(tempdir);
use Test::More;

# RT #103912: these are opaque cache keys. No network access is needed.
my $root = tempdir( CLEANUP => 1 );
sub cache {
    return CHI->new(
        driver => 'File', root_dir => $root,
        on_set_error => 'die', on_get_error => 'die',
    );
}

my $host = 'www.google.com';
my $url = 'https://www.google.com/calendar/ical/username@example.com/'
        . 'private-random32charstring/basic.ics';
my $filename = 'https+3a+2f+2fwww+2egoogle+2ecom+2fcalendar+2fical+2f'
             . 'username+40example+2ecom+2fprivate-random32charstring+2fbasic+2eics.dat';
my $url_path = catfile( $root, 'Default', '7', '5', $filename );
my $host_path = catfile( $root, 'Default', 'd', '6', 'www+2egoogle+2ecom.dat' );

my $writer = cache();
$writer->set( $url, 'calendar' );
ok( !-e $host_path, 'storing the URL does not create the reported host file' );
is( $writer->get($host), undef, 'the hostname alone is a miss' );
if ( $writer->_too_long( $url_path, $filename ) ) {
    # A long temporary directory can force path digestion on Windows.
    $url_path = $writer->path_to_key( $writer->digest_key( substr($filename, 0, -4) ) );
}
ok( -f $url_path, 'calendar URL uses its own filename and bucket' );

$writer->set( $host, 'hostname' );
ok( -f $host_path, 'hostname reproduces d/6/www+2egoogle+2ecom.dat exactly' );

my $query = $url . '?v=2&name=a%20b+c';
my $long = $url . '?token=' . ( 'x' x 300 );
my $escaped = $url . '?path=' . ( '/' x 60 );
$writer->set( $query, 'query' );
$writer->set( $long, 'long' );
$writer->set( $escaped, 'escaped' );
ok( -f $writer->path_to_key( $writer->digest_key($long) ),
    'URL exceeding max_key_length is digested' );
ok( -f $writer->path_to_key( $writer->digest_key( $writer->escape_for_filename($escaped) ) ),
    'URL exceeding max_key_length only after escaping is digested' );
undef $writer;

my $reader = cache();
is( $reader->get($url), 'calendar', 'full URL survives reopening' );
is( $reader->get($host), 'hostname', 'hostname retains a separate value' );
is( $reader->get($query), 'query', 'query string is part of the key' );
is( $reader->get($long), 'long', 'long URL survives reopening' );
is( $reader->get($escaped), 'escaped', 'escaped URL survives reopening' );
$reader->remove($host);
ok( !-e $host_path, 'removing the hostname deletes its file' );
is( $reader->get($url), 'calendar', 'removing the hostname leaves the URL intact' );

done_testing();
