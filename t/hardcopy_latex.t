#!/usr/bin/env perl

# WeBWorK::Utils::HardcopyLatex runs the TeX to PDF step of a hardcopy in a subprocess. Run with a plain system()
# it blocked the worker's event loop for minutes on large sets, so hypnotoad found no heartbeat and killed the worker,
# dropping downloads and leaving users' one-per-user markers behind (webwork-prod, December 2026).

use strict;
use warnings;

use Test::More;
use FindBin;
use File::Temp  qw(tempdir);
use Time::HiRes qw(time);

BEGIN {
	plan skip_all => 'Mojolicious is not installed' unless eval { require Mojo::IOLoop; 1 };
	plan skip_all => 'timeout(1) is not installed'  unless grep { -x "$_/timeout" } split(/:/, $ENV{PATH} // '');
}

use lib "$FindBin::Bin/../lib";
use WeBWorK::Utils::HardcopyLatex;

# Runs the command and returns its wait status (or the rejection), how long it took, and how often a 50 ms timer
# fired meanwhile.
sub run_and_watch {
	my ($command, $timeout) = @_;
	my $ticks = 0;
	my $timer = Mojo::IOLoop->recurring(0.05 => sub { $ticks++ });
	my $start = time;
	my ($status, $error);
	WeBWorK::Utils::HardcopyLatex::run_p($command, $timeout)
		->then(sub { $status = shift }, sub { $error = shift })
		->wait;
	Mojo::IOLoop->remove($timer);
	return ($status, time - $start, $ticks, $error);
}

subtest 'HARDCOPY_TIME_LIMIT parsing' => sub {
	local %ENV = %ENV;
	my $default = $WeBWorK::Utils::HardcopyLatex::DEFAULT_TIME_LIMIT_SECONDS;
	cmp_ok($default + $WeBWorK::Utils::HardcopyLatex::KILL_AFTER_SECONDS,
		'<', 300, 'by default a hardcopy ends before the IT edge (and a stale marker) gives up on it');

	delete $ENV{HARDCOPY_TIME_LIMIT};
	is(WeBWorK::Utils::HardcopyLatex::time_limit_seconds(), $default, 'unset means the default');
	$ENV{HARDCOPY_TIME_LIMIT} = '';
	is(WeBWorK::Utils::HardcopyLatex::time_limit_seconds(), $default, 'empty means the default');
	$ENV{HARDCOPY_TIME_LIMIT} = '120';
	is(WeBWorK::Utils::HardcopyLatex::time_limit_seconds(), 120, 'a whole number is the limit');

	my @warnings;
	local $SIG{__WARN__} = sub { push @warnings, @_ };
	for my $bad ('0', '-5', '2.5', 'ten') {
		$ENV{HARDCOPY_TIME_LIMIT} = $bad;
		is(WeBWorK::Utils::HardcopyLatex::time_limit_seconds(), $default, "'$bad' means the default");
	}
	is(scalar @warnings, 4, '... with a warning for each');
	like($warnings[0], qr/must be a whole number/, '... saying what is wrong');
};

subtest 'deadline and seconds_left' => sub {
	local $ENV{HARDCOPY_TIME_LIMIT} = 120;
	my $now      = CORE::time;
	my $deadline = WeBWorK::Utils::HardcopyLatex::deadline();
	ok($deadline >= $now + 120 && $deadline <= $now + 121, 'the deadline is the time limit from now');
	my $left = WeBWorK::Utils::HardcopyLatex::seconds_left($deadline);
	ok($left >= 119 && $left <= 120, "seconds_left counts down to it ($left)");
	is(WeBWorK::Utils::HardcopyLatex::seconds_left($now - 30), 1, 'a deadline already past leaves 1 second');
};

subtest 'the event loop keeps running while the command runs' => sub {
	my ($status, $elapsed, $ticks) = run_and_watch('sleep 1', 30);
	is($status, 0, 'the command succeeded');
	cmp_ok($elapsed, '>=', 0.9, 'the command really ran for a second');
	cmp_ok($ticks,   '>=', 10,  "a 50 ms timer kept firing meanwhile ($ticks times), so a heartbeat would too");
};

subtest 'the wait status is passed back' => sub {
	my $dir = tempdir(CLEANUP => 1);
	my ($status) = run_and_watch("cd '$dir' && echo hello >out.txt && exit 3", 30);
	is($status >> 8, 3, 'exit status');
	ok(-e "$dir/out.txt", 'the command ran in its own shell, cd included');

	($status) = run_and_watch('kill -TERM $$', 30);
	is($status & 127, 15, 'a command killed by a signal shows the signal, as system() would');
};

subtest 'a command that runs too long is stopped, with everything it started' => sub {
	my $dir = tempdir(CLEANUP => 1);

	# The background job would write its file 3 seconds after the limit, unless it is stopped with the shell.
	my ($status, $elapsed) = run_and_watch("(sleep 4; touch '$dir/late') & wait", 1);
	is($status >> 8, 124, 'timeout(1) reports that it stopped the command');
	cmp_ok($elapsed, '<', 3.5, 'stopped at the limit, not when the command would have finished');

	sleep 4;
	ok(!-e "$dir/late", "the command's background job was stopped too");
};

subtest 'a command that cannot be run at all' => sub {
	local $ENV{PATH} = '/nonexistent';
	my ($status, undef, undef, $error) = run_and_watch('true', 30);
	ok(!defined $status, 'no wait status');
	like($error // '', qr/Could not run timeout/, 'the promise is rejected, saying why');
};

done_testing;
