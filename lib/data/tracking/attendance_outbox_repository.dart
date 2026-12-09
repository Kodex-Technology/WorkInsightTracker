import 'package:drift/drift.dart';
import 'package:witrack/data/database/app_database.dart';

class AttendanceOutboxRepository {
  AttendanceOutboxRepository(this._db);

  final AppDatabase _db;

  Future<void> saveSection({
    required String sectionId,
    required String userId,
    required DateTime startedAt,
    required DateTime lastTo,
    required int idleMs,
    required int pausedMs,
    required String? projectId,
    required String? note,
    required bool closed,
    String? activityJson,
  }) => _db.transaction(() async {
    final old = await getSection(sectionId);
    final snapshot = activityJson ?? old?.activityJson;
    final closedEarlierThanLastUpdate =
        closed && old != null && lastTo.isBefore(old.lastTo);
    final syncedTo = closedEarlierThanLastUpdate ? null : old?.syncedTo;
    // A gap can raise idle / paused without moving `to` (same second).
    final totalsChanged =
        old != null && (old.idleMs != idleMs || old.pausedMs != pausedMs);
    final activityChanged = old != null && old.activityJson != snapshot;
    final status = old?.status == 'rejected'
        ? 'rejected'
        : !totalsChanged &&
              !activityChanged &&
              old?.status != 'pending' &&
              syncedTo != null &&
              !syncedTo.isBefore(lastTo)
        ? 'synced'
        : 'pending';
    await _db
        .into(_db.attendanceOutbox)
        .insertOnConflictUpdate(
          AttendanceOutboxCompanion.insert(
            sectionId: sectionId,
            userId: userId,
            startedAt: startedAt.toUtc(),
            lastTo: lastTo.toUtc(),
            idleMs: idleMs,
            pausedMs: pausedMs,
            projectId: Value(projectId),
            note: Value(note),
            activityJson: Value(snapshot),
            closed: Value(closed),
            syncedTo: Value(syncedTo),
            status: Value(status),
            attempts: Value(old?.attempts ?? 0),
            lastError: Value(old?.lastError),
            updatedAt: DateTime.now().toUtc(),
          ),
        );
  });

  Future<AttendanceOutboxData?> getSection(String sectionId) => (_db.select(
    _db.attendanceOutbox,
  )..where((row) => row.sectionId.equals(sectionId))).getSingleOrNull();

  Future<List<AttendanceOutboxData>> pendingSections(String userId) async {
    final rows =
        await (_db.select(_db.attendanceOutbox)
              ..where(
                (row) =>
                    row.userId.equals(userId) &
                    row.status.isNotValue('rejected'),
              )
              ..orderBy([(row) => OrderingTerm.asc(row.startedAt)]))
            .get();
    return rows
        .where(
          (row) =>
              row.status == 'pending' ||
              row.syncedTo == null ||
              row.syncedTo!.isBefore(row.lastTo),
        )
        .toList();
  }

  Future<void> recordAttempt(String sectionId) async {
    final row = await getSection(sectionId);
    if (row == null) return;
    await (_db.update(
      _db.attendanceOutbox,
    )..where((item) => item.sectionId.equals(sectionId))).write(
      AttendanceOutboxCompanion(
        attempts: Value(row.attempts + 1),
        updatedAt: Value(DateTime.now().toUtc()),
      ),
    );
  }

  /// [idleMs] / [pausedMs] are the values that were sent; a row updated while
  /// the request was in flight stays pending.
  Future<void> markSynced(
    String sectionId,
    DateTime sentTo, {
    int? idleMs,
    int? pausedMs,
    Value<String?> activityJson = const Value.absent(),
  }) => _db.transaction(() async {
    final row = await getSection(sectionId);
    if (row == null) return;
    final totalsChanged =
        (idleMs != null && idleMs != row.idleMs) ||
        (pausedMs != null && pausedMs != row.pausedMs) ||
        (activityJson.present && activityJson.value != row.activityJson) ||
        (row.closed && sentTo.isAfter(row.lastTo));
    final syncedTo = row.syncedTo == null || row.syncedTo!.isBefore(sentTo)
        ? sentTo
        : row.syncedTo!;
    await (_db.update(
      _db.attendanceOutbox,
    )..where((item) => item.sectionId.equals(sectionId))).write(
      AttendanceOutboxCompanion(
        syncedTo: Value(syncedTo),
        status: Value(
          totalsChanged || syncedTo.isBefore(row.lastTo) ? 'pending' : 'synced',
        ),
        lastError: const Value(null),
        updatedAt: Value(DateTime.now().toUtc()),
      ),
    );
  });

  Future<void> recordFailure(String sectionId, String error) async {
    await (_db.update(
      _db.attendanceOutbox,
    )..where((item) => item.sectionId.equals(sectionId))).write(
      AttendanceOutboxCompanion(
        lastError: Value(error),
        status: const Value('pending'),
        updatedAt: Value(DateTime.now().toUtc()),
      ),
    );
  }

  Future<void> markRejected(String sectionId, String error) async {
    await (_db.update(
      _db.attendanceOutbox,
    )..where((item) => item.sectionId.equals(sectionId))).write(
      AttendanceOutboxCompanion(
        lastError: Value(error),
        status: const Value('rejected'),
        updatedAt: Value(DateTime.now().toUtc()),
      ),
    );
  }

  Future<int> closeInterruptedSections() async {
    final open = await (_db.select(
      _db.attendanceOutbox,
    )..where((row) => row.closed.equals(false))).get();
    for (final row in open) {
      await (_db.update(
        _db.attendanceOutbox,
      )..where((item) => item.sectionId.equals(row.sectionId))).write(
        AttendanceOutboxCompanion(
          closed: const Value(true),
          status: Value(row.status == 'rejected' ? 'rejected' : 'pending'),
          updatedAt: Value(DateTime.now().toUtc()),
        ),
      );
    }
    return open.length;
  }
}
