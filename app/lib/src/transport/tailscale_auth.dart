/// Tailscale SSH `check` mode banner URL extraction, validation, and redaction.
library;

import 'package:herdr_anywhere/src/protocol/protocol.dart';

final RegExp _httpUrlRegex = RegExp(
  r'''https?://[^\s<>"'\])]+''',
  caseSensitive: false,
);

/// Result of inspecting an `SSH_MSG_USERAUTH_BANNER` for a Tailscale check URL.
sealed class AuthCheckBannerResult {
  const AuthCheckBannerResult();
}

/// Banner contained no `http(s)://` URL (informational banner).
final class AuthCheckBannerIgnored extends AuthCheckBannerResult {
  const AuthCheckBannerIgnored();
}

/// Banner contained a validated `https://login.tailscale.com/...` or
/// `https://*.tailscale.com/...` challenge URL.
final class AuthCheckBannerValid extends AuthCheckBannerResult {
  const AuthCheckBannerValid(this.authUrl);

  final String authUrl;
}

/// Banner contained an `http(s)://` URL whose scheme or host failed Tailscale
/// origin validation (§3.2).
final class AuthCheckBannerRejected extends AuthCheckBannerResult {
  const AuthCheckBannerRejected(this.error);

  final HerdrTransportError error;
}

/// Inspects [banner] per `SSH.md` §3.2.
///
/// Returns [AuthCheckBannerIgnored] when no `http(s)://` URL is present,
/// [AuthCheckBannerValid] when a valid `https` Tailscale URL is found, or
/// [AuthCheckBannerRejected] with fatal `authDenied` when an `http(s)://` URL
/// points to an untrusted scheme or origin.
AuthCheckBannerResult inspectUserauthBanner(String banner) {
  final matches = _httpUrlRegex.allMatches(banner).toList();
  if (matches.isEmpty) {
    return const AuthCheckBannerIgnored();
  }

  for (final match in matches) {
    final raw = _stripTrailingPunctuation(match.group(0)!);
    final uri = Uri.tryParse(raw);
    if (uri != null && isAllowedTailscaleCheckUri(uri)) {
      return AuthCheckBannerValid(uri.toString());
    }
  }

  final firstRaw = _stripTrailingPunctuation(matches.first.group(0)!);
  return AuthCheckBannerRejected(
    HerdrTransportError(
      kind: HerdrTransportErrorKind.authDenied,
      message:
          'Tailscale SSH check URL failed origin validation and was rejected.',
      isRetryable: false,
      diagnostics:
          'Rejected non-Tailscale auth check URL: ${redactAuthCheckUrls(firstRaw)}',
    ),
  );
}

/// Returns `true` iff [uri] uses `https` and host `login.tailscale.com` or
/// `*.tailscale.com`.
bool isAllowedTailscaleCheckUri(Uri uri) {
  if (uri.scheme.toLowerCase() != 'https') return false;
  if (uri.userInfo.isNotEmpty) return false;
  final host = uri.host.toLowerCase();
  if (host.isEmpty) return false;
  if (host == 'login.tailscale.com') return true;
  return host.endsWith('.tailscale.com') &&
      host.length > '.tailscale.com'.length;
}

/// Redacts Tailscale check challenge URL tokens in diagnostic logs per §3.2
/// (`https://login.tailscale.com/a/[REDACTED]`).
String redactAuthCheckUrls(String text) {
  return text.replaceAllMapped(_httpUrlRegex, (match) {
    final raw = _stripTrailingPunctuation(match.group(0)!);
    final trailing = match.group(0)!.substring(raw.length);
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.host.isEmpty) {
      return '[REDACTED_URL]$trailing';
    }
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    final prefix = segments.isNotEmpty && segments.first == 'a'
        ? '/a/[REDACTED]'
        : '/[REDACTED]';
    return '${uri.scheme.toLowerCase()}://${uri.host.toLowerCase()}$prefix$trailing';
  });
}

String _stripTrailingPunctuation(String url) {
  var end = url.length;
  while (end > 0) {
    final ch = url[end - 1];
    if (ch == '.' || ch == ',' || ch == ';' || ch == ':' || ch == '!') {
      end--;
    } else {
      break;
    }
  }
  return url.substring(0, end);
}
