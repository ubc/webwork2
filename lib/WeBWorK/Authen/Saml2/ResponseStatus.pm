package WeBWorK::Authen::Saml2::ResponseStatus;

=head1 NAME

WeBWorK::Authen::Saml2::ResponseStatus - read the status of a SAML 2.0 response.

=head1 DESCRIPTION

UBC custom. When a user does not finish signing in, the identity provider can
answer with a signed C<samlp:Response> whose status is not Success and that has
no C<saml:Assertion>. L<Net::SAML2::Protocol::Assertion/new_from_xml> dies on
such a response (Net::SAML2 0.89: "XSW guard: no trusted signature anchors a
<saml:Assertion>"), so L<WeBWorK::Authen::Saml2> reads the status first and
reports it instead.

C<response_status> returns the top-level status code and the nested status code
(the substatus, or undef) of the response in C<$xml>, or an empty list if it
has none. A value that is not URI-like is returned as C<unrecognized> so that
the result is safe to log.

The status is only used to refuse a sign in and to say why, never to accept
one: a response whose status is Success still goes through the full checks in
L<Net::SAML2::Protocol::Assertion>.

=cut

use strict;
use warnings;

use Exporter qw(import);
use Mojo::DOM;

our @EXPORT_OK = qw(response_status is_success_status);

our $PROTOCOL_NAMESPACE = 'urn:oasis:names:tc:SAML:2.0:protocol';
our $STATUS_SUCCESS     = 'urn:oasis:names:tc:SAML:2.0:status:Success';

my $STATUS_CODE = 'samlp|Response:root > samlp|Status > samlp|StatusCode';

sub response_status {
	my ($xml) = @_;
	return unless defined $xml && length $xml;

	my $dom = eval { Mojo::DOM->new->xml(1)->parse($xml) } or return;

	my $code = $dom->at($STATUS_CODE,                      samlp => $PROTOCOL_NAMESPACE) or return;
	my $sub  = $dom->at("$STATUS_CODE > samlp|StatusCode", samlp => $PROTOCOL_NAMESPACE);

	return (_loggable($code->attr('Value')), $sub ? _loggable($sub->attr('Value')) : undef);
}

sub is_success_status {
	my ($status) = @_;
	return defined $status && $status eq $STATUS_SUCCESS;
}

sub _loggable {
	my ($value) = @_;
	return defined $value && $value =~ m{^[A-Za-z0-9:._/-]{1,200}$} ? $value : 'unrecognized';
}

1;
