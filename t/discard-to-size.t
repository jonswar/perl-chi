use strict;
use warnings;
use CHI;
use File::Temp qw(tempdir);
use Test::Exception;
use Test::More;

# GitHub #35: use two handles to the same cache and schedule the writer
# inside the iterator so the test needs neither processes nor sleeps.
my %options = (
    driver       => 'File',
    root_dir     => tempdir( CLEANUP => 1 ),
    max_size     => 1000,
    on_set_error => 'die',
);
my $writer = CHI->new(%options);
my $cache  = CHI->new(
    %options,
    discard_policy => sub {
        my $next = shift->get_keys_iterator;
        my $first = 1;
        return sub {
            if ($first) {
                $first = 0;
                $writer->remove('old');
                $writer->set( 'new', 'value' );
            }
            return $next->();
        };
    },
);
$cache->set( 'old', 'value' );
lives_ok { $cache->discard_to_size(0) } 'a stale iterator may end on a nonempty cache';
is_deeply( [ $cache->get_keys ], ['new'], 'the new key survives this pass' );

{
    my $cache = CHI->new(
        driver         => 'Memory',
        global         => 0,
        max_size       => 1000,
        discard_policy => sub { return sub { die "iterator failed\n" } },
    );
    $cache->set( 'key', 'value' );

    # Simulate a successful nested eval while saving the size.
    my $save = $cache->can('_set_size');
    no strict 'refs';
    no warnings 'redefine';
    local *{ ref($cache) . '::_set_size' } = sub {
        $save->(@_);
        eval { 1 };
    };
    throws_ok { $cache->discard_to_size(0) } qr/^iterator failed\n\z/,
      'saving the size preserves the original iterator error';
}

done_testing();
