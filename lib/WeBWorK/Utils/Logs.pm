package WeBWorK::Utils::Logs;
use Mojo::Base 'Exporter', -signatures;

use Fcntl qw(:flock);
use Date::Format;
use Time::HiRes ();

use WeBWorK::Utils::Files qw(surePathToFile);

our @EXPORT_OK = qw(
	writeCourseLog
	writeLog
	writeTimingLogEntry
);

# ubc custom: how long writeLog keeps trying to lock a log file, and how often it tries. See lock_log_file.
our $LOCK_WAIT_SECONDS  = 10;
our $LOCK_RETRY_SECONDS = 0.05;

# Note the $time and $logType parameters of this method are only intended to be
# used internally by this file, and so are not documented in the POD.
sub writeLog ($ce, $facility, $message, $time = time, $logType = 'webwork') {
	my ($fileType, $dirType) = ("${logType}Files", "${logType}Dirs");

	unless ($ce->{$fileType}{logs}{$facility}) {
		warn "There is no $logType log file for the $facility facility defined.\n";
		return;
	}

	# Do not attempt to write the log if the root directory that the log file lives under does not exist.
	# surePathToFile takes the mode for the directories it creates from that root, so a missing root makes it die
	# inside its own eval and emit three unrelated warnings before the open below fails anyway. For course logs
	# that root is the course directory, so this is reachable whenever a course log is written for a course that
	# does not exist, such as a login attempt against a course that is not installed.
	unless (-d $ce->{$dirType}{root}) {
		warn "Not writing to the $facility $logType log: "
			. "the log root directory $ce->{$dirType}{root} does not exist.\n";
		return;
	}

	surePathToFile($ce->{$dirType}{root}, $ce->{$fileType}{logs}{$facility});

	if (open my $LOG, '>>:encoding(UTF-8)', $ce->{$fileType}{logs}{$facility}) {
		# ubc custom: poll for the lock instead of blocking (see lock_log_file). If it stays locked, write the line
		# anyway rather than lose it or hold up the request any longer. The notice goes to STDERR, not warn, so that it
		# is not shown on the page, and it never contains the message.
		print STDERR "Writing to the $facility log without a lock: it stayed locked for $LOCK_WAIT_SECONDS seconds "
			. "($ce->{$fileType}{logs}{$facility}).\n"
			unless lock_log_file($LOG);
		print $LOG '[', time2str('%a %b %d %H:%M:%S %Y', $time), "] $message\n";
		close $LOG;
	} else {
		warn "failed to open $ce->{$fileType}{logs}{$facility} for writing: $!";
	}

	return;
}

sub writeCourseLog ($ce, $facility, $message, $time = time) {
	writeLog($ce, $facility, $message, $time, 'course');
	return;
}

# ubc custom. Log files are on EFS (NFS). When a blocking flock there has to wait, the Linux NFS client is not told when
# the lock is released (EFS sends no lock callbacks): it asks again after 1, 2, 4, 8 and 16 seconds and then every 30
# seconds, while other processes keep taking the lock in between. During a burst of requests for one course a write
# to that course's log could wait 61 seconds, and a worker waiting in flock cannot answer hypnotoad's heartbeat. Each
# writer holds the lock for only milliseconds, so try a non-blocking lock every $LOCK_RETRY_SECONDS seconds instead, for
# up to $LOCK_WAIT_SECONDS seconds. Returns true if the lock was taken.
sub lock_log_file ($fh) {
	my $deadline = Time::HiRes::time() + $LOCK_WAIT_SECONDS;
	while (1) {
		return 1 if flock($fh, LOCK_EX | LOCK_NB);
		return 0 if Time::HiRes::time() >= $deadline;
		Time::HiRes::sleep($LOCK_RETRY_SECONDS);
	}
}

sub writeTimingLogEntry ($ce, $route, $details) {
	writeLog($ce, 'timing', "$$ " . time . " - $route [$details]");
	return;
}

1;

=head1 NAME

WeBWorK::Utils::Logs - contains utility subroutines for writing logs to files.

=head2 writeLog

Usage: C<writeLog($ce, $facility, $message)>

Write to the log file specified by C<$facility>, where C<$facility> is a key
specified in the C<$webworkFiles{logs}> hash from the course environment. A
valid C<WeBWorK::CourseEnvironment> object must be specified by C<$ce>. The
format of the message written to the log file is

    [formatted date & time] $message

The line is appended under an exclusive lock on the file. (UBC custom) The lock
is polled for, without blocking, for up to C<$WeBWorK::Utils::Logs::LOCK_WAIT_SECONDS>
seconds (10); if the file is still locked after that, the line is written without
the lock and a notice naming the facility and file (not the message) is printed to
STDERR.

Nothing is written and a warning is issued if the root directory that the log
file lives under does not exist. For course logs that root is the course
directory, so writing a log will never create a directory for a course that is
not installed.

=head2 writeCourseLog

Usage: C<writeCourseLog($ce, $facility, $message, $time)>

Write to the course log file specified by C<$facility>, where C<$facility> is a
key in the C<$courseFiles{logs}> hash from the course environment.  A valid
C<$WeBWorK::CourseEnvironment> object must be specified in C<$ce>.  The C<$time>
argument is optional, and the current time will be used if it is not provided.
The format of the message written to the log file is

    [formatted date & time] $message

=head2 writeTimingLogEntry

Usage: C<writeTimingLogEntry($ce, $route, $details)>

Write to the timing log.  A valid C<$WeBWorK::CourseEnvironment> object must be
specified in C<$ce>.  The C<$route> should be the URL path for the current
route.  The format of the message written to the log file is

    [formatted date & time] processID unixTime - $route [$details]

Note that the C<$details> argument should not be wrapped in brackets since that
will be done by this method.

=cut
