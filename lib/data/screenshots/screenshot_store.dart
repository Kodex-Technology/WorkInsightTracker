import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';
import 'package:witrack/data/database/app_database.dart';

class ScreenshotFilter {
  const ScreenshotFilter({this.day, this.projectId, this.taskId});

  /// Local calendar day `yyyy-MM-dd`. Null = all days.
  final String? day;
  final String? projectId;
  final String? taskId;

  ScreenshotFilter copyWith({
    String? day,
    String? projectId,
    String? taskId,
    bool clearDay = false,
    bool clearProject = false,
    bool clearTask = false,
  }) {
    return ScreenshotFilter(
      day: clearDay ? null : (day ?? this.day),
      projectId: clearProject ? null : (projectId ?? this.projectId),
      taskId: clearTask ? null : (taskId ?? this.taskId),
    );
  }
}

class ScreenshotStore {
  ScreenshotStore(
    this._db, {
    FlutterSecureStorage? storage,
    this._supportDirectoryProvider,
  }) : _storage = storage ?? const FlutterSecureStorage();

  final AppDatabase _db;
  final FlutterSecureStorage _storage;
  final Future<Directory> Function()? _supportDirectoryProvider;
  final _uuid = const Uuid();

  static const _secureKeyName = 'witrack.screenshot.aes';
  static const _keyFileName = '.screenshot_aes.key';
  static final _dayFormat = DateFormat('yyyy-MM-dd');

  enc.Key? _cachedKey;
  Future<enc.Key>? _keyLoad;
  bool _loggedSecureStorageFallback = false;
  int _timestampRepairs = 0;
  int get timestampRepairs => _timestampRepairs;

  static String dayKey(DateTime localTime) => _dayFormat.format(localTime);

  Future<Directory> _dir() async {
    final root =
        await (_supportDirectoryProvider?.call() ??
            getApplicationSupportDirectory());
    final dir = Directory(p.join(root.path, 'screenshots'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  File _keyFile(Directory dir) => File(p.join(dir.path, _keyFileName));

  /// Stable key: prefer on-disk file (survives secure-storage wipe), then
  /// migrate from secure storage, else create once. Never race-regenerate.
  Future<enc.Key> _aesKey() {
    final cached = _cachedKey;
    if (cached != null) return Future.value(cached);
    return _keyLoad ??= _loadOrCreateKey().then((key) {
      _cachedKey = key;
      return key;
    });
  }

  Future<Iterable<Directory>> _legacyScreenshotDirs(Directory current) async {
    final parent = current.parent; // …/Witrack/<ProductName>
    final company = parent.parent; // …/Witrack
    if (!await company.exists()) return const [];
    // ProductName briefly became "WorkInsight Tracker" and split storage.
    final candidates = <Directory>[
      Directory(p.join(company.path, 'Witrack', 'screenshots')),
      Directory(p.join(company.path, 'WorkInsight Tracker', 'screenshots')),
      current,
    ];
    return candidates;
  }

  Future<enc.Key> _loadOrCreateKey() async {
    final dir = await _dir();
    final file = _keyFile(dir);

    // 1) Key file beside screenshots (stable across display-name changes).
    for (final shotDir in await _legacyScreenshotDirs(dir)) {
      final candidate = _keyFile(shotDir);
      if (!await candidate.exists()) continue;
      final raw = (await candidate.readAsString()).trim();
      if (raw.isEmpty) continue;
      await file.writeAsString(raw, flush: true);
      await _mirrorKeyToSecureStorage(raw);
      return enc.Key.fromBase64(raw);
    }

    if (await file.exists()) {
      final raw = (await file.readAsString()).trim();
      if (raw.isNotEmpty) {
        await _mirrorKeyToSecureStorage(raw);
        return enc.Key.fromBase64(raw);
      }
    }

    // Secure storage is preferred, but can be unavailable in desktop builds.
    final fromSecure = await _readKeyFromSecureStorage();
    if (fromSecure != null && fromSecure.isNotEmpty) {
      await file.writeAsString(fromSecure, flush: true);
      return enc.Key.fromBase64(fromSecure);
    }

    // 3) Create once — never race-regenerate (single-flight via _keyLoad).
    final key = enc.Key.fromSecureRandom(32);
    await file.writeAsString(key.base64, flush: true);
    await _mirrorKeyToSecureStorage(key.base64);
    return key;
  }

  Future<String?> _readKeyFromSecureStorage() async {
    try {
      return await _storage.read(key: _secureKeyName);
    } catch (_) {
      _logSecureStorageFallback();
      return null;
    }
  }

  Future<void> _mirrorKeyToSecureStorage(String value) async {
    try {
      await _storage.write(key: _secureKeyName, value: value);
    } catch (_) {
      _logSecureStorageFallback();
    }
  }

  void _logSecureStorageFallback() {
    if (_loggedSecureStorageFallback) return;
    _loggedSecureStorageFallback = true;
    developer.log(
      'Screenshot key secure storage is unavailable; using the stable key in the app support directory.',
      name: 'witrack.screenshots',
    );
  }

  enc.Encrypter _encrypter(enc.Key key, {required String mode}) {
    if (mode == 'cbc') {
      return enc.Encrypter(enc.AES(key, mode: enc.AESMode.cbc));
    }
    // Legacy default from encrypt package (SIC + PKCS7).
    return enc.Encrypter(enc.AES(key, mode: enc.AESMode.sic));
  }

  /// Persist encrypted capture with filterable dimensions for local UI + future sync.
  Future<Screenshot> persistCapture({
    String? userId,
    required String sessionId,
    String? sectionId,
    String? projectId,
    String? taskId,
    required int displayIndex,
    required int width,
    required int height,
    required Uint8List pngBytes,
    bool isTestCapture = false,
    bool persistImage = true,
    DateTime? takenAt,
    Map<String, Object?>? metadata,
  }) async {
    final id = _uuid.v4();
    var filePath = '';
    if (persistImage) {
      final key = await _aesKey();
      final iv = enc.IV.fromSecureRandom(16);
      const mode = 'cbc';
      final encrypted = _encrypter(
        key,
        mode: mode,
      ).encryptBytes(pngBytes, iv: iv);
      final dir = await _dir();
      final file = File(p.join(dir.path, '$id.bin'));
      final payload = jsonEncode({
        'v': 2,
        'mode': mode,
        'iv': iv.base64,
        'data': encrypted.base64,
      });
      await file.writeAsString(payload, flush: true);
      filePath = file.path;
    }

    final at = (takenAt ?? DateTime.now()).toUtc();
    final localDay = dayKey(at.toLocal());

    return _db
        .into(_db.screenshots)
        .insertReturning(
          ScreenshotsCompanion.insert(
            id: id,
            sessionId: sessionId,
            sectionId: Value(sectionId),
            projectId: Value(projectId),
            taskId: Value(taskId),
            takenDay: Value(localDay),
            displayIndex: displayIndex,
            takenAt: at,
            filePath: filePath,
            width: width,
            height: height,
            byteSize: Value(pngBytes.length),
            isTestCapture: Value(isTestCapture),
            metadataJson: Value(
              jsonEncode({
                ...?metadata,
                if (userId != null) 'userId': userId,
                'capturedAtUtc': at.toIso8601String(),
              }),
            ),
          ),
        );
  }

  Future<Uint8List?> readDecrypted(Screenshot row) async {
    try {
      final file = File(row.filePath);
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return null;
      final payload = Map<String, dynamic>.from(decoded);
      final ivB64 = payload['iv'];
      final dataB64 = payload['data'];
      if (ivB64 is! String || dataB64 is! String) return null;

      final key = await _aesKey();
      final iv = enc.IV.fromBase64(ivB64);
      final data = enc.Encrypted.fromBase64(dataB64);
      final declared = payload['mode'] as String?;

      final modes = <String>[?declared, 'sic', 'cbc'];
      final tried = <String>{};
      for (final mode in modes) {
        if (!tried.add(mode)) continue;
        try {
          final bytes = _encrypter(key, mode: mode).decryptBytes(data, iv: iv);
          return Uint8List.fromList(bytes);
        } catch (_) {
          // try next mode
        }
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Stream<List<Screenshot>> watchRecent({int limit = 200}) {
    return watchFiltered(const ScreenshotFilter(), limit: limit);
  }

  Stream<List<Screenshot>> watchFiltered(
    ScreenshotFilter filter, {
    int limit = 200,
  }) {
    final query = _db.select(_db.screenshots)
      ..orderBy([(t) => OrderingTerm.desc(t.takenAt)])
      ..limit(limit);

    if (filter.day != null) {
      final day = filter.day!;
      // Exact local calendar day only (no ±hours leakage into adjacent days).
      final startLocal = DateTime.parse(day); // yyyy-MM-dd → local midnight
      final endLocal = startLocal.add(const Duration(days: 1));
      final startUtc = startLocal.toUtc();
      final endUtc = endLocal.toUtc();
      query.where(
        (t) =>
            t.takenDay.equals(day) |
            (t.takenDay.isNull() &
                t.takenAt.isBiggerOrEqualValue(startUtc) &
                t.takenAt.isSmallerThanValue(endUtc)),
      );
    }
    if (filter.projectId != null) {
      query.where((t) => t.projectId.equals(filter.projectId!));
    }
    if (filter.taskId != null) {
      query.where((t) => t.taskId.equals(filter.taskId!));
    }

    return query.watch();
  }

  Future<List<String>> distinctTakenDays({
    String? userId,
    int limit = 60,
  }) async {
    final rows =
        await (_db.select(_db.screenshots)
              ..orderBy([(t) => OrderingTerm.desc(t.takenAt)])
              ..limit(500))
            .get();
    final days = <String>{};
    for (final row in rows) {
      if (userId != null && _userId(row) != userId) continue;
      final day = row.takenDay ?? dayKey(row.takenAt.toLocal());
      days.add(day);
      if (days.length >= limit) break;
    }
    final list = days.toList()..sort((a, b) => b.compareTo(a));
    return list;
  }

  Future<void> deleteScreenshot(String id) async {
    final row = await (_db.select(
      _db.screenshots,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row != null) {
      final file = File(row.filePath);
      if (await file.exists()) {
        await file.delete();
      }
    }
    await (_db.delete(_db.screenshots)..where((t) => t.id.equals(id))).go();
  }

  Future<void> updateUploadStatus({
    required String id,
    required String status,
    String? s3ObjectKey,
    String? s3Url,
    DateTime? uploadedAt,
  }) async {
    Value<String?> metadataValue = const Value.absent();
    if (s3Url != null) {
      final row = await (_db.select(
        _db.screenshots,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      final metadata = <String, Object?>{};
      try {
        final decoded = jsonDecode(row?.metadataJson ?? '');
        if (decoded is Map) metadata.addAll(Map<String, Object?>.from(decoded));
      } catch (_) {}
      metadata['s3Url'] = s3Url;
      metadataValue = Value(jsonEncode(metadata));
    }
    await (_db.update(_db.screenshots)..where((t) => t.id.equals(id))).write(
      ScreenshotsCompanion(
        uploadStatus: Value(status),
        s3ObjectKey: s3ObjectKey != null
            ? Value(s3ObjectKey)
            : const Value.absent(),
        metadataJson: metadataValue,
        uploadedAt: uploadedAt != null
            ? Value(uploadedAt)
            : const Value.absent(),
      ),
    );
  }

  Future<void> upsertRemoteScreenshot({
    required String id,
    required String sessionId,
    required String userId,
    required String objectKey,
    required String s3Url,
    required DateTime takenAt,
    String? takenDay,
    int displayIndex = 0,
    int byteSize = 0,
  }) async {
    final existing = await (_db.select(
      _db.screenshots,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    final metadata = <String, Object?>{};
    try {
      final decoded = jsonDecode(existing?.metadataJson ?? '{}');
      if (decoded is Map) metadata.addAll(Map<String, Object?>.from(decoded));
    } catch (_) {}
    metadata.addAll({'userId': userId, 's3Url': s3Url});
    var effectiveAt = existing?.takenAt ?? takenAt.toUtc();
    final shift = takenAt.toUtc().difference(effectiveAt);
    final localOffset = effectiveAt.toLocal().timeZoneOffset;
    final repairTime =
        existing?.uploadStatus == 'uploaded' &&
        metadata['capturedAtUtc'] == null &&
        metadata['serverUtcV1'] != true &&
        (shift == const Duration(hours: 5) ||
            (localOffset != Duration.zero && shift == localOffset));
    if (repairTime) {
      effectiveAt = takenAt.toUtc();
    }
    metadata['serverUtcV1'] = true;
    await _db
        .into(_db.screenshots)
        .insertOnConflictUpdate(
          ScreenshotsCompanion.insert(
            id: id,
            sessionId: sessionId,
            displayIndex: displayIndex,
            takenAt: effectiveAt,
            filePath: existing?.filePath ?? '',
            width: existing?.width ?? 0,
            height: existing?.height ?? 0,
            byteSize: Value(byteSize),
            isTestCapture: Value(existing?.isTestCapture ?? false),
            projectId: Value(existing?.projectId),
            taskId: Value(existing?.taskId),
            takenDay: Value(dayKey(effectiveAt.toLocal())),
            metadataJson: Value(jsonEncode(metadata)),
            uploadStatus: const Value('uploaded'),
            s3ObjectKey: Value(objectKey),
            uploadedAt: Value(DateTime.now().toUtc()),
          ),
        );
    if (repairTime) _timestampRepairs++;
  }

  String? _userId(Screenshot row) {
    try {
      final decoded = jsonDecode(row.metadataJson ?? '');
      return decoded is Map ? decoded['userId']?.toString() : null;
    } catch (_) {
      return null;
    }
  }

  Future<List<Screenshot>> getPendingUploads() async {
    return (_db.select(_db.screenshots)
          ..where(
            (t) =>
                (t.uploadStatus.isNull() |
                    t.uploadStatus.equals('pending') |
                    t.uploadStatus.equals('failed')) &
                (t.filePath.isNotValue('') |
                    (t.s3ObjectKey.isNotNull() &
                        t.s3ObjectKey.isNotValue(''))) &
                t.uploadedAt.isNull(),
          )
          ..orderBy([(t) => OrderingTerm.desc(t.takenAt)])
          ..limit(100))
        .get();
  }
}
