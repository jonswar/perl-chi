package CHI::Test::Writer;

use strict;
use warnings;
use Module::Runtime qw(require_module);
use Storable qw(retrieve);

# A fresh Windows interpreter needs the same cache directory and namespace.
sub run {
    my ( $file, $id ) = @_;
    my ( $class, $options, $key, $values ) = @{ retrieve($file) };
    require_module($class);
    write_cache( $class->new(@$options), $key, $id, $values->[$id] );
}

sub write_cache {
    my ( $cache, $key, $id, $value ) = @_;
    my $end = time() + 5;
    do {
        $cache->set( $key, $value );
    } while ( time() < $end );

    # Another writer can overwrite the shared key before the parent reads it.
    $cache->set( "done$id", $value );
}

1;
