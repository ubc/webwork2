#!/usr/bin/env perl

# WeBWorK::Utils::HardcopyLimit caps how many hardcopies are generated at once. A hardcopy holds a server worker
# for minutes and uses far more memory than an ordinary page; on 2026-12-04 a burst of PDF requests for one set
# ran five web servers out of memory.
#
# Two limits, both off unless configured:
#   HARDCOPY_MAX_CONCURRENT  hardcopies at once on one host, enforced with flock slots that the kernel frees when
#                            the holder dies;
#   HARDCOPY_ONE_PER_USER    one hardcopy at a time per user, enforced with a marker file in the user's (shared)
#                            hardcopy directory that is reclaimed once stale.

use strict;
use warnings;

use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use POSIX      qw(_exit);

use lib "$FindBin::Bin/../lib";
use WeBWorK::Utils::HardcopyLimit;

subtest 'HARDCOPY_MAX_CONCURRENT parsing' => sub {
	local %ENV = %ENV;
	delete $ENV{HARDCOPY_MAX_CONCURRENT};
	is(WeBWorK::Utils::HardcopyLimit::max_concurrent(), 0, 'unset means no limit');
	$ENV{HARDCOPY_MAX_CONCURRENT} = '';
	is(WeBWorK::Utils::HardcopyLimit::max_concurrent(), 0, 'empty means no limit');
	$ENV{HARDCOPY_MAX_CONCURRENT} = '0';
	is(WeBWorK::Utils::HardcopyLimit::max_concurrent(), 0, '0 means no limit');
	$ENV{HARDCOPY_MAX_CONCURRENT} = '4';
	is(WeBWorK::Utils::HardcopyLimit::max_concurrent(), 4, 'a whole number is the limit');

	$ENV{HARDCOPY_MAX_CONCURRENT} = 'four';
	my @warnings;
	local $SIG{__WARN__} = sub { push @warnings, @_ };
	is(WeBWorK::Utils::HardcopyLimit::max_concurrent(), 0, 'garbage means no limit');
	like($warnings[0] // '', qr/must be a whole number/, '... and says so');
};

subtest 'HARDCOPY_ONE_PER_USER parsing' => sub {
	local %ENV = %ENV;
	delete $ENV{HARDCOPY_ONE_PER_USER};
	is(WeBWorK::Utils::HardcopyLimit::one_per_user(), 0, 'unset is off');
	$ENV{HARDCOPY_ONE_PER_USER} = '0';
	is(WeBWorK::Utils::HardcopyLimit::one_per_user(), 0, '0 is off');
	$ENV{HARDCOPY_ONE_PER_USER} = '1';
	is(WeBWorK::Utils::HardcopyLimit::one_per_user(), 1, '1 is on');
};

subtest 'no limit configured' => sub {
	my $dir    = tempdir(CLEANUP => 1) . '/slots';
	my @guards = map { WeBWorK::Utils::HardcopyLimit::acquire_slot(0, $dir) } 1 .. 50;
	is(scalar(grep {defined} @guards), 50, 'every request gets through');
	ok(!-e $dir, 'and nothing is written');
};

subtest 'slots on one host' => sub {
	my $dir = tempdir(CLEANUP => 1) . '/slots';
	my $g1  = WeBWorK::Utils::HardcopyLimit::acquire_slot(2, $dir);
	my $g2  = WeBWorK::Utils::HardcopyLimit::acquire_slot(2, $dir);
	ok($g1 && $g2,                                            'two requests fit a limit of two');
	ok(!WeBWorK::Utils::HardcopyLimit::acquire_slot(2, $dir), 'the third is refused');

	$g1->release;
	ok(my $g3 = WeBWorK::Utils::HardcopyLimit::acquire_slot(2, $dir), 'a released slot is reused');

	undef $g2;
	ok(WeBWorK::Utils::HardcopyLimit::acquire_slot(2, $dir), 'a guard going out of scope frees its slot');
};

subtest 'a worker that is killed gives its slot back' => sub {
	my $dir = tempdir(CLEANUP => 1) . '/slots';
	pipe(my $r, my $w) or die "pipe: $!";
	my $pid = fork // die "fork: $!";
	if (!$pid) {
		close $r;
		my $g = WeBWorK::Utils::HardcopyLimit::acquire_slot(1, $dir);
		syswrite $w, $g ? "held\n" : "refused\n";
		sleep 60;
		_exit(0);
	}
	close $w;
	chomp(my $state = <$r> // '');
	is($state, 'held', 'another process holds the only slot');
	ok(!WeBWorK::Utils::HardcopyLimit::acquire_slot(1, $dir), 'so this one is refused');

	kill 'KILL', $pid;
	waitpid $pid, 0;
	ok(WeBWorK::Utils::HardcopyLimit::acquire_slot(1, $dir), 'after SIGKILL the slot is free');
};

subtest 'a forked child does not release the parent\'s slot or marker' => sub {
	my $tmp    = tempdir(CLEANUP => 1);
	my $slot   = WeBWorK::Utils::HardcopyLimit::acquire_slot(1, "$tmp/slots");
	my $marker = WeBWorK::Utils::HardcopyLimit::acquire_user_marker("$tmp/user");
	ok($slot && $marker, 'parent holds a slot and a marker');

	# Problem rendering forks; the child exits normally, so its copies of the guards are destroyed.
	my $pid = fork // die "fork: $!";
	if (!$pid) {
		$slot->release;
		$marker->release;
		exit 0;
	}
	waitpid $pid, 0;

	ok(!WeBWorK::Utils::HardcopyLimit::acquire_slot(1, "$tmp/slots"),   'the slot is still held');
	ok(-e "$tmp/user/$WeBWorK::Utils::HardcopyLimit::USER_MARKER_NAME", 'the marker is still there');
};

subtest 'one hardcopy per user' => sub {
	my $user_dir = tempdir(CLEANUP => 1) . '/course/hardcopy/student';
	my $marker   = "$user_dir/$WeBWorK::Utils::HardcopyLimit::USER_MARKER_NAME";

	my $g1 = WeBWorK::Utils::HardcopyLimit::acquire_user_marker($user_dir);
	ok($g1,        'the first request gets through and creates the directory');
	ok(-e $marker, 'and leaves a marker');
	ok(!WeBWorK::Utils::HardcopyLimit::acquire_user_marker($user_dir), 'a second request is refused');

	$g1->release;
	ok(!-e $marker,                                                   'finishing removes the marker');
	ok(WeBWorK::Utils::HardcopyLimit::acquire_user_marker($user_dir), 'and the user can ask again');
};

subtest 'a stale marker is reclaimed, and only by its new owner released' => sub {
	my $user_dir = tempdir(CLEANUP => 1) . '/u';
	my $marker   = "$user_dir/$WeBWorK::Utils::HardcopyLimit::USER_MARKER_NAME";

	my $old = WeBWorK::Utils::HardcopyLimit::acquire_user_marker($user_dir, 300);
	utime time - 299, time - 299, $marker;
	ok(!WeBWorK::Utils::HardcopyLimit::acquire_user_marker($user_dir, 300), 'a marker just under the limit holds');

	# The request that wrote it was killed, say, so it never cleaned up.
	utime time - 301, time - 301, $marker;
	ok(my $new = WeBWorK::Utils::HardcopyLimit::acquire_user_marker($user_dir, 300), 'a stale marker is replaced');

	$old->release;
	ok(-e $marker, 'the old owner finishing late does not remove the new marker');
	$new->release;
	ok(!-e $marker, 'the new owner does');
};

subtest 'a broken limit dies, so the caller can log it and carry on' => sub {
	my $tmp = tempdir(CLEANUP => 1);
	open(my $fh, '>', "$tmp/file") or die $!;
	close $fh;
	ok(!eval { WeBWorK::Utils::HardcopyLimit::acquire_slot(1, "$tmp/file/slots");    1 }, 'slot dir under a file');
	ok(!eval { WeBWorK::Utils::HardcopyLimit::acquire_user_marker("$tmp/file/user"); 1 }, 'user dir under a file');
};

subtest 'download token echoed back to the hardcopy form script' => sub {
	my $token = \&WeBWorK::Utils::HardcopyLimit::download_token;
	is($token->('k3x9a0b1c2d3e4f5'), 'k3x9a0b1c2d3e4f5', 'a lower-case alphanumeric token is kept');
	is($token->(undef),              undef,              'no token');
	is($token->(''),                 undef,              'empty token');
	is($token->('abc123'),           undef,              'too short');
	is($token->('a' x 65),           undef,              'too long');
	is($token->('abcdefgh;path=/x'), undef,              'cookie syntax refused');
	is($token->("abcdefgh1234\n"),   undef,              'trailing newline refused');
	is($token->('ABCDEFGH1234'),     undef,              'upper case refused');
	is($token->('a1b2c3d4'),         'a1b2c3d4',         'shortest token (8) kept');
	is($token->('a' x 64),           'a' x 64,           'longest token (64) kept');
	is($token->('a1b2c3d'),          undef,              'one character too short');
};

subtest 'download cookie name is per token' => sub {
	my $name = \&WeBWorK::Utils::HardcopyLimit::download_cookie_name;
	is(
		$name->('k3x9a0b1c2d3e4f5'),
		"${WeBWorK::Utils::HardcopyLimit::DOWNLOAD_COOKIE}_k3x9a0b1c2d3e4f5",
		'name carries the token'
	);
	isnt($name->('k3x9a0b1c2d3e4f5'), $name->('z9y8x7w6v5u4t3s2'), 'two tokens, two cookies');
	is($name->('bad;token'), undef, 'no cookie for an invalid token');
	is($name->(undef),       undef, 'no cookie without a token');
};

done_testing;
