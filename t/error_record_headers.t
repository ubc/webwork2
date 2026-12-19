#!/usr/bin/env perl

# WeBWorK::Utils::ErrorRecord removes the user's credentials, IP address and identity from the request URI and headers
# that every uncaught exception writes to the log.

use strict;
use warnings;

use Test::More;
use FindBin;

use lib "$FindBin::Bin/../lib";
use WeBWorK::Utils::ErrorRecord qw(loggable_headers loggable_url);

my $R = $WeBWorK::Utils::ErrorRecord::REDACTED;

subtest 'credentials and addresses are redacted' => sub {
	my %in = (
		'Cookie'              => 'WeBWorK.CourseAuthen.Course_A=c2VjcmV0; mojolicious=abc123--sig; flag',
		'Authorization'       => 'Bearer secret-token',
		'Proxy-Authorization' => 'Basic dXNlcjpwYXNz',
		'X-Forwarded-For'     => '203.0.113.7, 10.0.0.1',
		'X-Real-IP'           => '203.0.113.7',
		'Forwarded'           => 'for=203.0.113.7;proto=https',
		'User-Agent'          => 'Mozilla/5.0',
		'Referer'             => 'https://idp.example.org/',
	);
	my $out = loggable_headers(\%in);

	is(
		$out->{Cookie},
		"WeBWorK.CourseAuthen.Course_A=$R; mojolicious=$R; flag=$R",
		'cookie names kept, values gone'
	);
	is($out->{$_}, $R, "$_ redacted") for qw(Authorization Proxy-Authorization X-Forwarded-For X-Real-IP Forwarded);
	is($out->{'User-Agent'}, 'Mozilla/5.0',              'other headers unchanged');
	is($out->{Referer},      'https://idp.example.org/', 'referer unchanged');
	is_deeply([ sort keys %$out ], [ sort keys %in ], 'same header names');
	unlike(join(' ', values %$out), qr/secret|abc123|203\.0\.113|c2VjcmV0|dXNlcjpwYXNz/, 'no secret survives');
	is($in{Cookie}, 'WeBWorK.CourseAuthen.Course_A=c2VjcmV0; mojolicious=abc123--sig; flag', 'input not modified');
};

subtest 'header names match without regard to case' => sub {
	my $out =
		loggable_headers({ cookie => 'session=s1', 'x-forwarded-for' => '198.51.100.2', AUTHORIZATION => 'x' });
	is($out->{cookie},            "session=$R", 'lower-case cookie');
	is($out->{'x-forwarded-for'}, $R,           'lower-case x-forwarded-for');
	is($out->{AUTHORIZATION},     $R,           'upper-case authorization');
};

subtest 'sec-ch-ua loses its quotes' => sub {
	my $out = loggable_headers({ 'sec-ch-ua' => '"Chromium";v="142", "Not_A Brand";v="99"' });
	is($out->{'sec-ch-ua'}, 'Chromium;v=142, Not_A Brand;v=99', 'quotes removed');
};

subtest 'URLs lose user identifiers and tokens, keep the rest' => sub {
	my $url = 'https://webwork.example/webwork2/Course_A/Set_1/2/?user=prof1&effectiveUser=student1&key=k3y'
		. '&displayMode=MathJax&showOldAnswers=1';
	is(
		loggable_url($url),
		'https://webwork.example/webwork2/Course_A/Set_1/2/?user=redacted&effectiveUser=redacted&key=redacted'
			. '&displayMode=MathJax&showOldAnswers=1',
		'identifiers redacted, other parameters and order kept'
	);

	my $lti = 'https://lms.example/api/lti/authorize_redirect?client_id=10000&login_hint=abc123'
		. '&lti_message_hint=eyJhbGciOi.x.y&nonce=n0nce&state=st4te&prompt=none';
	my $out = loggable_url($lti);
	unlike($out, qr/abc123|eyJhbGciOi|n0nce|st4te/, 'LTI login parameters redacted');
	like($out, qr/client_id=10000/, 'LTI client id kept');
	like($out, qr/prompt=none/,     'other LTI parameters kept');

	is(
		loggable_url('https://webwork.example/webwork2/Course_A/'),
		'https://webwork.example/webwork2/Course_A/',
		'no query: unchanged'
	);
	is(
		loggable_url('https://webwork.example/x?displayMode=MathJax&b=%2F'),
		'https://webwork.example/x?displayMode=MathJax&b=%2F',
		'nothing to redact: returned exactly as given'
	);
	is(loggable_url(undef), undef, 'undef');
	is(
		loggable_url('/webwork2/C/?EFFECTIVEUSER=s1'),
		'/webwork2/C/?EFFECTIVEUSER=redacted',
		'parameter case ignored'
	);
};

subtest 'Referer goes through loggable_url' => sub {
	my $out = loggable_headers({ Referer => 'https://webwork.example/webwork2/Course_A/?effectiveUser=student1' });
	is($out->{Referer}, 'https://webwork.example/webwork2/Course_A/?effectiveUser=redacted', 'referer redacted');
};

subtest 'odd input' => sub {
	is_deeply(loggable_headers(undef), {}, 'undef');
	is_deeply(loggable_headers({}),    {}, 'no headers');
	is(loggable_headers({ Cookie => '' })->{Cookie},     '', 'empty cookie');
	is(loggable_headers({ Cookie => ' ; ;' })->{Cookie}, '', 'cookie with only separators');
};

done_testing();
