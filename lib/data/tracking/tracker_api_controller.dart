import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:witrack/core/config/app_env.dart';
import 'package:witrack/data/auth/auth_models.dart';

/// HTTP integration for attendance and screenshots; native capture stays local.
class TrackerApiController {
  Map<String, String> _headers(AuthUser user) => {
    'Accept': 'application/json',
    if (user.token?.isNotEmpty == true) 'Authorization': 'Bearer ${user.token}',
    'X-Backend-User-Id': user.id,
  };

  Future<void> syncAttendance({
    required AuthUser user,
    required String sessionId,
    required DateTime startedAt,
    required DateTime endedAt,
    required int idleMs,
    required int pausedMs,
    String? projectId,
    String? note,
  }) async {
    if (!AppEnv.enableAttendanceIntegration) {
      developer.log(
        'Attendance integration is disabled; skipping remote attendance sync.',
        name: 'witrack.attendance',
      );
      return;
    }
    if (user.token?.isNotEmpty != true) {
      // ignore: avoid_print
      print(
        '[witrack.attendance] skipped: signed-in user has no API token (local development accounts cannot update server attendance).',
      );
      return;
    }

    final userData = _userData(user);
    final employmentId =
        userData['employee_id_tracker_activity'] ??
        userData['attendance_user_id'] ??
        userData['id'] ??
        user.id;
    final from = startedAt.toUtc().millisecondsSinceEpoch ~/ 1000;
    final to = endedAt.toUtc().millisecondsSinceEpoch ~/ 1000;
    final payload = <String, Object?>{
      'id': sessionId,
      'employmentId': employmentId,
      'from': from,
      'to': to,
      'idleMs': idleMs,
      'pausedMs': pausedMs,
      'note': note ?? '',
      'projectId': projectId,
    };
    final uri = AppEnv.apiUri('tracker/attendance');
    // ignore: avoid_print
    print(
      '[witrack.attendance] POST $uri (${endedAt.isAtSameMomentAs(startedAt) ? 'check-in' : 'attendance update/check-out'})',
    );
    final response = await http.post(
      uri,
      headers: {..._headers(user), 'Content-Type': 'application/json'},
      body: jsonEncode(payload),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      // ignore: avoid_print
      print(
        '[witrack.attendance] rejected HTTP ${response.statusCode}: ${response.body}',
      );
      throw Exception(
        'Attendance sync failed (${response.statusCode}): ${response.body}',
      );
    }
    final startLocal = _karachiIso(from);
    final endLocal = _karachiIso(to);
    // ignore: avoid_print
    print(
      '[witrack.attendance] sent ${jsonEncode({...payload, 'fromLocal': startLocal, 'toLocal': endLocal, 'timezone': 'Asia/Karachi'})}',
    );
    // ignore: avoid_print
    print(
      '[witrack.attendance] response HTTP ${response.statusCode}: ${response.body}',
    );
  }

  Future<Map<String, dynamic>> saveScreenshotMetadata({
    required AuthUser user,
    required String screenshotId,
    required String sessionId,
    required DateTime takenAt,
    required String objectKey,
    required String s3Url,
    required int byteSize,
    required int displayIndex,
  }) async {
    if (user.token?.isNotEmpty != true) {
      throw StateError(
        'A portal sign-in token is required to save screenshots to Laravel.',
      );
    }
    final response = await http.post(
      AppEnv.apiUri('tracker/screenshots/metadata'),
      headers: {..._headers(user), 'Content-Type': 'application/json'},
      body: jsonEncode({
        'id': screenshotId,
        'session_id': sessionId,
        'taken_at': takenAt.toUtc().toIso8601String(),
        'display_index': displayIndex,
        'object_key': objectKey,
        's3_url': s3Url,
        'byte_size': byteSize,
      }),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(
        'Screenshot metadata save failed (${response.statusCode}): ${response.body}',
      );
    }
    final body = jsonDecode(response.body);
    if (body is! Map<String, dynamic>) {
      throw Exception('Invalid screenshot metadata response.');
    }
    return body;
  }

  Future<List<Map<String, dynamic>>> listLaravelScreenshots({
    required AuthUser user,
    String? from,
    String? to,
    String? sessionId,
  }) async {
    if (user.token?.isNotEmpty != true) return const [];
    final query = <String, String>{'per_page': '100'};
    if (from != null) query['from'] = from;
    if (to != null) query['to'] = to;
    if (sessionId != null) query['session_id'] = sessionId;
    final response = await http.get(
      AppEnv.apiUri('tracker/screenshots').replace(queryParameters: query),
      headers: _headers(user),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(
        'Screenshot listing failed (${response.statusCode}): ${response.body}',
      );
    }
    final body = jsonDecode(response.body);
    if (body is! Map || body['data'] is! List) return const [];
    return (body['data'] as List)
        .whereType<Map<dynamic, dynamic>>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
  }

  Future<void> updateLaravelScreenshotUrl({
    required AuthUser user,
    required String screenshotId,
    required String s3Url,
  }) async {
    if (user.token?.isNotEmpty != true) return;
    final response = await http.put(
      AppEnv.apiUri('tracker/screenshots/$screenshotId/url'),
      headers: {..._headers(user), 'Content-Type': 'application/json'},
      body: jsonEncode({'s3_url': s3Url}),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(
        'Screenshot URL refresh save failed (${response.statusCode}): ${response.body}',
      );
    }
  }

  String _karachiIso(int epochSeconds) {
    final shifted = DateTime.fromMillisecondsSinceEpoch(
      epochSeconds * 1000,
      isUtc: true,
    ).add(const Duration(hours: 5));
    return shifted.toIso8601String().replaceFirst(RegExp(r'Z$'), '+05:00');
  }

  Map<String, dynamic> _userData(AuthUser user) {
    final json = user.userDataJson;
    if (json == null || json.isEmpty) return const {};
    try {
      final decoded = jsonDecode(json);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : const {};
    } catch (_) {
      return const {};
    }
  }

  Future<ScreenshotS3UploadResult?> uploadScreenshotToS3({
    required AuthUser user,
    required String screenshotId,
    required String sessionId,
    required DateTime takenAt,
    required String takenDay,
    required Uint8List pngBytes,
    int displayIndex = 0,
  }) async {
    if (user.token?.isNotEmpty != true && !user.isLocalDev) {
      // ignore: avoid_print
      print(
        '[witrack.screenshots] Upload skipped: signed-in user has no backend token.',
      );
      developer.log(
        'S3 upload skipped: signed-in account has no backend access token.',
        name: 'witrack.screenshots',
      );
      return null;
    }

    final headers = _headers(user);
    // Local development identities have no Firebase token. The local signer
    // uses its development identity fallback for requests bound to loopback.
    if (user.isLocalDev && user.token?.isNotEmpty != true) {
      headers['Authorization'] = 'Bearer local-development';
    }
    final uri = AppEnv.s3SigningApiUri('v1/screenshots/meta');
    developer.log(
      'Starting screenshot upload: id=$screenshotId endpoint=${uri.origin}${uri.path} bytes=${pngBytes.length}',
      name: 'witrack.screenshots',
    );
    try {
      final response = await http.post(
        uri,
        headers: {...headers, 'Content-Type': 'application/json'},
        body: jsonEncode({
          'screenshotId': screenshotId,
          'sessionId': sessionId,
          'takenAt': takenAt.toUtc().toIso8601String(),
          'takenDay': takenDay,
          'contentType': 'image/png',
          'backendUserId': user.id,
        }),
      );
      developer.log(
        'Signer HTTP Status: ${response.statusCode}',
        name: 'witrack.screenshots',
      );

      developer.log(
        'Signer Response Body: ${response.body}',
        name: 'witrack.screenshots',
      );

      if (response.statusCode < 200 || response.statusCode >= 300) {
        final responseExcerpt = response.body.length > 4000
            ? '${response.body.substring(0, 4000)}...'
            : response.body;
        throw Exception(
          'S3 signing request failed (${response.statusCode}): $responseExcerpt',
        );
      }
      final metadata = jsonDecode(response.body);
      developer.log('Meta Data: ${metadata}', name: 'witrack');
      if (metadata is! Map<String, dynamic>) {
        throw Exception('S3 signer returned an invalid response.');
      }
      final uploadUrl = metadata['uploadUrl']?.toString();
      final objectKey = metadata['objectKey']?.toString();
      final requiredHeaders = metadata['requiredHeaders'];
      var downloadUrl = metadata['downloadUrl']?.toString();
      if (uploadUrl == null ||
          uploadUrl.isEmpty ||
          objectKey == null ||
          objectKey.isEmpty) {
        throw Exception('S3 signer returned no upload URL or object key.');
      }

      final uploadResponse = await http.put(
        Uri.parse(uploadUrl),
        headers: requiredHeaders is Map
            ? requiredHeaders.map((key, value) => MapEntry('$key', '$value'))
            : const {'Content-Type': 'image/png'},
        body: pngBytes,
      );
      if (uploadResponse.statusCode < 200 || uploadResponse.statusCode >= 300) {
        throw Exception(
          'Direct S3 upload failed (${uploadResponse.statusCode}): '
          '${uploadResponse.body}',
        );
      }

      // Older signer processes return only the PUT URL. Keep that deployed
      // response shape working while newer servers also return downloadUrl.
      if (downloadUrl == null || downloadUrl.isEmpty) {
        downloadUrl = await getScreenshotUrl(user: user, objectKey: objectKey);
      }

      // Persist the S3 URL and session association in Laravel. The gallery
      // reads this authenticated, user-scoped record list and caches it in Drift.
      if (user.token?.isNotEmpty == true) {
        await saveScreenshotMetadata(
          user: user,
          screenshotId: screenshotId,
          sessionId: sessionId,
          takenAt: takenAt,
          objectKey: objectKey,
          s3Url: downloadUrl,
          byteSize: pngBytes.length,
          displayIndex: displayIndex,
        );
      }

      developer.log(
        'Screenshot upload succeeded: id=$screenshotId objectKey=$objectKey',
        name: 'witrack.screenshots',
      );
      return ScreenshotS3UploadResult(
        objectKey: objectKey,
        downloadUrl: downloadUrl,
      );
    } catch (error, stackTrace) {
      developer.log(
        'Screenshot upload failed: id=$screenshotId endpoint=${uri.origin}${uri.path}: $error',
        name: 'witrack.screenshots',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  Future<List<Map<String, dynamic>>> listS3Screenshots({
    required AuthUser user,
    String? from,
    String? to,
    String? sessionId,
    int perPage = 100,
  }) async {
    if (!AppEnv.enableRemoteTrackingSync || user.token?.isNotEmpty != true) {
      return const [];
    }
    final query = <String, String>{'per_page': '$perPage'};
    if (from != null) query['from'] = from;
    if (to != null) query['to'] = to;
    if (sessionId != null) query['session_id'] = sessionId;
    final rows = <Map<String, dynamic>>[];
    var page = 1;
    var lastPage = 1;
    do {
      final listingUri = AppEnv.apiUri('tracker/screenshots')
          .replace(queryParameters: {...query, 'page': '$page'});
      final response = await http.get(listingUri, headers: _headers(user));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw Exception(
          'Screenshot listing failed (${response.statusCode}): ${response.body}',
        );
      }
      final body = jsonDecode(response.body);
      if (body is! Map<String, dynamic> || body['data'] is! List) return rows;
      rows.addAll(
        (body['data'] as List).whereType<Map<String, dynamic>>().map(
          (row) => Map<String, dynamic>.from(row),
        ),
      );
      lastPage = int.tryParse('${body['last_page']}') ?? page;
      page++;
    } while (page <= lastPage);
    return rows;
  }

  Future<Uint8List?> fetchScreenshotBytes(String url) async {
    final response = await http.get(Uri.parse(url));
    if (response.statusCode < 200 || response.statusCode >= 300) return null;
    return response.bodyBytes;
  }

  Future<String> getScreenshotUrl({
    required AuthUser user,
    required String objectKey,
  }) async {
    final uri = AppEnv.s3SigningApiUri('v1/screenshots/url')
        .replace(queryParameters: {'objectKey': objectKey});
    final response = await http.get(uri, headers: _headers(user));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception('S3 link refresh failed (${response.statusCode}).');
    }
    final data = jsonDecode(response.body);
    final url = data is Map<String, dynamic> ? data['url']?.toString() : null;
    if (url == null || url.isEmpty) throw Exception('Signer returned no URL.');
    return url;
  }
}

class ScreenshotS3UploadResult {
  const ScreenshotS3UploadResult({
    required this.objectKey,
    required this.downloadUrl,
  });

  final String objectKey;
  final String downloadUrl;
}
