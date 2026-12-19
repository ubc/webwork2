#!/usr/bin/env perl

# WeBWorK::Authen::Saml2::ResponseStatus reads the status of a SAML response. An identity provider answers a sign in
# that was not completed with a signed error response that has no assertion; WeBWorK::Authen::Saml2 uses the status
# to tell the user to try again instead of failing with a server error.

use strict;
use warnings;

use Test::More;
use FindBin;

use lib "$FindBin::Bin/../lib";
use WeBWorK::Authen::Saml2::ResponseStatus qw(response_status is_success_status);

my $P = 'urn:oasis:names:tc:SAML:2.0:protocol';
my $A = 'urn:oasis:names:tc:SAML:2.0:assertion';
my $S = 'urn:oasis:names:tc:SAML:2.0:status';

sub response {
	my (%args) = @_;
	my $p      = $args{prefix} // 'samlp';
	my $pfx    = $p eq '' ? ''             : "$p:";
	my $xmlns  = $p eq '' ? qq{xmlns="$P"} : qq{xmlns:$p="$P"};
	return
		qq{<?xml version="1.0" encoding="UTF-8"?>\n}
		. qq{<${pfx}Response $xmlns xmlns:saml="$A" ID="_r1" Version="2.0" InResponseTo="_q1">}
		. qq{<saml:Issuer>https://idp.example.org</saml:Issuer>}
		. ($args{status} // '')
		. ($args{assertion} ? qq{<saml:Assertion ID="_a1"><saml:Subject/></saml:Assertion>} : '')
		. qq{</${pfx}Response>};
}

sub status {
	my ($p, $code, $sub) = @_;
	my $pfx = $p eq '' ? '' : "$p:";
	return
		qq{<${pfx}Status><${pfx}StatusCode Value="$code">}
		. (defined $sub ? qq{<${pfx}StatusCode Value="$sub"/>} : '')
		. qq{</${pfx}StatusCode><${pfx}StatusMessage>Authentication failed for someone</${pfx}StatusMessage>}
		. qq{</${pfx}Status>};
}

subtest 'error response without an assertion' => sub {
	my @status = response_status(response(status => status('samlp', "$S:Responder", "$S:AuthnFailed")));
	is_deeply(\@status, [ "$S:Responder", "$S:AuthnFailed" ], 'status and substatus');
	ok(!is_success_status($status[0]), 'not success');
};

subtest 'success response' => sub {
	my @status = response_status(response(status => status('samlp', "$S:Success"), assertion => 1));
	is_deeply(\@status, [ "$S:Success", undef ], 'success, no substatus');
	ok(is_success_status($status[0]), 'is success');
};

subtest 'prefix does not matter, the namespace does' => sub {
	is_deeply(
		[ response_status(response(prefix => 'saml2p', status => status('saml2p', "$S:Requester"))) ],
		[ "$S:Requester", undef ],
		'saml2p prefix'
	);
	is_deeply(
		[ response_status(response(prefix => '', status => status('', "$S:Responder", "$S:NoPassive"))) ],
		[ "$S:Responder", "$S:NoPassive" ],
		'default namespace'
	);

	my $other = response(status => status('samlp', "$S:Responder")) =~ s/\Q$P\E/urn:example:other/r;
	is_deeply([ response_status($other) ], [], 'same prefix in another namespace is not a SAML status');
};

subtest 'only the top-level status counts' => sub {
	my $nested = response(
		status    => status('samlp', "$S:Responder", "$S:AuthnFailed"),
		assertion => 0
		) =~
		s{<saml:Issuer>}{<saml:Advice><samlp:Status><samlp:StatusCode Value="$S:Success"/></samlp:Status></saml:Advice><saml:Issuer>}r;
	is_deeply([ response_status($nested) ], [ "$S:Responder", "$S:AuthnFailed" ], 'nested Status is ignored');

	my $wrapped =
		qq{<x:Envelope xmlns:x="urn:example:wrap">}
		. (response(status => status('samlp', "$S:Success")) =~ s/^<\?xml[^>]*>\n//r)
		. '</x:Envelope>';
	is_deeply([ response_status($wrapped) ], [], 'a Response that is not the root is not read');
};

subtest 'missing or unusable input' => sub {
	is_deeply([ response_status(undef) ],                                 [], 'undef');
	is_deeply([ response_status('') ],                                    [], 'empty');
	is_deeply([ response_status('not xml at all') ],                      [], 'not XML');
	is_deeply([ response_status(response(status => '')) ],                [], 'no Status element');
	is_deeply([ response_status(response(status => '<samlp:Status/>')) ], [], 'Status without StatusCode');
};

subtest 'values are safe to log' => sub {
	my @status = response_status(response(status => status('samlp', "$S:Responder\nINJECTED", 'x' x 300)));
	is_deeply(\@status, [ 'unrecognized', 'unrecognized' ], 'newline and overlong values are not passed through');

	my ($no_value) = response_status(response(status => '<samlp:Status><samlp:StatusCode/></samlp:Status>'));
	is($no_value, 'unrecognized', 'StatusCode without Value');
	ok(!is_success_status($no_value), 'and it is not success');
	ok(!is_success_status(undef),     'undef is not success');
};

done_testing();
