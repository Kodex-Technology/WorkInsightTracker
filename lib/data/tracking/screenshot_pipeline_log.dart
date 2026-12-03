import 'dart:async';
import 'dart:convert';

abstract final class ScreenshotPipelineLog {
  static T inSection<T>(String id, T Function() action) =>
      runZoned(action, zoneValues: {#screenshotSection: id});

  static void startup({
    required String apiBaseUrl,
    required String signingBaseUrl,
    required String appEnvironment,
    required bool tokenPresent,
  }) {
    // ignore: avoid_print
    print(
      '[witrack.screenshots] [startup] API_BASE_URL=$apiBaseUrl '
      'S3_SIGNING_API_BASE_URL=$signingBaseUrl APP_ENV=$appEnvironment '
      'tokenPresent=${tokenPresent ? 'yes' : 'no'} section=none',
    );
  }

  static String correlationId(String screenshotId) =>
      screenshotId.substring(0, screenshotId.length.clamp(0, 8));

  static void step(String screenshotId, String phase, String details) {
    final context = details.contains('section=')
        ? ''
        : ' section=${Zone.current[#screenshotSection] ?? 'none'}';
    // ignore: avoid_print
    print(
      '[witrack.screenshots] [${correlationId(screenshotId)}] [$phase] $details$context',
    );
  }

  static String safeUrl(Uri uri) => '${uri.origin}${uri.path}';

  static String errorField(String body, {Iterable<String> secrets = const []}) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        return excerpt(
          decoded['error']?.toString() ?? 'unknown error',
          secrets: secrets,
        );
      }
    } catch (_) {}
    return excerpt('non-JSON error response');
  }

  static String messageAndId(
    String body, {
    Iterable<String> secrets = const [],
  }) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final values = <String>[];
        final message = decoded['message']?.toString();
        final id = decoded['id']?.toString();
        if (message != null && message.isNotEmpty) {
          values.add('message=${excerpt(message, secrets: secrets)}');
        }
        if (id != null && id.isNotEmpty) {
          values.add('id=${excerpt(id, secrets: secrets)}');
        }
        return values.isEmpty ? 'response=JSON' : values.join(' ');
      }
    } catch (_) {}
    return 'response=${excerpt(body, secrets: secrets)}';
  }

  static String s3XmlError(String body) {
    String tag(String name) {
      final match = RegExp(
        '<$name[^>]*>(.*?)</$name>',
        caseSensitive: false,
        dotAll: true,
      ).firstMatch(body);
      return match == null ? 'unknown' : _xmlUnescape(match.group(1)!.trim());
    }

    return 'code=${excerpt(tag('Code'))} message=${excerpt(tag('Message'))}';
  }

  static String excerpt(
    String value, {
    int limit = 300,
    Iterable<String> secrets = const [],
  }) {
    final safe = safeText(value, secrets: secrets);
    if (safe.length <= limit) return safe;
    return '${safe.substring(0, limit)}...';
  }

  static String safeText(String value, {Iterable<String> secrets = const []}) {
    var safe = value;
    for (final secret in secrets.where((secret) => secret.isNotEmpty)) {
      safe = safe.replaceAll(secret, '[redacted]');
    }
    safe = safe
        .replaceAll(
          RegExp(r'Bearer\s+[^\s,;]+', caseSensitive: false),
          'Bearer [redacted]',
        )
        .replaceAllMapped(
          RegExp(
            r'"?(?:access_token|refresh_token|token|authorization|api[_-]?key|secret)"?\s*:\s*"?[^",}\s]+"?',
            caseSensitive: false,
          ),
          (match) => '${match[0]!.split(':').first}:[redacted]',
        );
    safe = safe.replaceAllMapped(
      RegExp(r'https?://[^\s"<>]+', caseSensitive: false),
      (match) {
        final uri = Uri.tryParse(match[0]!);
        return uri == null ? '[redacted-url]' : safeUrl(uri);
      },
    );
    return safe;
  }

  static String _xmlUnescape(String value) => value
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&amp;', '&');
}
