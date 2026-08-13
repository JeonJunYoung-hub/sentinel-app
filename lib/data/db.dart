import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'models.dart';

/// 앱의 단일 데이터 소스. 클라우드 연결 상태와 무관하게 동작한다.
///
/// (device_id, seq) 를 PRIMARY KEY 로 두고 INSERT OR IGNORE 로 넣는다.
/// 서버의 `$setOnInsert` + 유니크 인덱스 업서트와 같은 의미 —
/// 노드가 원본이므로 먼저 도착한 값이 정본이고, 같은 배치를 몇 번
/// 재전송해도 결과가 같다.
class SentinelDb {
  SentinelDb._(this._db);

  final Database _db;
  Database get raw => _db;

  static SentinelDb? _instance;
  static SentinelDb get instance {
    final db = _instance;
    if (db == null) {
      throw StateError('SentinelDb.open() 을 먼저 호출해야 합니다');
    }
    return db;
  }

  /// [path] 를 주면 그 경로를 그대로 쓴다 (테스트의 인메모리 DB 용).
  static Future<SentinelDb> open({
    String fileName = 'sentinel.db',
    String? path,
  }) async {
    if (_instance != null) return _instance!;
    final db = await openDatabase(
      path ?? p.join(await getDatabasesPath(), fileName),
      version: 3,
      onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
      onCreate: (db, _) async {
        await db.execute('''
          CREATE TABLE devices(
            device_id    TEXT PRIMARY KEY,
            site_name    TEXT,
            ble_id       TEXT,
            last_sync_at INTEGER,
            stationary   INTEGER NOT NULL DEFAULT 0
          )
        ''');
        await db.execute('''
          CREATE TABLE readings(
            device_id     TEXT    NOT NULL,
            seq           INTEGER NOT NULL,
            ts            INTEGER NOT NULL,
            pm25          INTEGER NOT NULL,
            pm10          INTEGER NOT NULL,
            flags         INTEGER NOT NULL DEFAULT 0,
            quality       TEXT    NOT NULL DEFAULT '',
            battery       INTEGER,
            people        INTEGER,
            occ_s         INTEGER,
            dwell_minutes INTEGER,
            temp_c        REAL,
            rh            REAL,
            voc           REAL,
            uploaded      INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY(device_id, seq)
          )
        ''');
        await db.execute(
          'CREATE INDEX idx_readings_ts ON readings(device_id, ts)',
        );
        await db.execute(
          'CREATE INDEX idx_readings_pending ON readings(uploaded, device_id)',
        );
      },
      // 이미 폰에 깔린 앱을 지우지 않고 덮어쓰기 위해. 컬럼만 늘리므로
      // 기존 측정값은 그대로 남고 새 컬럼은 NULL / 0 으로 시작한다.
      onUpgrade: (db, from, to) async {
        if (from < 2) {
          await db.execute(
            'ALTER TABLE devices ADD COLUMN stationary INTEGER NOT NULL '
            'DEFAULT 0',
          );
          await db.execute('ALTER TABLE readings ADD COLUMN people INTEGER');
          await db.execute(
            'ALTER TABLE readings ADD COLUMN dwell_minutes INTEGER',
          );
        }
        // v3 프레임의 공기질 10바이트. pm25/pm10 은 이미 있던 컬럼을 그대로 쓴다.
        if (from < 3) {
          await db.execute('ALTER TABLE readings ADD COLUMN occ_s INTEGER');
          await db.execute('ALTER TABLE readings ADD COLUMN temp_c REAL');
          await db.execute('ALTER TABLE readings ADD COLUMN rh REAL');
          await db.execute('ALTER TABLE readings ADD COLUMN voc REAL');
        }
      },
    );
    return _instance = SentinelDb._(db);
  }

  Future<void> upsertDevice(DeviceInfo device) async {
    await _db.insert(
      'devices',
      device.toRow()..removeWhere((_, v) => v == null),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> touchLastSync(String deviceId, DateTime at) async {
    await _db.update(
      'devices',
      {'last_sync_at': at.millisecondsSinceEpoch ~/ 1000},
      where: 'device_id = ?',
      whereArgs: [deviceId],
    );
  }

  Future<DeviceInfo?> device(String deviceId) async {
    final rows = await _db.query(
      'devices',
      where: 'device_id = ?',
      whereArgs: [deviceId],
      limit: 1,
    );
    return rows.isEmpty ? null : DeviceInfo.fromRow(rows.first);
  }

  /// 최근 동기화 순. 기기 선택 목록이 이 순서로 뜬다.
  Future<List<DeviceInfo>> devices() async {
    final rows = await _db.query(
      'devices',
      orderBy: 'last_sync_at IS NULL, last_sync_at DESC, device_id',
    );
    return rows.map(DeviceInfo.fromRow).toList();
  }

  /// 가장 최근에 동기화한 웨어러블. 계측 화면 본문이 이걸 따라간다.
  ///
  /// 기기 ID 알파벳 순으로 고르면 새로 붙인 노드가 뒤로 밀려서, 방금 받아온
  /// 데이터를 두고 엉뚱한 기기를 보여주게 된다. 한 번도 동기화한 적 없는
  /// 기기(NULL)는 맨 뒤로 보낸다.
  ///
  /// 거치형은 화면 아래 별도 구역이 맡으므로 뒤로 민다 — 웨어러블이 하나도
  /// 없을 때만 올라온다.
  Future<DeviceInfo?> latestDevice() async {
    final rows = await _db.query(
      'devices',
      orderBy: 'stationary, last_sync_at IS NULL, last_sync_at DESC, device_id',
      limit: 1,
    );
    return rows.isEmpty ? null : DeviceInfo.fromRow(rows.first);
  }

  /// 가장 최근에 동기화한 거치형 기기. 없으면 null.
  Future<DeviceInfo?> latestStationaryDevice() async {
    final rows = await _db.query(
      'devices',
      where: 'stationary = 1',
      orderBy: 'last_sync_at IS NULL, last_sync_at DESC, device_id',
      limit: 1,
    );
    return rows.isEmpty ? null : DeviceInfo.fromRow(rows.first);
  }

  /// 멱등 저장. 같은 (device_id, seq) 는 무시된다.
  /// 반환값은 신규 저장 건수 / 중복 건수 — 서버 업로드 응답과 같은 형태.
  Future<InsertResult> insertReadings(List<Reading> readings) async {
    if (readings.isEmpty) return const InsertResult(inserted: 0, duplicated: 0);

    final batch = _db.batch();
    for (final r in readings) {
      batch.insert(
        'readings',
        r.toRow(),
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }
    // OR IGNORE 로 걸러진 행은 rowid 0 을 돌려준다.
    final results = await batch.commit(noResult: false);
    final inserted = results.where((e) => e is int && e != 0).length;
    return InsertResult(
      inserted: inserted,
      duplicated: readings.length - inserted,
    );
  }

  /// 아직 서버로 못 올린 측정값. 오래된 것부터 배치 단위로 꺼낸다.
  Future<List<Reading>> pendingUploads({int limit = 1000}) async {
    final rows = await _db.query(
      'readings',
      where: 'uploaded = 0',
      orderBy: 'device_id, seq',
      limit: limit,
    );
    return rows.map(Reading.fromRow).toList();
  }

  /// 업로드에 성공한 구간을 표시한다.
  /// 서버가 멱등이라 중복으로 처리된 건도 올라간 것으로 본다.
  Future<void> markUploaded(String deviceId, List<int> seqs) async {
    if (seqs.isEmpty) return;
    final placeholders = List.filled(seqs.length, '?').join(',');
    await _db.rawUpdate(
      'UPDATE readings SET uploaded = 1 '
      'WHERE device_id = ? AND seq IN ($placeholders)',
      [deviceId, ...seqs],
    );
  }

  Future<int> pendingCount() async {
    final rows = await _db.rawQuery(
      'SELECT COUNT(*) AS c FROM readings WHERE uploaded = 0',
    );
    return (rows.first['c'] as int?) ?? 0;
  }

  /// 마지막으로 받은 seq. 다음 BLE 다운로드의 시작점으로 쓴다.
  Future<int> lastSeq(String deviceId) async {
    final rows = await _db.rawQuery(
      'SELECT MAX(seq) AS s FROM readings WHERE device_id = ?',
      [deviceId],
    );
    return (rows.first['s'] as int?) ?? -1;
  }

  /// 기기와 그 측정값을 통째로 지운다. 서버에 올린 것까지 지우지는 않는다.
  ///
  /// 잘못 붙은 기기나 시험용 데이터를 화면에서 치우는 용도다.
  /// 다시 동기화하면 노드가 처음부터 보내므로 되살릴 수 있다.
  Future<int> deleteDevice(String deviceId) async {
    final removed = await _db.delete(
      'readings',
      where: 'device_id = ?',
      whereArgs: [deviceId],
    );
    await _db.delete('devices', where: 'device_id = ?', whereArgs: [deviceId]);
    return removed;
  }

  Future<void> close() async {
    await _db.close();
    _instance = null;
  }
}

class InsertResult {
  const InsertResult({required this.inserted, required this.duplicated});
  final int inserted;
  final int duplicated;
  int get total => inserted + duplicated;
}
