import 'dart:io';

/// Runtime environment and API configuration for Witrack desktop.
///
/// Production builds select `.env.production` with `--dart-define=APP_ENV=production`.
enum AppEnvironment { development, production }

enum AuthRole { user, admin, superAdmin }

extension AuthRoleX on AuthRole {
  String get wireName => switch (this) {
    AuthRole.user => 'user',
    AuthRole.admin => 'admin',
    AuthRole.superAdmin => 'super_admin',
  };

  bool get isAdmin => this == AuthRole.admin || this == AuthRole.superAdmin;
}

abstract final class AppEnv {
  static Map<String, String> _fileValues = const {};

  /// Loads the selected dotenv file before the app is created.
  /// Values from the file take precedence over compile-time defaults.
  static Future<void> initialize({
    Map<String, String> overrides = const {},
    bool loadFiles = true,
  }) async {
    _fileValues = const {};
    final environment = const String.fromEnvironment(
      'APP_ENV',
      defaultValue: 'development',
    );
    final fileName = environment == 'production' ? '.env.production' : '.env';
    if (loadFiles) {
      final candidates = <File>[
        File(
          '${File(Platform.resolvedExecutable).parent.path}'
          '${Platform.pathSeparator}$fileName',
        ),
        File('${Directory.current.path}${Platform.pathSeparator}$fileName'),
      ];
      for (final file in candidates) {
        if (await file.exists()) {
          _fileValues = _parse(await file.readAsLines());
          break;
        }
      }
    }
    _fileValues = {..._fileValues, ...overrides};
    _validateBaseUrl('API_BASE_URL', apiBaseUrl);
    _validateBaseUrl('S3_SIGNING_API_BASE_URL', s3SigningApiBaseUrl);
  }

  static Map<String, String> _parse(List<String> lines) {
    final values = <String, String>{};
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
      final separator = trimmed.indexOf('=');
      if (separator < 1) continue;
      var value = trimmed.substring(separator + 1).trim();
      if (value.length >= 2 &&
          ((value.startsWith('"') && value.endsWith('"')) ||
              (value.startsWith("'") && value.endsWith("'")))) {
        value = value.substring(1, value.length - 1);
      }
      values[trimmed.substring(0, separator).trim()] = value;
    }
    return values;
  }

  static String _value(String key, String fallback) =>
      _fileValues[key] ?? fallback;

  static const String _rawEnv = String.fromEnvironment(
    'APP_ENV',
    defaultValue: '',
  );

  static const String _legacyEnv = String.fromEnvironment(
    'WITRACK_ENV',
    defaultValue: 'development',
  );

  static String get appName => _value(
    'APP_NAME',
    const String.fromEnvironment(
      'APP_NAME',
      defaultValue: 'WorkInsight Tracker',
    ),
  );

  static String get apiBaseUrl {
    final configured =
        _fileValues['API_BASE_URL'] ??
        const String.fromEnvironment('API_BASE_URL', defaultValue: '');
    if (configured.isEmpty) {
      throw StateError(
        'Missing API_BASE_URL. Set it in .env, .env.production, or a dart define.',
      );
    }
    return _validateBaseUrl('API_BASE_URL', configured);
  }

  static String get s3SigningApiBaseUrl {
    final configured =
        _fileValues['S3_SIGNING_API_BASE_URL'] ??
        const String.fromEnvironment(
          'S3_SIGNING_API_BASE_URL',
          defaultValue: '',
        );
    if (configured.isEmpty) {
      throw StateError(
        'Missing S3_SIGNING_API_BASE_URL. Set it in .env, .env.production, or a dart define.',
      );
    }
    return _validateBaseUrl('S3_SIGNING_API_BASE_URL', configured);
  }

  static String _validateBaseUrl(String key, String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw StateError(
        '$key must be an absolute URL without credentials, query, or fragment.',
      );
    }
    final host = uri.host.toLowerCase();
    final isLoopback =
        host == 'localhost' ||
        host == '::1' ||
        host == '[::1]' ||
        host == '127.0.0.1' ||
        host.startsWith('127.');
    if (uri.scheme != 'https' &&
        !(isDevelopment && uri.scheme == 'http' && isLoopback)) {
      throw StateError(
        '$key must use HTTPS; HTTP is allowed only for loopback development URLs.',
      );
    }
    return value.trim();
  }

  static bool get enableAttendanceIntegration =>
      _value(
        'ENABLE_ATTENDANCE_INTEGRATION',
        const String.fromEnvironment(
          'ENABLE_ATTENDANCE_INTEGRATION',
          defaultValue: 'true',
        ),
      ).toLowerCase() ==
      'true';

  static bool get enableRemoteTrackingSync =>
      _value(
        'ENABLE_REMOTE_TRACKING_SYNC',
        const String.fromEnvironment(
          'ENABLE_REMOTE_TRACKING_SYNC',
          defaultValue: 'true',
        ),
      ).toLowerCase() ==
      'true';

  static bool get enableRemotePolicySync =>
      _value(
        'ENABLE_REMOTE_POLICY_SYNC',
        const String.fromEnvironment(
          'ENABLE_REMOTE_POLICY_SYNC',
          defaultValue: 'false',
        ),
      ).toLowerCase() ==
      'true';

  static String? get appDownloadUrl {
    final value = _value(
      'APP_DOWNLOAD_URL',
      const String.fromEnvironment('APP_DOWNLOAD_URL', defaultValue: ''),
    ).trim();
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    return value;
  }

  static String? get appVersionOverride {
    final value = _value(
      'APP_VERSION_OVERRIDE',
      const String.fromEnvironment('APP_VERSION_OVERRIDE', defaultValue: ''),
    ).trim();
    return value.isEmpty ? null : value;
  }

  /// Resolves an API endpoint against the configured server base, appending
  /// `/api/` exactly once when the configured URL is only an origin.
  static Uri apiUri(String endpoint) {
    return _uriFromBase(apiBaseUrl, endpoint);
  }

  static Uri s3SigningApiUri(String endpoint) {
    return _uriFromBase(s3SigningApiBaseUrl, endpoint);
  }

  static Uri _uriFromBase(String baseUrl, String endpoint) {
    final configured = Uri.parse(baseUrl.trim());
    final basePath = configured.path.replaceFirst(RegExp(r'/+$'), '');
    final apiPath = basePath.endsWith('/api') ? basePath : '$basePath/api';
    return configured.replace(path: '$apiPath/').resolve(endpoint);
  }

  static String get _resolvedRaw {
    final fromFile = _fileValues['APP_ENV'];
    if (fromFile?.isNotEmpty == true) return fromFile!;
    if (_rawEnv.isNotEmpty) return _rawEnv;
    return _legacyEnv;
  }

  static AppEnvironment get current => _resolvedRaw == 'production'
      ? AppEnvironment.production
      : AppEnvironment.development;

  static bool get isDevelopment => current == AppEnvironment.development;
  static bool get isProduction => current == AppEnvironment.production;

  /// Local identity shortcuts — development only.
  static bool get allowLocalDevAuth => isDevelopment;

  static bool get allowLocalAdminTesting => isDevelopment;

  /// Google / Firebase auth deferred — not active for now.
  static bool get enableGoogleAuth => false;

  static String get modeLabel => isDevelopment ? 'Development' : 'Production';
}
