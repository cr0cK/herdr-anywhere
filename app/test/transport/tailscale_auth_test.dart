import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';

void main() {
  group('Tailscale SSH check URL validation & redaction', () {
    test('ignores informational banners without http(s) URLs', () {
      expect(
        inspectUserauthBanner('Welcome to dev-box!\nAuthorized users only.\n'),
        isA<AuthCheckBannerIgnored>(),
      );
    });

    test('accepts https://login.tailscale.com and https://*.tailscale.com', () {
      final login = inspectUserauthBanner(
        '# Tailscale SSH requires an additional check.\n'
        '# To authenticate, visit: https://login.tailscale.com/a/deadbeef9999\n',
      );
      expect(
        login,
        isA<AuthCheckBannerValid>().having(
          (r) => r.authUrl,
          'authUrl',
          'https://login.tailscale.com/a/deadbeef9999',
        ),
      );

      final subdomain = inspectUserauthBanner(
        'Visit https://control.tailscale.com/a/token123.',
      );
      expect(
        subdomain,
        isA<AuthCheckBannerValid>().having(
          (r) => r.authUrl,
          'authUrl',
          'https://control.tailscale.com/a/token123',
        ),
      );
    });

    test('rejects http://, non-tailscale hosts, and userinfo spoofing as fatal authDenied', () {
      for (final badUrl in [
        'http://login.tailscale.com/a/secret',
        'https://evil.com/a/secret',
        'https://login.tailscale.com.evil.com/a/secret',
        'https://tailscale.com/a/secret',
        'https://login.tailscale.com@evil.com/a/secret',
      ]) {
        final result = inspectUserauthBanner('Please open $badUrl');
        expect(
          result,
          isA<AuthCheckBannerRejected>().having(
            (r) => r.error,
            'error',
            isA<HerdrTransportError>()
                .having(
                  (e) => e.kind,
                  'kind',
                  HerdrTransportErrorKind.authDenied,
                )
                .having((e) => e.isRetryable, 'isRetryable', isFalse),
          ),
          reason: 'Should reject $badUrl',
        );
      }
    });

    test('redacts challenge URL tokens in diagnostic logs', () {
      const msg =
          'Auth check required: https://login.tailscale.com/a/super-secret-token-12345 please visit';
      expect(
        redactAuthCheckUrls(msg),
        'Auth check required: https://login.tailscale.com/a/[REDACTED] please visit',
      );
    });
  });
}
