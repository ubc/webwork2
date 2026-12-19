#!/usr/bin/env perl

# WeBWorK::Utils::Logs::writeLog locks the log file while it appends a line. Log files are on EFS, where a blocking
# flock that has to wait is only retried after 1, 2, 4, 8, 16 and then every 30 seconds, so during a burst of requests
# for one course a worker could wait 61 seconds and miss hypnotoad's heartbeat. writeLog now polls a non-blocking lock
# for a bounded time and, if the file stays locked, writes the line anyway with a notice on STDERR.
#
# Local files have the same flock semantics between processes, which is what these tests check; the EFS retry timing
# itself can only be seen on EFS.

use strict;
use warnings;

use Test::More;
use FindBin;
use File::Temp  qw(tempdir);
use Fcntl       qw(:flock);
use POSIX       qw(_exit);
use Time::HiRes qw(time sleep);

# Date::Format (TimeDate) is in the image but not in the CI container; writeLog only needs time2str.
BEGIN {
	$INC{'Date/Format.pm'} = __FILE__;

	package Date::Format;
	use parent 'Exporter';
	our @EXPORT = qw(time2str);
	sub time2str { return 'Thu Dec 10 18:29:59 2026' }
}

use lib "$FindBin::Bin/../lib";
use WeBWorK::Utils::Logs qw(writeLog);

my $dir  = tempdir(CLEANUP => 1);
my $file = "$dir/logs/timing.log";
my $ce   = { webworkDirs => { root => $dir }, webworkFiles => { logs => { timing => $file } } };
mkdir "$dir/logs";

# Hold an exclusive lock on $file in a child process for $seconds. Returns once the child has the lock.
sub hold_lock {
	my ($seconds) = @_;
	pipe(my $ready_r, my $ready_w) or die "pipe: $!";
	my $pid = fork // die "fork: $!";
	if ($pid == 0) {
		close $ready_r;
		open my $fh, '>>', $file or _exit(1);
		flock $fh, LOCK_EX or _exit(2);
		print $ready_w "locked\n";
		close $ready_w;
		sleep $seconds;
		_exit(0);
	}
	close $ready_w;
	my $line = <$ready_r>;
	die "child did not take the lock\n" unless ($line // '') eq "locked\n";
	return $pid;
}

sub lines_in_file {
	open my $fh, '<', $file or return ();
	return grep {/\S/} <$fh>;
}

# Run writeLog, returning (seconds taken, what was printed to STDERR).
sub timed_write {
	my ($message) = @_;
	my $stderr    = '';
	my $start     = time;
	{
		local *STDERR;
		open STDERR, '>', \$stderr or die "cannot capture STDERR: $!";
		writeLog($ce, 'timing', $message);
	}
	return (time - $start, $stderr);
}

subtest 'uncontended write' => sub {
	my ($took, $stderr) = timed_write('first line');
	cmp_ok($took, '<', 0.5, 'returns at once');
	is($stderr, '', 'no notice');
	is_deeply([ lines_in_file() ], ["[Thu Dec 10 18:29:59 2026] first line\n"], 'line written with the date');
};

subtest 'lock released while polling: waits only as long as the holder' => sub {
	local $WeBWorK::Utils::Logs::LOCK_WAIT_SECONDS = 5;
	my $pid = hold_lock(0.6);
	my ($took, $stderr) = timed_write('second line');
	waitpid $pid, 0;
	cmp_ok($took, '>=', 0.4, 'waited for the holder');
	cmp_ok($took, '<',  1.5, 'and took the lock soon after it was released');
	is($stderr,               '',                                         'no notice');
	is((lines_in_file())[-1], "[Thu Dec 10 18:29:59 2026] second line\n", 'line written');
};

subtest 'lock never released in time: bounded wait, line still written, notice without the message' => sub {
	local $WeBWorK::Utils::Logs::LOCK_WAIT_SECONDS = 0.3;
	my $pid = hold_lock(5);
	my ($took, $stderr) = timed_write('third line for a user');
	kill 'TERM', $pid;
	waitpid $pid, 0;
	cmp_ok($took, '>=', 0.25, 'tried for the configured time');
	cmp_ok($took, '<',  1.5,  'but not until the holder let go');
	like(
		$stderr,
		qr/^Writing to the timing log without a lock: it stayed locked for 0\.3 seconds \(\Q$file\E\)\.$/,
		'notice names the facility and file'
	);
	unlike($stderr, qr/third line|user/, 'notice does not contain the message');
	is((lines_in_file())[-1], "[Thu Dec 10 18:29:59 2026] third line for a user\n", 'line written anyway');
};

subtest 'lock_log_file' => sub {
	local $WeBWorK::Utils::Logs::LOCK_WAIT_SECONDS = 0.2;
	open my $fh, '>>', $file or die $!;
	ok(WeBWorK::Utils::Logs::lock_log_file($fh), 'free lock is taken');
	close $fh;

	my $pid = hold_lock(5);
	open $fh, '>>', $file or die $!;
	my $start = time;
	ok(!WeBWorK::Utils::Logs::lock_log_file($fh), 'held lock is not taken');
	cmp_ok(time - $start, '<', 1, 'gives up after LOCK_WAIT_SECONDS');
	close $fh;
	kill 'TERM', $pid;
	waitpid $pid, 0;
};

subtest 'no log file defined for the facility' => sub {
	my $warning = '';
	local $SIG{__WARN__} = sub { $warning .= shift };
	writeLog($ce, 'no_such_facility', 'x');
	like($warning, qr/There is no webwork log file for the no_such_facility facility defined/, 'warns as before');
};

done_testing();
