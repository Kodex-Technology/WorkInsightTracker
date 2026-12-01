import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:witrack/data/database/app_database.dart';
import 'package:witrack/data/screenshots/screenshot_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'screenshot encryption falls back when secure storage is unavailable',
    () async {
      final supportDirectory = await Directory.systemTemp.createTemp(
        'witrack_screenshot_store_test_',
      );
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await database.close();
        await supportDirectory.delete(recursive: true);
      });

      final bytes = Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]);
      final store = ScreenshotStore(
        database,
        supportDirectoryProvider: () async => supportDirectory,
      );
      final row = await store.persistCapture(
        userId: 'test-user',
        sessionId: 'test-session',
        displayIndex: 0,
        width: 1,
        height: 1,
        pngBytes: bytes,
      );

      expect(await File(row.filePath).exists(), isTrue);
      final reopenedStore = ScreenshotStore(
        database,
        supportDirectoryProvider: () async => supportDirectory,
      );
      expect(await reopenedStore.readDecrypted(row), bytes);
    },
  );

  test(
    'pending and failed local screenshots remain retryable until uploaded',
    () async {
      final supportDirectory = await Directory.systemTemp.createTemp(
        'witrack_pending_screenshots_test_',
      );
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await database.close();
        await supportDirectory.delete(recursive: true);
      });

      final store = ScreenshotStore(
        database,
        supportDirectoryProvider: () async => supportDirectory,
      );
      Future<Screenshot> capture(String sessionId) => store.persistCapture(
        userId: 'test-user',
        sessionId: sessionId,
        displayIndex: 0,
        width: 1,
        height: 1,
        pngBytes: Uint8List.fromList([1, 2, 3]),
      );

      final pending = await capture('pending');
      final failed = await capture('failed');
      final uploaded = await capture('uploaded');
      await store.updateUploadStatus(id: pending.id, status: 'pending');
      await store.updateUploadStatus(id: failed.id, status: 'failed');
      await store.updateUploadStatus(
        id: uploaded.id,
        status: 'uploaded',
        s3ObjectKey: 'users/utest/2026-12-01/${uploaded.id}.png',
        uploadedAt: DateTime.now().toUtc(),
      );
      await database
          .into(database.screenshots)
          .insert(
            ScreenshotsCompanion.insert(
              id: 'remote-only-failed',
              sessionId: 'session',
              displayIndex: 0,
              takenAt: DateTime.now().toUtc(),
              filePath: '',
              width: 0,
              height: 0,
              uploadStatus: const Value('failed'),
              s3ObjectKey: const Value('already-uploaded'),
            ),
          );

      final retryable = await store.getPendingUploads();
      expect(retryable.map((row) => row.id).toSet(), {
        pending.id,
        failed.id,
        'remote-only-failed',
      });
      expect(retryable.every((row) => row.uploadedAt == null), isTrue);
    },
  );
}
