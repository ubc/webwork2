package WeBWorK::Utils::ErrorRecord;

=head1 NAME

WeBWorK::Utils::ErrorRecord - request details that are safe to put in an error
record.

=head1 DESCRIPTION

UBC custom. Every uncaught exception is logged as an error record that includes
the request URI and headers (L<WeBWorK::Controller/textMessage>,
L<WeBWorK::Controller/jsonMessage>). Logs are shipped off the server and kept
for months, so the record must not carry the user's credentials, address or
identity.

C<loggable_headers> takes the hash from C<< $c->req->headers->to_hash >> and
returns a new hash in which:

=over

=item *

C<Cookie> keeps the cookie names but not their values (the session cookie is
enough to act as the user);

=item *

C<Authorization> and C<Proxy-Authorization> are replaced with C<[redacted]>;

=item *

C<X-Forwarded-For>, C<X-Real-IP> and C<Forwarded> (the client's IP address)
are replaced with C<[redacted]>;

=item *

C<Referer> goes through C<loggable_url>;

=item *

C<sec-ch-ua> loses its double quotes, as before, so the record stays valid JSON
for log tools that unescape it.

=back

Header names are matched without regard to case.

C<loggable_url> returns the URL with the values of query parameters that name
the user or carry a credential replaced with C<redacted>: C<user>,
C<effectiveUser>, C<key>, C<passwd>, and the LTI 1.3 login parameters
C<login_hint>, C<lti_message_hint>, C<id_token>, C<state> and C<nonce>. Other
parameters are kept, so the record still shows which page failed.

=cut

use strict;
use warnings;

use Exporter qw(import);
use Mojo::URL;

our @EXPORT_OK = qw(loggable_headers loggable_url);

our $REDACTED       = '[redacted]';
our $REDACTED_PARAM = 'redacted';

my %REDACT = map { $_ => 1 } qw(authorization proxy-authorization x-forwarded-for x-real-ip forwarded);
my %REDACT_PARAM =
	map { lc($_) => 1 } qw(user effectiveUser key passwd login_hint lti_message_hint id_token state nonce);

sub loggable_headers {
	my ($headers) = @_;
	my %loggable;
	for my $name (keys %{ $headers // {} }) {
		my $key   = lc $name;
		my $value = $headers->{$name};
		if    ($REDACT{$key})       { $value = $REDACTED }
		elsif ($key eq 'cookie')    { $value = _cookie_names($value) }
		elsif ($key eq 'referer')   { $value = loggable_url($value) }
		elsif ($key eq 'sec-ch-ua') { $value =~ s/"//g if defined $value }

		$loggable{$name} = $value;
	}
	return \%loggable;
}

sub loggable_url {
	my ($url) = @_;
	return $url unless defined $url && $url =~ /\?/;

	my $parsed = Mojo::URL->new($url);
	my @pairs  = @{ $parsed->query->pairs };
	my $changed;
	for (my $i = 0; $i < @pairs; $i += 2) {
		next unless $REDACT_PARAM{ lc $pairs[$i] };
		$pairs[ $i + 1 ] = $REDACTED_PARAM;
		$changed = 1;
	}
	return $url unless $changed;
	return $parsed->query(Mojo::Parameters->new(@pairs))->to_string;
}

sub _cookie_names {
	my ($cookie) = @_;
	my @names;
	for my $pair (split /;/, $cookie // '') {
		my ($name) = split /=/, $pair, 2;
		next unless defined $name;
		$name =~ s/^\s+|\s+$//g;
		push @names, "$name=$REDACTED" if length $name;
	}
	return join('; ', @names);
}

1;
