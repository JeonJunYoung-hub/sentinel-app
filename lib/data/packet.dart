import 'dart:convert';
import 'dart:typed_data';

import 'models.dart';

/// 노드 → 앱 바이너리 전송 프레임.
///
/// 펌웨어의 `src/frame.h` 와 짝을 이룬다. 여기 상수를 고칠 일이 생기면 그쪽도
/// 같이 고쳐야 한다. (NFC 페이로드와 BLE 다운로드가 같은 프레임을 쓴다)
///
/// 헤더 16바이트 + 레코드 N개 + CRC16 2바이트, 모든 정수는 리틀엔디언.
///
/// ```
/// off size  field
///   0    4  magic        'SNTL'
///   4    1  version      = 1 (웨어러블) | 3 (프레젠스)
///   5    1  recordSize   = 14 | 24
///   6    2  recordCount  uint16
///   8    8  deviceId     ASCII, 0x00 패딩
///  16   R*N records
///  end   2  crc16-ccitt  (0..end 구간)
/// ```
///
/// **레코드는 크기가 아니라 version 으로 갈린다.** 길이로 갈랐다가 v2(재실 전용
/// 14바이트)를 웨어러블로 잘못 읽은 적이 있다.
///
/// version 1 — 웨어러블 공기질 노드 (BMV080 + SHT40), 14바이트:
/// ```
///   0    4  seq    uint32
///   4    4  ts     uint32  unix seconds (UTC)
///   8    2  pm25   uint16  µg/m³
///  10    2  pm10   uint16  µg/m³
///  12    1  flags  uint8   NodeFlags
///  13    1  batt   uint8   %
/// ```
///
/// version 3 — 프레젠스 노드 (IWRL6432 mmWave + SEN5x), 24바이트. 앞 14바이트가
/// 재실이고 뒤 10바이트가 공기질이다:
/// ```
///   0    4  seq        uint32
///   4    4  ts         uint32  unix seconds (UTC)
///   8    1  headcount  uint8   그 창에서 동시에 잡힌 최대 인원
///   9    1  occS       uint8   창 중 점유였던 초
///  10    2  dwellS     uint16  끊기지 않은 재실 시간 (창 경계를 넘어 누적)
///  12    1  flags      uint8   NodeFlags
///  13    1  batt       uint8   %
///  14    2  pm25       uint16  0.1 µg/m³, 창 안 최댓값. 0xFFFF = 측정 안 됨
///  16    2  pm10       uint16  0.1 µg/m³, 창 안 최댓값
///  18    2  temp        int16  0.01 °C,   0x7FFF = 측정 안 됨
///  20    2  rh          int16  0.01 %RH
///  22    2  voc         int16  0.1 VOC 지수 (SEN54/55만)
/// ```
///
/// 측정 안 됨 센티널이 부호 있는 필드만 다른 이유: SEN5x 는 없는 값을 전부
/// `0xFFFF` 로 답하는데 int16 에서 그건 `-1` 이고, −0.01 °C 는 실제로 나올 수 있는
/// 값이다.
class SentinelPacket {
  static const magic = 0x4C544E53; // 'SNTL' little-endian
  static const headerSize = 16;
  static const crcSize = 2;

  /// v1 웨어러블 레코드.
  static const recordSize = 14;

  /// v3 프레젠스 레코드 = 재실 14바이트 + 공기질 10바이트.
  static const presenceRecordSize = 24;

  static const supportedVersion = 1;
  static const presenceVersion = 3;

  /// 센서가 "그 값은 없다" 고 답한 것. 0 과 구분해야 한다 — 팬이 멈춘 센서의
  /// PM 0 은 "공기 깨끗함" 으로 읽히고, 그게 이 제품이 내면 안 되는 유일한
  /// 거짓말이다.
  static const unknownU = 0xFFFF;
  static const unknownS = 0x7FFF;

  const SentinelPacket({
    required this.deviceId,
    required this.readings,
    this.stationary = false,
  });

  final String deviceId;
  final List<Reading> readings;

  /// 재실 정보를 실은 프레임 — 거치형 기기다.
  final bool stationary;

  /// 헤더만 보고 전체 프레임 길이를 계산한다.
  /// BLE 수신 중 "몇 바이트 더 받아야 하는지" 판단하는 데 쓴다.
  /// 헤더가 아직 다 안 왔거나 매직·레코드 크기가 이상하면 null.
  static int? expectedLength(List<int> bytes) {
    if (bytes.length < headerSize) return null;
    final view = ByteData.sublistView(Uint8List.fromList(bytes));
    if (view.getUint32(0, Endian.little) != magic) return null;
    final size = view.getUint8(5);
    if (size != recordSize && size != presenceRecordSize) return null;
    final count = view.getUint16(6, Endian.little);
    return headerSize + count * size + crcSize;
  }

  /// 매직이 맞는지만 빠르게 확인 (NFC 페이로드가 프레임인지 핸드셰이크인지 구분용).
  static bool looksLikeFrame(List<int> bytes) => expectedLength(bytes) != null;

  /// [now]는 ts 이상값 판정 기준 시각. 테스트에서 주입한다.
  static SentinelPacket parse(List<int> bytes, {DateTime? now}) {
    final expected = expectedLength(bytes);
    if (expected == null) {
      throw const PacketException('SNTL 프레임이 아닙니다 (매직/레코드 크기 불일치)');
    }
    if (bytes.length < expected) {
      throw PacketException('프레임이 잘렸습니다 (${bytes.length}/$expected 바이트)');
    }

    final data = Uint8List.fromList(bytes.sublist(0, expected));
    final view = ByteData.sublistView(data);

    final version = view.getUint8(4);
    if (version != supportedVersion && version != presenceVersion) {
      throw PacketException('지원하지 않는 프레임 버전: $version');
    }
    final size = view.getUint8(5);
    final presence = version == presenceVersion;
    if (presence && size != presenceRecordSize) {
      throw PacketException('v3 레코드 크기 불일치: $size');
    }
    if (!presence && size != recordSize) {
      throw PacketException('v1 레코드 크기 불일치: $size');
    }

    final crcGiven = view.getUint16(expected - crcSize, Endian.little);
    final crcCalc = crc16(data.sublist(0, expected - crcSize));
    if (crcGiven != crcCalc) {
      throw PacketException(
        'CRC 불일치 (수신 0x${crcGiven.toRadixString(16)}, '
        '계산 0x${crcCalc.toRadixString(16)})',
      );
    }

    final deviceId = ascii
        .decode(data.sublist(8, 16), allowInvalid: true)
        .replaceAll('\x00', '')
        .trim();

    final reference = now ?? DateTime.now().toUtc();
    final count = view.getUint16(6, Endian.little);

    // RTC 없는 노드는 ts 자리에 부팅 후 경과 초(카운터)를 넣는다.
    // 가장 큰 카운터를 '지금'으로 잡아 나머지를 역산한다 — 접속 시점에
    // 시각을 넣어 줘도 **이미 기록된** 레코드는 고쳐지지 않기 때문이다.
    //
    // ts 와 flags 는 v1·v3 이 같은 자리라 레이아웃 분기가 필요 없다.
    //
    // ponytail: 마지막 레코드가 방금 측정된 것이라고 가정한다. 노드를 껐다가
    //           한참 뒤에 동기화하면 그 공백만큼 전체가 밀린다. 정확히 하려면
    //           펌웨어가 '전송 시점의 현재 카운터'를 함께 보내야 한다.
    var anchor = 0;
    for (var i = 0; i < count; i++) {
      final o = headerSize + i * size;
      if (view.getUint8(o + 12) & NodeFlags.rtcUnset != 0) {
        final counter = view.getUint32(o + 4, Endian.little);
        if (counter > anchor) anchor = counter;
      }
    }

    final readings = <Reading>[];

    for (var i = 0; i < count; i++) {
      final o = headerSize + i * size;
      final raw = view.getUint32(o + 4, Endian.little);
      final flags = view.getUint8(o + 12);
      final derived = flags & NodeFlags.rtcUnset != 0;

      final ts = derived
          ? reference.subtract(Duration(seconds: anchor - raw))
          : DateTime.fromMillisecondsSinceEpoch(raw * 1000, isUtc: true);

      /// 0xFFFF = 센서가 그 값을 안 줬다. 0 과 구분해야 한다.
      int? u(int off) {
        final v = view.getUint16(off, Endian.little);
        return v == unknownU ? null : v;
      }

      double? s(int off, double scale) {
        final v = view.getInt16(off, Endian.little);
        return v == unknownS ? null : v / scale;
      }

      // v3 는 0.1 µg/m³ 로 보낸다. DB·서버·화면이 전부 정수 µg/m³ 이고 0.1 자리는
      // 센서 정밀도(±5 µg/m³)보다 훨씬 작아서 여기서 내린다.
      final rawPm25 = presence ? u(o + 14) : view.getUint16(o + 8, Endian.little);
      final rawPm10 = presence ? u(o + 16) : view.getUint16(o + 10, Endian.little);
      final pm25 = rawPm25 == null ? null : (presence ? rawPm25 / 10 : rawPm25).round();
      final pm10 = rawPm10 == null ? null : (presence ? rawPm10 / 10 : rawPm10).round();

      // 이상값 비파기 원칙: 버리지 않고 태그만 붙인다.
      final quality = <String>[
        if (derived) QualityTag.tsDerived,
        if (ts.isAfter(reference.add(const Duration(minutes: 5))))
          QualityTag.tsFuture,
        if (ts.isBefore(reference.subtract(const Duration(days: 365))))
          QualityTag.tsStale,
        if (pm25 == null || pm10 == null) QualityTag.pmAbsent,
      ];

      readings.add(
        Reading(
          deviceId: deviceId,
          seq: view.getUint32(o, Endian.little),
          ts: ts,
          // pm25/pm10 은 non-null 이고 SQLite 도 NOT NULL 이다. 센서가 값을 안 준
          // 경우 0 을 넣되 pm_absent 태그를 같이 달아서 'PM 0 = 좋음' 으로 읽히지
          // 않게 한다. 집계에서 걸러낼 근거가 그 태그다.
          pm25: pm25 ?? 0,
          pm10: pm10 ?? 0,
          flags: flags,
          quality: quality,
          battery: view.getUint8(o + 13),
          people: presence ? view.getUint8(o + 8) : null,
          occSeconds: presence ? view.getUint8(o + 9) : null,
          // 펌웨어는 초로 보내고 화면은 분을 쓴다.
          dwellMinutes: presence
              ? view.getUint16(o + 10, Endian.little) ~/ 60
              : null,
          tempC: presence ? s(o + 18, 100) : null,
          rh: presence ? s(o + 20, 100) : null,
          voc: presence ? s(o + 22, 10) : null,
        ),
      );
    }

    return SentinelPacket(
      deviceId: deviceId,
      readings: readings,
      stationary: presence,
    );
  }

  /// 테스트·데모용 인코더. 실제 앱 경로에서는 쓰지 않는다.
  ///
  /// [stationary] 면 v3 24바이트 레코드로 쓴다 — Reading 의 재실·온습도가 실린다.
  static Uint8List encode(
    String deviceId,
    List<Reading> readings, {
    bool stationary = false,
  }) {
    final size = stationary ? presenceRecordSize : recordSize;
    final total = headerSize + readings.length * size + crcSize;
    final data = Uint8List(total);
    final view = ByteData.sublistView(data);

    view.setUint32(0, magic, Endian.little);
    view.setUint8(4, stationary ? presenceVersion : supportedVersion);
    view.setUint8(5, size);
    view.setUint16(6, readings.length, Endian.little);
    final id = ascii.encode(deviceId.padRight(8, '\x00')).sublist(0, 8);
    data.setRange(8, 16, id);

    void putS(int off, double? v, double scale) => view.setInt16(
      off,
      v == null ? unknownS : (v * scale).round(),
      Endian.little,
    );

    for (var i = 0; i < readings.length; i++) {
      final r = readings[i];
      final o = headerSize + i * size;
      view.setUint32(o, r.seq, Endian.little);
      view.setUint32(o + 4, r.ts.millisecondsSinceEpoch ~/ 1000, Endian.little);

      if (stationary) {
        view.setUint8(o + 8, r.people ?? 0);
        view.setUint8(o + 9, r.occSeconds ?? 0);
        view.setUint16(o + 10, (r.dwellMinutes ?? 0) * 60, Endian.little);
      } else {
        view.setUint16(o + 8, r.pm25, Endian.little);
        view.setUint16(o + 10, r.pm10, Endian.little);
      }
      view.setUint8(o + 12, r.flags);
      view.setUint8(o + 13, r.battery ?? 100);

      if (stationary) {
        final absent = r.quality.contains(QualityTag.pmAbsent);
        view.setUint16(
          o + 14,
          absent ? unknownU : r.pm25 * 10,
          Endian.little,
        );
        view.setUint16(
          o + 16,
          absent ? unknownU : r.pm10 * 10,
          Endian.little,
        );
        putS(o + 18, r.tempC, 100);
        putS(o + 20, r.rh, 100);
        putS(o + 22, r.voc, 10);
      }
    }

    view.setUint16(
      total - crcSize,
      crc16(data.sublist(0, total - crcSize)),
      Endian.little,
    );
    return data;
  }

  /// CRC-16/CCITT-FALSE (poly 0x1021, init 0xFFFF).
  static int crc16(List<int> bytes) {
    var crc = 0xFFFF;
    for (final b in bytes) {
      crc ^= b << 8;
      for (var i = 0; i < 8; i++) {
        crc = (crc & 0x8000) != 0 ? ((crc << 1) ^ 0x1021) : (crc << 1);
        crc &= 0xFFFF;
      }
    }
    return crc;
  }
}

class PacketException implements Exception {
  const PacketException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// NFC 태그가 프레임 대신 핸드셰이크를 담고 있을 때의 내용.
///
/// 텍스트 형식: `SNTL1|<deviceId>|<bleId>|<siteName>`
/// (bleId·siteName은 생략 가능)
class NodeHandshake {
  const NodeHandshake({required this.deviceId, this.bleId, this.siteName});

  final String deviceId;
  final String? bleId;
  final String? siteName;

  static NodeHandshake? tryParse(String text) {
    final parts = text.trim().split('|');
    if (parts.length < 2 || parts.first != 'SNTL1') return null;
    String? at(int i) =>
        parts.length > i && parts[i].isNotEmpty ? parts[i] : null;
    return NodeHandshake(
      deviceId: parts[1],
      bleId: at(2),
      siteName: at(3),
    );
  }
}
