import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:witrack/core/config/app_env.dart';
import 'package:witrack/data/auth/auth_models.dart';
import 'package:witrack/data/providers.dart';
import 'package:witrack/domain/version/app_version.dart';
import 'package:witrack/features/auth/auth_controller.dart';

String effectiveAppVersion(
  String installed,
  String? override, {
  required bool isRelease,
}) => isRelease ? installed : override ?? installed;

bool enforceAppUpdate(String? override, {required bool isRelease}) =>
    isRelease || override != null;

class AppUpdateState {
  const AppUpdateState({
    required this.installedVersion,
    this.requiredVersion,
    this.source = 'none',
    this.shouldBlock = false,
    this.isChecking = false,
  });

  final String installedVersion;
  final String? requiredVersion;
  final String source;
  final bool shouldBlock;
  final bool isChecking;

  AppUpdateState copyWith({
    String? requiredVersion,
    String? source,
    bool? shouldBlock,
    bool? isChecking,
  }) => AppUpdateState(
    installedVersion: installedVersion,
    requiredVersion: requiredVersion ?? this.requiredVersion,
    source: source ?? this.source,
    shouldBlock: shouldBlock ?? this.shouldBlock,
    isChecking: isChecking ?? this.isChecking,
  );
}

class AppUpdateService {
  AppUpdateService({
    required this._client,
    required this._preferences,
    required this.installedVersion,
    required this.platform,
    Uri Function()? endpoint,
    bool? enforce,
  }) : _endpoint = endpoint ?? (() => AppEnv.apiUri('tracker/app-details')),
       _enforce = enforce ?? kReleaseMode;

  final http.Client _client;
  final SharedPreferences _preferences;
  final String installedVersion;
  final String platform;
  final Uri Function() _endpoint;
  final bool _enforce;

  String get _cacheKey => 'app_update.required_version.$platform';

  Future<AppUpdateState> check(AuthUser? user) async {
    final installed = AppVersion.tryParse(installedVersion);
    if (installed == null) {
      _log(
        'installed=$installedVersion required=none source=none decision=invalid_installed',
      );
      return AppUpdateState(installedVersion: installedVersion);
    }

    try {
      _log(
        'request method=POST endpoint=tracker/app-details '
        'platform=$platform authenticated=${user?.token?.isNotEmpty == true}',
      );
      final response = await _client
          .post(
            _endpoint(),
            headers: {
              'Accept': 'application/json',
              if (user?.token?.isNotEmpty == true)
                'Authorization': 'Bearer ${user!.token}',
            },
          )
          .timeout(const Duration(seconds: 8));
      _log('response status=${response.statusCode}');
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('http_${response.statusCode}');
      }
      final required = _requiredVersionFromResponse(response.body);
      try {
        await _preferences.setString(_cacheKey, required);
      } catch (error) {
        _log('cache_write_failed error=${error.runtimeType}');
      }
      return _result(installedVersion, installed, required, 'server');
    } catch (error) {
      _log('check_failed error=${error.runtimeType}');
      final offline =
          error is TimeoutException ||
          error is SocketException ||
          error is http.ClientException;
      if (offline) {
        final cached = _preferences.getString(_cacheKey);
        final parsedCached = cached == null
            ? null
            : AppVersion.tryParse(cached);
        if (cached != null && parsedCached != null) {
          return _result(installedVersion, installed, cached, 'cache');
        }
      }
      _log(
        'installed=$installedVersion required=none source=none decision=fail_open',
      );
      return AppUpdateState(installedVersion: installedVersion);
    }
  }

  AppUpdateState _result(
    String installedText,
    AppVersion installed,
    String requiredText,
    String source,
  ) {
    final required = AppVersion.tryParse(requiredText);
    if (required == null) {
      _log(
        'installed=$installedText required=none source=$source decision=fail_open',
      );
      return AppUpdateState(installedVersion: installedText, source: source);
    }
    final comparison = installed.compareTo(required);
    final decision = comparison < 0
        ? 'update_required'
        : comparison > 0
        ? 'ahead_of_server'
        : 'current';
    _log(
      'installed=$installedText required=$requiredText source=$source '
      'decision=$decision',
    );
    return AppUpdateState(
      installedVersion: installedText,
      requiredVersion: requiredText,
      source: source,
      shouldBlock: _enforce && comparison < 0,
    );
  }

  String _requiredVersionFromResponse(String body) {
    final decoded = jsonDecode(body);
    if (decoded is! Map ||
        decoded['success'] != true ||
        decoded['data'] is! List) {
      throw const FormatException('Invalid app-details response.');
    }
    final candidates = (decoded['data'] as List)
        .whereType<Map<String, dynamic>>()
        .where((entry) => _matchesPlatform(entry['platform']?.toString()))
        .toList();
    if (candidates.isEmpty) {
      throw const FormatException('Current platform is missing.');
    }
    final versionText = candidates.first['app_version']?.toString();
    if (versionText == null || AppVersion.tryParse(versionText) == null) {
      throw const FormatException('Required version is invalid.');
    }
    return versionText;
  }

  bool _matchesPlatform(String? value) {
    final key = value?.toLowerCase();
    if (platform == 'window') {
      return key == 'window' || key == 'windows';
    }
    return key == 'mac' || key == 'macos' || key == 'darwin';
  }

  void _log(String message) {
    developer.log(message, name: 'witrack.version');
    // ignore: avoid_print
    print('[witrack.version] $message');
  }
}

class AppUpdateController extends Notifier<AppUpdateState> {
  Timer? _timer;
  bool _checking = false;
  bool _disposed = false;
  bool _recheckAfterAuthChange = false;

  @override
  AppUpdateState build() {
    final installedVersion = ref.watch(installedAppVersionProvider);
    ref.listen(authControllerProvider, (_, _) {
      if (_checking) {
        _recheckAfterAuthChange = true;
        return;
      }
      scheduleMicrotask(() {
        if (!_disposed) unawaited(checkNow());
      });
    });
    ref.onDispose(() {
      _disposed = true;
      _timer?.cancel();
    });
    _timer = Timer.periodic(
      const Duration(minutes: 30),
      (_) => unawaited(checkNow()),
    );
    Future.microtask(checkNow);
    return AppUpdateState(installedVersion: installedVersion);
  }

  Future<void> checkNow() async {
    if (_disposed || _checking) return;
    _checking = true;
    state = state.copyWith(isChecking: true);
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      final platform = Platform.isWindows ? 'window' : 'mac';
      final service = AppUpdateService(
        client: ref.read(appUpdateHttpClientProvider),
        preferences: prefs,
        installedVersion: state.installedVersion,
        platform: platform,
        enforce: enforceAppUpdate(
          AppEnv.appVersionOverride,
          isRelease: kReleaseMode,
        ),
      );
      final result = await service.check(ref.read(authControllerProvider).user);
      if (!_disposed && !_recheckAfterAuthChange) state = result;
    } catch (error) {
      developer.log(
        'Update check unavailable: ${error.runtimeType}',
        name: 'witrack.version',
      );
      // ignore: avoid_print
      print('[witrack.version] check unavailable error=${error.runtimeType}');
      if (!_disposed && !_recheckAfterAuthChange) {
        state = AppUpdateState(installedVersion: state.installedVersion);
      }
    } finally {
      _checking = false;
      if (_recheckAfterAuthChange && !_disposed) {
        _recheckAfterAuthChange = false;
        unawaited(checkNow());
      }
    }
  }
}

final installedAppVersionProvider = Provider<String>((ref) {
  return '0.0.0';
});

final appUpdateControllerProvider =
    NotifierProvider<AppUpdateController, AppUpdateState>(
      AppUpdateController.new,
    );
