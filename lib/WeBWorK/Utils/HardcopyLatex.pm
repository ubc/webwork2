package WeBWorK::Utils::HardcopyLatex;

=head1 NAME

WeBWorK::Utils::HardcopyLatex - run the TeX to PDF step of a hardcopy without
blocking the server worker.

=head1 DESCRIPTION

UBC custom. Converting a hardcopy's TeX to PDF (C<$externalPrograms{latex2pdf}>)
can take minutes for a large set. Run with a plain C<system> call it stops the
worker's event loop for that long, so the worker misses hypnotoad's heartbeat
and is killed (C<heartbeat_timeout>, then C<graceful_timeout>). That drops any
download still in progress and leaves the user's
L<WeBWorK::Utils::HardcopyLimit> marker behind, which refuses their next
hardcopy until the marker goes stale.

C<run_p> runs the command in a subprocess instead, the same way problems are
rendered (L<WeBWorK::Utils::Rendering/renderPG>), so the worker keeps answering
the heartbeat while it waits. A worker that is already stopping gracefully (for
example after its last C<accepts> connection) still gets only
C<graceful_timeout> to finish.

The heartbeat used to bound a run that hangs, so the command now runs under
C<timeout(1)> instead, and is stopped when the hardcopy has taken
C<HARDCOPY_TIME_LIMIT> seconds in all (default 280). The UBC IT edge gives up on
a request after 300 seconds, so nobody is waiting for the PDF after that, and a
user's one-per-user marker is treated as stale after 300 seconds, so a request
must not outlive it.

=cut

use strict;
use warnings;

use Mojo::IOLoop;

our $DEFAULT_TIME_LIMIT_SECONDS = 280;
our $KILL_AFTER_SECONDS         = 10;

# HARDCOPY_TIME_LIMIT: seconds a hardcopy may take before LaTeX is stopped. Unset means the default.
sub time_limit_seconds {
	my $value = $ENV{HARDCOPY_TIME_LIMIT} // '';
	return $DEFAULT_TIME_LIMIT_SECONDS if $value eq '';
	return 0 + $value                  if $value =~ /^[1-9]\d*$/;
	warn "HARDCOPY_TIME_LIMIT must be a whole number of seconds, not '$value'. "
		. "Using $DEFAULT_TIME_LIMIT_SECONDS.\n";
	return $DEFAULT_TIME_LIMIT_SECONDS;
}

# The time (as from time()) by which a hardcopy started now must be finished.
sub deadline {
	return time + time_limit_seconds();
}

# Whole seconds until $deadline, but at least 1 so that a late command is still run and reported as stopped.
sub seconds_left {
	my $deadline = shift;
	my $left     = $deadline - time;
	return $left >= 1 ? $left : 1;
}

# Runs $command with /bin/sh in a subprocess, stopping it (and anything it started) after $timeout seconds. Returns
# a Mojo::Promise that resolves to the command's wait status, as system() would return it, or is rejected if the
# command could not be run at all.
sub run_p {
	my ($command, $timeout) = @_;
	return Mojo::IOLoop->subprocess->run_p(sub {
		system('timeout', '--kill-after', $KILL_AFTER_SECONDS, $timeout, '/bin/sh', '-c', $command);
		die "Could not run timeout(1): $!\n" if $? == -1;
		return $?;
	});
}

1;
