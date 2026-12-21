use strict;
use Config;
my $have_threads;
BEGIN {
    # Load threads before Test::More on threaded builds.
    $have_threads = $Config{useithreads} && eval { require threads; 1 };
}
use Test::More tests => 4;

use CHI::Util qw(unique_id);

my $parent = unique_id();
my $child;
{
    my $pid = $$;
    local $$ = $pid + 1;    # the process id a forked child sees
    $child = unique_id();
}
isnt( substr( $child, 0, -4 ), substr( $parent, 0, -4 ),
    'a forked child does not continue the parent sequence' );

my $before = unique_id();
CHI::Util->can("CLONE") and CHI::Util::CLONE();    # as in a new thread
isnt( substr( unique_id(), 0, -4 ), substr( $before, 0, -4 ),
    'a new thread does not continue the parent sequence' );

# Leave the parent's counter unchanged between workers. Without the fix
# both inherit exactly the same next ID, even when run sequentially.
SKIP: {
    skip 'Perl has no fork support', 1
      unless $Config{d_fork} || $Config{d_pseudofork};

    my @ids;
    for ( 1 .. 2 ) {
        pipe( my $reader, my $writer ) or die "pipe: $!";
        my $pid = fork();
        die "fork: $!" unless defined $pid;
        if ( !$pid ) {
            close $reader;
            print {$writer} unique_id() or die "write: $!";
            close $writer or die "close: $!";
            exit 0;
        }
        close $writer;
        my $id = <$reader>;
        close $reader;
        waitpid( $pid, 0 ) == $pid && $? == 0 && length($id)
          or die "child failed to return an ID";
        push @ids, $id;
    }
    isnt( $ids[0], $ids[1], 'forked children generate distinct IDs' );
}

SKIP: {
    skip 'Perl interpreter threads unavailable', 1 unless $have_threads;

    my @ids;
    for ( 1 .. 2 ) {
        my $id = threads->create( sub { unique_id() } )->join;
        die "thread failed to return an ID" unless length($id);
        push @ids, $id;
    }
    isnt( $ids[0], $ids[1], 'threads generate distinct IDs' );
}
