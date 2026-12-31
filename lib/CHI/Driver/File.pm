package CHI::Driver::File;

use Carp;
use Cwd qw(realpath cwd);
use CHI::Util
  qw(fast_catdir fast_catfile unique_id read_dir read_file write_file);
use Digest::JHash qw(jhash);
use File::Basename qw(basename dirname);
use File::Find qw(find);
use File::Path qw(mkpath rmtree);
use File::Spec::Functions
  qw(catdir catfile splitdir tmpdir rel2abs file_name_is_absolute);
use POSIX ();
use bytes ();
use Log::Any qw($log);
use Moo;
use MooX::Types::MooseLike::Base qw(:all);
use overload ();
use Scalar::Util qw(blessed);
use strict;
use warnings;

extends 'CHI::Driver';

has '+max_key_length'   => ( default => sub { 248 } );
has 'depth'             => ( is => 'ro', isa => Int, default => sub { 2 } );
has 'dir_create_mode'   => ( is => 'ro', isa => Int, default => sub { oct(775) } );
has 'file_create_mode'  => ( is => 'ro', isa => Int, default => sub { oct(666) } );
has 'file_extension'    => ( is => 'ro', isa => Str, default => sub { '.dat' } );
has 'path_to_namespace' => ( is => 'lazy' );
has 'root_dir'          => (
    is => 'ro', isa => Str,
    coerce => sub {
        my ($value) = @_;
        # Moo's Str check rejects Path::Tiny objects even though they
        # stringify to paths. Only honor explicit string overloading so
        # ordinary references cannot become directory names like HASH(...).
        return "$value" if blessed($value) && overload::Method( $value, '""' );
        return $value;
    },
    default => sub {
        $_[0]->{_default_root} = 1;
        return _default_root_dir();
    },
);

sub _default_root_dir { catdir( tmpdir(), 'chi-driver-file-' . $> ) }

# Some platforms omit one or both POSIX constants. PATH_MAX includes
# the terminating NUL, while NAME_MAX only counts the filename.
my ( $path_max, $name_max );
{
    local $@;
    $path_max = eval { POSIX::PATH_MAX() };
    $name_max = eval { POSIX::NAME_MAX() };
    if ( $^O eq 'MSWin32' ) {
        # Windows rename() can fail at 260 UTF-16 code units even when
        # POSIX reports a larger PATH_MAX. Reserve one unit for the NUL
        # and honor any smaller positive limit reported by the system.
        $path_max = 260 unless $path_max && $path_max > 0 && $path_max <= 260;
        $name_max ||= 255;
    }
}

sub _path_max { $path_max }
sub _name_max { $name_max }

sub _path_length {
    my ($path) = @_;
    return bytes::length($path) unless $^O eq 'MSWin32';
    # Supplementary characters occupy two UTF-16 code units on Windows.
    return length($path) unless utf8::is_utf8($path);
    return length($path) + ( $path =~ tr/\x{10000}-\x{10ffff}// );
}

sub _too_long {
    my ( $self, $path, $filename ) = @_;
    my $name_limit = $self->_name_max;
    return 1 if $name_limit && $name_limit > 0
      && _path_length($filename) > $name_limit;
    my $limit = $self->_path_max;
    return 0 unless $limit && $limit > 0;
    $path = rel2abs($path) unless file_name_is_absolute($path);
    return _path_length($path) >= $limit;
}

sub BUILDARGS {
    my ( $class, %params ) = @_;

    # Backward compat
    #
    if ( defined( $params{key_digest} ) ) {
        $params{key_digester}   = $params{key_digest};
        $params{max_key_length} = 0;
    }

    return \%params;
}

sub _build_path_to_namespace {
    my $self = shift;

    my $namespace = $self->escape_for_filename( $self->namespace );
    $namespace = $self->digest_key($namespace)
      if length($namespace) > $self->max_key_length;
    return catdir( $self->root_dir, $namespace );
}

# Escape key to make safe for filesystem; if it then grows larger than
# max_key_length, digest it.
#
sub escape_key {
    my ( $self, $key ) = @_;

    my $new_key = $self->escape_for_filename($key);
    if (   length($new_key) > length($key)
        && length($new_key) > $self->max_key_length() )
    {
        $new_key = $self->digest_key($new_key);
    }
    return $new_key;
}

sub unescape_key {
    my ( $self, $key ) = @_;

    return $self->unescape_for_filename($key);
}

# Recheck on each access. Never follow a symlink or change permissions
# on an existing directory in a shared temporary directory.
sub _check_default_root {
    my ($self) = @_;

    return if !$self->{_default_root} || $^O eq 'MSWin32';
    my $root = $self->root_dir;
    my @stat = lstat($root);
    if ( !@stat && $!{ENOENT} ) {
        mkdir( $root, 0700 ) or $!{EEXIST}
          or die "cannot create cache root '$root': $!\n";
        @stat = lstat($root);
    }
    die "cannot inspect cache root '$root': $!\n" unless @stat;
    die "cache root '$root' must be a private directory owned by uid $>\n"
      unless -d _ && $stat[4] == $> && !( $stat[2] & 0077 );
}

sub fetch {
    my ( $self, $key ) = @_;

    my $file = $self->path_to_key($key);
    if ( defined $file && -f $file ) {
        return read_file($file);
    }
    else {
        return undef;
    }
}

sub store {
    my ( $self, $key, $data ) = @_;

    my $dir;
    my $file = $self->path_to_key( $key, \$dir ) or return undef;

    mkpath( $dir, 0, $self->{dir_create_mode} ) if !-d $dir;

    # Possibly generate a temporary file - if generate_temporary_filename returns undef,
    # store to the destination file directly
    #
    my $temp_file = $self->generate_temporary_filename( $dir, $file );
    croak "Temporary cache path too long; shorten root_dir or namespace"
      if defined($temp_file) && $self->_too_long( $temp_file, basename($temp_file) );
    my $store_file = defined($temp_file) ? $temp_file : $file;

    write_file( $store_file, $data, $self->{file_create_mode} );

    if ( defined($temp_file) ) {

        # Rename can fail in rare race conditions...try multiple times
        #
        for ( my $try = 0 ; $try < 3 ; $try++ ) {
            last if ( rename( $temp_file, $file ) );
        }
        if ( -f $temp_file ) {
            my $error = $!;
            unlink($temp_file);
            die "could not rename '$temp_file' to '$file': $error";
        }
    }
}

sub remove {
    my ( $self, $key ) = @_;

    my $file = $self->path_to_key($key) or return undef;
    unlink($file);
}

sub clear {
    my ($self) = @_;

    $self->_check_default_root;
    my $namespace_dir = $self->path_to_namespace;
    return if !-d $namespace_dir;
    # Appending a UUID to the namespace can push files over PATH_MAX
    # during removal. Use a sibling outside the escaped namespace format.
    my $name = basename($namespace_dir);
    my $id = unique_id();
    my $target = ".$id";
    if ( $^O eq 'MSWin32' && length($target) > length($name) ) {
        # A bare '+' cannot be an escaped namespace. For short names,
        # mix in the UUID rather than using only the per-process counter.
        my $token = sprintf( '%08x', jhash($id) ) . $id;
        $target = length($name) == 1 ? '+' : '.' . substr( $token, 0, length($name) - 1 );
    }
    my $renamed_dir = catdir( dirname($namespace_dir), $target );
    unless ( rename( $namespace_dir, $renamed_dir ) ) {
        return if $!{ENOENT} && !-d $namespace_dir;
        die "could not rename '$namespace_dir' to '$renamed_dir': $!";
    }
    rmtree($renamed_dir);
    die "could not remove '$renamed_dir'"
      if -d $renamed_dir;
}

sub get_keys {
    my ($self) = @_;

    my @filepaths;
    my $re     = quotemeta( $self->file_extension );
    my $wanted = sub { push( @filepaths, $_ ) if -f && /${re}$/ };
    my @keys   = $self->_collect_keys_via_file_find( \@filepaths, $wanted );
    return @keys;
}

sub _collect_keys_via_file_find {
    my ( $self, $filepaths, $wanted ) = @_;

    $self->_check_default_root;
    my $namespace_dir = $self->path_to_namespace;
    return () if !-d $namespace_dir;

    find( { wanted => $wanted, no_chdir => 1 }, $namespace_dir );

    my @keys;
    my $key_start = length($namespace_dir) + 1 + $self->depth * 2;
    my $subtract  = -1 * length( $self->file_extension );
    foreach my $filepath (@$filepaths) {
        my $key = substr( $filepath, $key_start, $subtract );
        $key = $self->unescape_key( join( "", splitdir($key) ) );
        push( @keys, $key );
    }
    return @keys;
}

sub generate_temporary_filename {
    my ( $self, $dir, $file ) = @_;

    # Generate a temporary filename using unique_id - faster than tempfile, as long as
    # we don't need automatic removal.
    # Note: $file not used here, but might be used in an override.
    #
    return fast_catfile( $dir, unique_id() );
}

sub get_namespaces {
    my ($self) = @_;

    $self->_check_default_root;
    my $root_dir = $self->root_dir();
    return () if !-d $root_dir;
    my @contents = read_dir($root_dir);
    my @namespaces =
      map  { $self->unescape_for_filename($_) }
      grep { $self->is_escaped_for_filename($_) }
      grep { -d fast_catdir( $root_dir, $_ ) } @contents;
    return @namespaces;
}

my %hex_strings = map { ( $_, sprintf( "%x", $_ ) ) } ( 0x0 .. 0xf );

sub path_to_key {
    my ( $self, $key, $dir_ref ) = @_;
    return undef if !defined($key);

    $self->_check_default_root;
    my $escaped = $self->escape_key($key);
    my $path = $self->_key_path( $key, $escaped, $dir_ref );
    return $path unless $self->_too_long( $path, $escaped . $self->file_extension );

    # RT #78590: keep accessible legacy files on long-path-aware systems.
    # Rebuild the bucket as well, so keys returned by get_keys still work.
    return $path if -f $path;
    my $digest = $self->digest_key($escaped);
    $path = $self->_key_path( $digest, $digest, $dir_ref );
    croak "Cache path too long even after key digestion; "
        . "shorten root_dir, namespace or file_extension"
      if $self->_too_long( $path, $digest . $self->file_extension );
    return $path;
}

sub _key_path {
    my ( $self, $orig_key, $key, $dir_ref ) = @_;
    my @paths = ( $self->path_to_namespace );

    # Hack: If key is exactly 32 hex chars, assume it's an md5 digest and
    # take a prefix of it for bucket. Digesting will usually happen in
    # transform_key and there's no good way for us to know it occurred.
    #
    if ( $key =~ /^[0-9a-f]{32}$/ ) {
        push( @paths,
            map { substr( $key, $_, 1 ) } ( 0 .. $self->{depth} - 1 ) );
    }
    else {

        # Hash key to a 32-bit integer (using non-escaped key for back compat)
        #
        my $bucket = jhash($orig_key);

        # Create $self->{depth} subdirectories, containing a maximum of 64
        # subdirectories each, by successively shifting 4 bits off the
        # bucket and converting to hex.
        #
        for ( my $d = $self->{depth} ; $d > 0 ; $d-- ) {
            push( @paths, $hex_strings{ $bucket & 0xf } );
            $bucket >>= 4;
        }
    }

    # Join paths together, computing dir separately if $dir_ref was passed.
    #
    my $filename = $key . $self->file_extension;
    my $filepath;
    if ( defined $dir_ref && ref($dir_ref) ) {
        my $dir = fast_catdir(@paths);
        $filepath = fast_catfile( $dir, $filename );
        $$dir_ref = $dir;
    }
    else {
        $filepath = fast_catfile( @paths, $filename );
    }

    return $filepath;
}

1;

__END__

=pod

=head1 NAME

CHI::Driver::File - File-based cache using one file per entry in a multi-level
directory structure

=head1 SYNOPSIS

    use CHI;

    my $cache = CHI->new(
        driver         => 'File',
        root_dir       => '/path/to/cache/root',
        depth          => 3,
        max_key_length => 64
    );

=head1 DESCRIPTION

This cache driver stores data on the filesystem, so that it can be shared
between processes on a single machine, or even on multiple machines if using
NFS.

Each item is stored in its own file. By default, during a set, a temporary file
is created and then atomically renamed to the proper file. While not the most
efficient, it eliminates the need for locking (with multiple overlapping sets,
the last one "wins") and makes this cache usable in environments like NFS where
locking might normally be undesirable.

By default, the base filename is the key itself, with unsafe characters escaped
similar to URL escaping. See L</max_key_length> for when a digest is used.

The files are evenly distributed within a multi-level directory structure with
a customizable L</depth>, to minimize the time needed to search for a given
entry.

=head1 CONSTRUCTOR OPTIONS

When using this driver, the following options can be passed to CHI->new() in
addition to the L<CHI|general constructor options/constructor>.

=over

=item root_dir

Accepts a path string or an object that overloads stringification, such
as L<Path::Tiny>. The driver stores the resulting string.

The cache root defaults to C<< chi-driver-file-<uid> >> in the system
temporary directory, using the effective user ID at construction time.
Except on Windows, the driver creates the default directory with mode
C<0700> and rejects symlinks, directories owned by another user, and
directories with group or other permissions.

To share a cache between users, set C<root_dir> explicitly. The above
checks apply only to the default directory.

=item max_key_length

Defaults to 248. Keys longer than this limit, including keys that grow
past it after escaping, are replaced with a L<digest|CHI/key_digester>.

The driver also checks the filename including C<file_extension> and the
absolute path including C<root_dir>, the namespace and bucket directories.
If either exceeds the platform's reported limit, the driver uses a digest
without changing C<max_key_length>. Existing files that are accessible at
their original paths keep their names. C<get_keys> returns the digest for
keys stored under a digest.

On Windows the path limit is capped at 260 UTF-16 code units including
the terminating NUL. The filename limit defaults to 255. Leave enough room
for the temporary file used during writes. If even the digest or temporary
file cannot fit, use a shorter root directory or namespace.

=item depth

The number of subdirectories deep to place cache files. Defaults to 2. This
should be large enough that no leaf directory has more than a few hundred
files. Each non-leaf directory contains up to 16 subdirectories (0-9, A-F).

=item dir_create_mode

Permissions mode to use when creating directories. Defaults to 0775.

=item file_create_mode

Permissions mode to use when creating files, modified by the current umask.
Defaults to 0666.

=item file_extension

Extension to append to filename. Default is C<.dat>.

=back

=head1 METHODS

=over

=item path_to_key ( $key )

Returns the full path to the cache file representing $key, whether or not that
entry exists. Throws an exception if the path still exceeds the reported
limit after replacing the key with a digest.

=item path_to_namespace

Returns the full path to the directory representing this cache's namespace,
whether or not it has any entries.

=back

=head1 TEMPORARY FILE RENAME

By default, during a set, a temporary file is created and then atomically
renamed to the proper file.  This eliminates the need for locking. You can
subclass and override method I<generate_temporary_filename> to either change
the path of the temporary filename, or skip the temporary file and rename
altogether by having it return undef.

=cut
