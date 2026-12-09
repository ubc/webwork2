package WeBWorK::Utils::HardcopyLimit;

=head1 NAME

WeBWorK::Utils::HardcopyLimit - limit how many hardcopies are generated at once.

=head1 DESCRIPTION

A hardcopy holds a server worker for as long as it takes to render every problem
and run LaTeX, which can be minutes, and uses far more memory than an ordinary
page. A burst of hardcopy requests can therefore run a server out of memory.

Two independent limits, both off unless configured with environment variables:

=over

=item HARDCOPY_MAX_CONCURRENT

How many hardcopies may be generated at once on this host. Unset or 0 means no
limit. Each slot is an exclusive C<flock> on a file in a host-local directory
(C<HARDCOPY_SLOT_DIR>, default F<webwork2-hardcopy-slots> under the system temp
directory). The kernel drops the lock when the holder exits, so a worker that is
killed gives its slot back. Do not point C<HARDCOPY_SLOT_DIR> at storage shared
between hosts.

=item HARDCOPY_ONE_PER_USER

When true, a user may have only one hardcopy being generated at a time. This is
enforced with a marker file in the user's hardcopy directory, so it holds across
hosts that share the WeBWorK tmp directory. A marker older than
C<$USER_MARKER_STALE_SECONDS> is assumed to belong to a request that died
without cleaning up, and is replaced.

=back

Requests beyond either limit are refused at once rather than queued: a waiting
request would still hold a server worker.

This module uses only core Perl so that it can be unit tested without the rest
of WeBWorK.

=cut

use strict;
use warnings;

use Fcntl      qw(:flock O_CREAT O_EXCL O_WRONLY);
use File::Path qw(make_path);
use File::Spec;

our $USER_MARKER_NAME          = '.hardcopy-in-progress';
our $USER_MARKER_STALE_SECONDS = 300;

# HARDCOPY_MAX_CONCURRENT: hardcopies generated at once on this host. Unset or 0 means no limit.
sub max_concurrent {
	my $value = $ENV{HARDCOPY_MAX_CONCURRENT} // '';
	return 0          if $value eq '';
	return 0 + $value if $value =~ /^\d+$/;
	warn "HARDCOPY_MAX_CONCURRENT must be a whole number, not '$value'. Running without a hardcopy limit.\n";
	return 0;
}

sub one_per_user {
	return $ENV{HARDCOPY_ONE_PER_USER} ? 1 : 0;
}

sub slot_dir {
	return $ENV{HARDCOPY_SLOT_DIR} || File::Spec->catdir(File::Spec->tmpdir, 'webwork2-hardcopy-slots');
}

# make_path only warns when it fails; die instead so the caller can tell a broken limit from a refused request.
sub _make_dir {
	my $dir = shift;
	return if -d $dir;
	make_path($dir, { error => \my $errors });
	die "Cannot create directory $dir: " . join('; ', map { values %$_ } @$errors) . "\n" unless -d $dir;
	return;
}

# Returns a guard that holds a slot until it goes out of scope, or undef if every slot is in use. With no limit
# configured it returns a guard that holds nothing. Dies only if the slot directory or files cannot be created.
sub acquire_slot {
	my ($max, $dir) = @_;
	$max //= max_concurrent();
	return WeBWorK::Utils::HardcopyLimit::Guard->new unless $max;

	$dir //= slot_dir();
	_make_dir($dir);

	for my $i (1 .. $max) {
		my $file = File::Spec->catfile($dir, "slot-$i");
		open(my $fh, '>>', $file) or die "Cannot open hardcopy slot file $file: $!\n";
		return WeBWorK::Utils::HardcopyLimit::Guard->new(fh => $fh) if flock($fh, LOCK_EX | LOCK_NB);
		close $fh;
	}
	return;
}

# Returns a guard that marks a hardcopy as in progress for the user owning $user_dir until it goes out of scope,
# or undef if one is already in progress. Dies only if the directory or marker cannot be created.
sub acquire_user_marker {
	my ($user_dir, $stale_seconds) = @_;
	$stale_seconds //= $USER_MARKER_STALE_SECONDS;

	_make_dir($user_dir);
	my $marker = File::Spec->catfile($user_dir, $USER_MARKER_NAME);

	for my $attempt (1, 2) {
		if (sysopen(my $fh, $marker, O_CREAT | O_EXCL | O_WRONLY)) {
			# A unique token, so that a request whose stale marker was reclaimed doesn't delete the new owner's.
			my $token = join('-', $$, time, int(rand(1e9)));
			print $fh "$token\n";
			close $fh;
			return WeBWorK::Utils::HardcopyLimit::Guard->new(marker => $marker, token => $token);
		}
		die "Cannot create hardcopy marker $marker: $!\n" unless -e $marker;

		# The marker exists. Reclaim it once if it is stale, otherwise the user already has a hardcopy running.
		my $mtime = (stat $marker)[9];
		return if $attempt == 2 || !defined $mtime || time - $mtime < $stale_seconds;
		unlink $marker;
	}
	return;
}

# The hardcopy form's script (htdocs/js/Hardcopy/hardcopy.js) sends a random token with the request, and the server
# sends a cookie named DOWNLOAD_COOKIE_<token> with the file, so the page can tell that its download has started. The
# token is in the name rather than the value so that hardcopies in two tabs can't overwrite each other's cookie.
our $DOWNLOAD_COOKIE = 'WeBWorK.hardcopy_download';

# Returns the token if it is safe to put in a cookie name, otherwise undef.
sub download_token {
	my $token = shift;
	return defined $token && $token =~ /\A[a-z0-9]{8,64}\z/ ? $token : undef;
}

# Returns the cookie name for the token, or undef if the token is not valid.
sub download_cookie_name {
	my $token = download_token(shift);
	return defined $token ? "${DOWNLOAD_COOKIE}_$token" : undef;
}

package WeBWorK::Utils::HardcopyLimit::Guard;

# Problem rendering forks, and a forked child holds a copy of the guard. Only the process that took the guard
# releases it, so a child that exits normally can't free the slot or delete the marker early.
sub new {
	my ($class, %args) = @_;
	return bless { %args, pid => $$ }, $class;
}

sub release {
	my $self = shift;
	return unless $self->{pid} == $$;
	if (my $fh     = delete $self->{fh}) { close $fh }
	if (my $marker = delete $self->{marker}) {
		my $token = '';
		if (open(my $in, '<', $marker)) {
			$token = <$in> // '';
			close $in;
			chomp $token;
		}
		unlink $marker if $token eq $self->{token};
	}
	return;
}

sub DESTROY { $_[0]->release }

1;
