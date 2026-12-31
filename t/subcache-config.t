use strict;
use warnings;
use CHI;
use File::Temp qw(tempdir);
use Storable qw(dclone);
use Test::More;
use Test::Exception;
use Test::Warn;

{
    package Local::CHI;
    use base 'CHI';
}

# RT #127143. Bound the depth check before exercising recursive methods.
sub memory { return { driver => 'Memory', global => 0, @_ } }

my $root = tempdir( CLEANUP => 1 );
for my $type (qw(l1_cache mirror_cache)) {
    for my $source (qw(defaults storage namespace constructor)) {
        subtest "$type from $source" => sub {
            my $config = {
                defaults => {
                    storage => 'disk', on_get_error => 'die', compress_threshold => 777,
                },
                storage => { disk => { driver => 'File', root_dir => $root } },
                namespace => { Default => { on_set_error => 'die' } },
                memoize_cache_objects => 1,
            };
            my $args = {};
            my %sources = (
                defaults => $config->{defaults},
                storage => $config->{storage}{disk},
                namespace => $config->{namespace}{Default},
                constructor => $args,
            );
            $sources{$source}{$type} = memory();
            my $before = dclone($config);
            Local::CHI->clear_memoized_cache_objects;
            Local::CHI->config($config);
            my $cache = Local::CHI->new(%$args);
            my $child = $cache->$type;
            is( $child->short_driver_name, 'Memory', 'explicit driver' );
            is( $child->parent_cache, $cache, 'parent link' );
            is( $child->subcache_type, $type, 'subcache type' );
            is( $child->on_get_error, 'die', 'error policy inherited' );
            is( $child->compress_threshold, 777, 'ordinary defaults still apply' );
            return unless ok( !$child->has_subcaches, 'one level only' );
            is( $cache->get('key'), undef, 'cold miss' );
            $cache->set( 'key', 42 );
            is( $cache->get('key'), 42, 'read after write' );
            is( $child->get('key'), 42, 'write propagated' );
            $cache->remove('key');
            is( $child->get('key'), undef, 'remove propagated' );
            $cache->set( 'key', 43 );
            $cache->clear;
            is( $child->get('key'), undef, 'clear propagated' );
            is_deeply( $config, $before, 'configuration unchanged' );
        };
    }
}

for my $outer (qw(l1_cache mirror_cache)) {
    for my $inner (qw(l1_cache mirror_cache)) {
        for my $named ( 0, 1 ) {
            subtest "$outer nesting $inner (named=$named)" => sub {
                my $middle = memory( $inner => memory() );
                my $options = $named ? { storage => 'middle' } : $middle;
                Local::CHI->config({
                    defaults => { storage => 'main' },
                    storage => {
                        main => memory( $outer => $options ),
                        middle => $middle,
                    },
                });
                my $cache = Local::CHI->new;
                my $child = $cache->$outer;
                return unless ok( $child->has_subcaches, 'explicit nesting kept' );
                my $leaf = $child->$inner;
                return unless ok( $leaf && !$leaf->has_subcaches, 'finite chain' );
                is( $leaf->parent_cache, $child, 'nested parent link' );
                $cache->set( 'key', 'value' );
                is( $leaf->get('key'), 'value', 'write reaches leaf' );
                is( $cache->get('key'), 'value', 'read through chain' );
                $cache->clear;
                is( $leaf->get('key'), undef, 'clear reaches leaf' );
            };
        }
    }
}

Local::CHI->config({
    defaults => { l1_cache => memory() },
    namespace => { Default => { mirror_cache => memory() } },
    storage => { named => memory( l1_cache => memory( label => 'storage leaf' ) ) },
});
my $both = Local::CHI->new(
    %{ memory() },
    l1_cache => { storage => 'named' },
    mirror_cache => { storage => 'named', l1_cache => memory( label => 'inline leaf' ) },
);
is( $both->l1_cache->l1_cache->label, 'storage leaf', 'explicit storage beats defaults' );
is( $both->mirror_cache->l1_cache->label, 'inline leaf', 'inline beats explicit storage' );
is( scalar @{ $both->l1_cache->subcaches }, 1, 'no implicit namespace mirror' );
ok( !$both->mirror_cache->l1_cache->has_subcaches, 'neither default repeated at leaf' );

Local::CHI->config({});
my $shared = memory( expires_variance => 0.3 );
my $cache;
warnings_like {
    $cache = Local::CHI->new( %{ memory() }, l1_cache => $shared, mirror_cache => $shared );
} [ qr/cannot override/, qr/cannot override/ ], 'warn for both shared definitions';
is( $shared->{expires_variance}, 0.3, 'validation leaves input intact' );
is( scalar @{ $cache->subcaches }, 2, 'siblings can share a definition' );
is( $cache->l1_cache->expires_variance, $cache->expires_variance, 'override ignored' );

Local::CHI->config({
    storage => {
        loop => memory( l1_cache => { storage => 'loop' } ),
        a => memory( l1_cache => { storage => 'b' } ),
        b => memory( mirror_cache => { storage => 'a' } ),
    },
});
my $loop = Local::CHI->new( storage => 'loop' );
throws_ok { $loop->l1_cache->l1_cache } qr/Circular subcache configuration for l1_cache/,
    'self-referencing storage';
my $detached = $loop->l1_cache;
undef $loop;
ok( !defined $detached->parent_cache, 'cycle guard does not retain parent' );
throws_ok { $detached->l1_cache } qr/Circular subcache configuration/,
    'cycle still detected after parent goes out of scope';
my $mixed = Local::CHI->new( storage => 'a' );
throws_ok { $mixed->l1_cache->mirror_cache->l1_cache } qr/Circular subcache configuration/,
    'cycle through two storages and both subcache types';

my $inline = memory();
$inline->{mirror_cache} = $inline;
my $recursive = Local::CHI->new( %{ memory( mirror_cache => $inline ) } );
throws_ok { $recursive->mirror_cache->mirror_cache } qr/Circular subcache configuration/,
    'self-referencing inline options';
delete $inline->{mirror_cache};

done_testing();
