package CHI::Driver::DB_File;

use strict;
use warnings;
use Carp qw(croak);
use DB_File qw($DB_HASH R_FIRST R_NEXT);
use Fcntl qw(O_RDONLY O_RDWR O_CREAT :flock);
use File::Spec::Functions qw(catdir catfile tmpdir);
use Moo;
use MooX::Types::MooseLike::Base qw(Str);
use overload ();
use Scalar::Util qw(blessed);

extends 'CHI::Driver';

# O_NOFOLLOW is optional (notably absent on Windows). Probe once without
# disturbing a caller's pending exception during cache operations.
my $nofollow;
{
    local $@;
    $nofollow = eval { Fcntl::O_NOFOLLOW() } || 0;
}

has root_dir => (
    is => 'ro', isa => Str,
    coerce => sub {
        my ($path) = @_;
        return "$path" if blessed($path) && overload::Method( $path, '""' );
        return $path;
    },
    default => sub { catdir( tmpdir(), 'chi-driver-db_file-' . $> ) },
);

# Hex keeps delimiters, Windows device names and case folding out of filenames.
has _base => ( is => 'lazy', init_arg => undef );

sub _build__base {
    my ($self) = @_;
    my $bytes = $self->encode_key( $self->namespace );
    croak 'DB_File namespace exceeds 120 UTF-8 bytes' if length($bytes) > 120;
    return catfile( $self->root_dir, 'chi-' . unpack( 'H*', $bytes ) );
}

sub _check_path {
    my ( $path, $directory ) = @_;
    my @st = lstat($path);
    return 0 if !@st && $!{ENOENT};
    croak "Cannot inspect $path: $!" unless @st;
    croak "Unsafe cache path: $path" unless ( $directory ? -d _ : -f _ );
    if ( $^O ne 'MSWin32' ) {
        croak "Unsafe cache permissions or owner: $path"
          if $st[4] != $> || ( $st[2] & 0077 );
        croak "Multiple links to cache file: $path"
          if !$directory && $st[3] != 1;
    }
    return 1;
}

sub _check_root {
    my ($self) = @_;
    my $root = $self->root_dir;
    croak 'Invalid root_dir' unless length($root) && $root !~ /\0/;
    $root = File::Spec->canonpath($root);
    return if _check_path( $root, 1 );
    mkdir( $root, 0700 ) or $!{EEXIST} or croak "Cannot create $root: $!";
    _check_path( $root, 1 ) or croak "Missing cache directory: $root";
}

# Never lock the DB handle itself. Berkeley DB can read cached pages at
# open and flush them at close. Both must happen inside the same lock.
# The separate lock inode survives clear(), even with waiters in flight.
sub _lock {
    my ( $self, $mode ) = @_;
    $self->_check_root;
    my $path = $self->_base . '.lock';
    _check_path( $path, 0 );
    sysopen( my $lock, $path, O_RDWR | O_CREAT | $nofollow, 0600 )
      or croak "Cannot open $path: $!";
    flock( $lock, $mode ) or croak "Cannot lock $path: $!";
    _check_path( $path, 0 ) or croak "Missing lock: $path";
    if ( $^O ne 'MSWin32' ) {
        my @named = lstat($path);
        my @opened = stat($lock);
        croak "Lock replaced: $path"
          unless @named && @opened
          && $opened[0] == $named[0] && $opened[1] == $named[1];
    }
    return $lock;
}

sub _with_db {
    my ( $self, $flags, $action ) = @_;
    my $write = $flags & O_RDWR;
    my $lock = $self->_lock( $write ? LOCK_EX : LOCK_SH );
    my $path = $self->_base . '.db';
    return undef unless _check_path( $path, 0 ) || ( $flags & O_CREAT );

    my $result;
    {
        # Keep the only handle in this inner scope, including on exceptions.
        my $db = DB_File->TIEHASH( $path, $flags, 0600, $DB_HASH )
          or croak "Cannot open $path: $!";
        $result = $action->($db);
        croak "Cannot sync $path: $!" if $write && $db->sync != 0;
    }
    return $result;
}

sub _read_value {
    my ( $db, $key ) = @_;
    my $status = $db->get( $key, my $value );
    return undef if $status == 1;
    croak "DB_File get failed: $!" if $status != 0;
    return $value;
}

sub fetch {
    my ( $self, $key ) = @_;
    return $self->_with_db( O_RDONLY, sub { _read_value( $_[0], $key ) } );
}

# Keep both halves of a read-modify-write under one exclusive lock.
sub append {
    my ( $self, $key, $suffix ) = @_;
    return $self->_with_db( O_RDWR, sub {
        my ($db) = @_;
        my $value = _read_value( $db, $key );
        return undef unless defined $value;
        $db->put( $key, $value . $suffix ) == 0 or croak "DB_File put failed: $!";
        return 1;
    } );
}

sub store {
    my ( $self, $key, $value ) = @_;
    return $self->_with_db( O_RDWR | O_CREAT, sub {
        $_[0]->put( $key, $value ) == 0 or croak "DB_File put failed: $!";
        return 1;
    } );
}

sub remove {
    my ( $self, $key ) = @_;
    return $self->_with_db( O_RDWR, sub {
        my $status = $_[0]->del($key);
        croak "DB_File del failed: $!" if $status < 0;
        return $status == 0;
    } );
}

sub get_keys {
    my ($self) = @_;
    my $keys = $self->_with_db( O_RDONLY, sub {
        my ($db) = @_;
        my ( $key, $value, @keys );
        my $status = $db->seq( $key, $value, R_FIRST );
        while ( $status == 0 ) {
            push @keys, $key;
            $status = $db->seq( $key, $value, R_NEXT );
        }
        croak "DB_File seq failed: $!" if $status != 1;
        return \@keys;
    } ) || [];
    return @$keys;
}

sub clear {
    my $self = shift;
    croak 'clear takes no arguments' if @_;
    my $lock = $self->_lock(LOCK_EX);
    my $path = $self->_base . '.db';
    if ( _check_path( $path, 0 ) ) {
        unlink($path) or croak "Cannot remove $path: $!";
    }
    return 1;
}

sub get_namespaces {
    my ($self) = @_;
    $self->_check_root;
    opendir( my $dh, $self->root_dir ) or croak "Cannot list root_dir: $!";
    my @names;
    while ( defined( my $file = readdir($dh) ) ) {
        next unless $file =~ /\Achi-((?:[0-9a-f]{2}){0,120})\.db\z/;
        my $bytes = pack( 'H*', $1 );
        next unless _check_path( catfile( $self->root_dir, $file ), 0 );
        push @names, $self->decode_key($bytes);
    }
    return @names;
}

1;

__END__

=head1 NAME

CHI::Driver::DB_File - Local cache using one Berkeley DB file per namespace

=head1 SYNOPSIS

    use CHI;

    my $cache = CHI->new(
        driver    => 'DB_File',
        namespace => 'products',
        root_dir  => '/var/cache/myapp',
    );

=head1 DESCRIPTION

This driver requires L<DB_File>, an optional Perl extension built with
Berkeley DB support. Other CHI drivers do not require it. Each namespace
uses a hash database and a separate lock file. Namespace names are limited
to 120 UTF-8 bytes and encoded as hex for use in filenames.

=head1 OPTIONS

=over 4

=item root_dir

A directory path or stringifiable path object. Defaults to
C<< chi-driver-db_file-<uid> >> under the system temporary directory.
The parent directory must exist and prevent other users from replacing
the cache directory. Use a dedicated local directory trusted by all
participating processes. Never read cache files from untrusted sources.

On Unix the driver creates the directory with mode 0700 and files with
mode 0600, subject to umask. It rejects symlinks, other owners, group or
other permissions and multiply linked files, including in an explicit
root. On Windows use a private directory protected by appropriate ACLs.

=back

=head1 LOCKING

Use a local filesystem with reliable C<flock> support. Readers share a
lock. Writers, including C<append> and C<clear>, take an exclusive lock.
Each database handle is opened after locking and closed before unlocking.
Writes are synced before closing. No database handles persist between
operations. Do not remove lock files or modify the database externally
while the cache is in use. C<clear> leaves the lock file in place.

Locking protects individual backend operations. A sequence of calls such
as C<get> followed by C<set>, or a C<compute_scalar> callback, is not a
transaction. Namespace enumeration is a directory snapshot without a
global lock. Berkeley DB crash recovery is not provided by this driver.

=cut
