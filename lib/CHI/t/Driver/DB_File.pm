package CHI::t::Driver::DB_File;

use strict;
use warnings;
use File::Temp qw(tempdir);
use base qw(CHI::t::Driver);

my $root;

sub new_cache_options {
    my $self = shift;
    $root ||= tempdir( CLEANUP => 1 );
    return ( $self->SUPER::new_cache_options(), root_dir => $root );
}

1;
