import 'dart:convert';
import 'dart:typed_data';

import 'models.dart';

/// 노드 → 앱 바이너리 전송 프레임.
///
/// 헤더 16바이트 + 레코드 N개 + CRC16 2바이트, 모든 정수는 리틀엔디언.
///
/// ```
/// off size  field
///   0    4  magic        'SNTL'
///   4    1  version      = 1 (웨어러블) | 2 (프레젠스)
///   5    1  recordSize   = 14 | 18
///   6    2  recordCount  uint16
///   8    8  deviceId     ASCII, 0x00 패딩
///  16   R*N records
///  end   2  crc16-ccitt  (0..end 구간)
/// ```
///
/// **레코드는 크기가 아니라 version 으로 갈린다.** v1 과 v2 는 둘 다 14바이트라
/// 길이만으로는 구분되지 않는다 — 펌웨어(`src/frame.h`)가 version 바이트를 두는
/// 이유가 이것이다.
///
/// version 1 — 웨어러블 노드 (BMV080 + SHT40):
/// ```
///   0    4  seq    uint32
///   4    4  ts     uint32  unix seconds (UTC)
///   8    2  pm25   uint16  µg/m³
///  10    2  pm10   uint16  µg/m³
///  12    1  flags  uint8   NodeFlags
///  13    1  batt   uint8   %
/// ```
///
/// version 2 — 프레젠스 노드 (IWRL6432 mmWave). seq·ts·flags·batt 는 v1 과
/// **같은 자리**고, 8~11 네 바이트만 다르다:
/// ```
///   8    1  headcount uint8   동시 최대 인원 (NO_TRACKER 면 0/1 하한선)
///   9    1  occ_s     uint8   윈도우 중 점유였던 초
///  10    2  dwell_s   uint16  끊기지 않은 재실 시간 (초)
/// ```
/// 이 노드에는 PM 센서가 없다 — [QualityTag.pmAbsent] 참고.
///
/// version 1 + recordSize 18 — 재실 정보를 뒤에 붙인 옛 거치형 가정 형식.
/// 지금 이 형식을 내보내는 펌웨어는 없지만 파싱은 유지한다:
/// ```
///  14    2  people uint16  구역 내 인원 수
///  16    2  dwell  uint16  평균 체류 시간 (분)
/// ```
class SentinelPacket {
  static const magic = 0x4C544E53; // 'SNTL' little-endian
  static const headerSize = 16;
  static const recordSize = 14;

  /// 거치형 레코드 = 14바이트 + people(2) + dwell(2).
  static const stationaryRecordSize = 18;
  static const crcSize = 2;
  static const supportedVersion = 1;

  /// 프레젠스 노드(IWRL6432) 프레임. 레코드는 v1 과 같은 14바이트다.
  static const presenceVersion = 2;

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
    if (size != recordSize && size != stationaryRecordSize) return null;
    final count = view.getUint16(6, Endian.little);
    return headerSize + count * size + crcSize;
  }

  /// 매직이 맞는지만 빠르게 확인 (NFC 페이로드가 프레임인지 핸드셰이크인지 구분용).
  static bool looksLikeFrame(List<int> bytes) =>
      expectedLength(bytes) != null;

  /// [now]는 ts 이상값 판정 기준 시각. 테스트에서 주입한다.
  static SentinelPacket parse(List<int> bytes, {DateTime? now}) {
    final expected = expectedLength(bytes);
    if (expected == null) {
      throw const PacketException('SNTL 프레임이 아닙니다 (매직/레코드 크기 불일치)');
    }
    if (bytes.length < expected) {
      throw PacketException(
        '프레임이 잘렸습니다 (${bytes.length}/$expected 바이트)',
      );
    }

    final data = Uint8List.fromList(bytes.sublist(0, expected));
    final view = ByteData.sublistView(data);

    final version = view.getUint8(4);
    if (version != supportedVersion && version != presenceVersion) {
      throw PacketException('지원하지 않는 프레임 버전: $version');
    }
    final size = view.getUint8(5);

    /// 프레젠스 노드는 레코드가 14바이트라 크기로는 안 갈린다 — version 으로 본다.
    final presence = version == presenceVersion;
    final stationary = presence || size == stationaryRecordSize;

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

      // 이상값 비파기 원칙: 버리지 않고 태그만 붙인다.
      final quality = <String>[
        if (derived) QualityTag.tsDerived,
        if (ts.isAfter(reference.add(const Duration(minutes: 5))))
          QualityTag.tsFuture,
        if (ts.isBefore(reference.subtract(const Duration(days: 365))))
          QualityTag.tsStale,
        if (presence) QualityTag.pmAbsent,
      ];

      readings.add(
        Reading(
          deviceId: deviceId,
          seq: view.getUint32(o, Endian.little),
          ts: ts,
          // 프레젠스 노드에는 PM 센서가 없다. pm25/pm10 은 non-null 이고 SQLite
          // 도 NOT NULL 이라 0 을 넣되, 'PM 0 = 좋음' 으로 읽히지 않게
          // pm_absent 태그를 같이 단다. 집계에서 걸러낼 근거가 이 태그다.
          pm25: presence ? 0 : view.getUint16(o + 8, Endian.little),
          pm10: presence ? 0 : view.getUint16(o + 10, Endian.little),
          flags: flags,
          quality: quality,
          battery: view.getUint8(o + 13),
          people: presence
              ? view.getUint8(o + 8)
              : stationary
              ? view.getUint16(o + 14, Endian.little)
              : null,
          // 펌웨어는 초로 보내고 모델은 분을 쓴다. 체류 시간 표시에 초 단위는
          // 의미가 없어 여기서 줄인다.
          // ponytail: occ_s(오프셋 9)는 담을 자리가 없어 버린다. 점유율을
          //           보여줄 때가 오면 Reading 에 필드를 추가할 것.
          dwellMinutes: presence
              ? view.getUint16(o + 10, Endian.little) ~/ 60
              : stationary
              ? view.getUint16(o + 16, Endian.little)
              : null,
        ),
      );
    }

    return SentinelPacket(
      deviceId: deviceId,
      readings: readings,
      stationary: stationary,
    );
  }

  /// 테스트·데모용 인코더. 실제 앱 경로에서는 쓰지 않는다.
  ///
  /// [stationary] 면 18바이트 레코드로 쓴다 — Reading 의 people/dwellMinutes 가
  /// 실린다.
  static Uint8List encode(
    String deviceId,
    List<Reading> readings, {
    bool stationary = false,
  }) {
    final size = stationary ? stationaryRecordSize : recordSize;
    final total = headerSize + readings.length * size + crcSize;
    final data = Uint8List(total);
    final view = ByteData.sublistView(data);

    view.setUint32(0, magic, Endian.little);
    view.setUint8(4, supportedVersion);
    view.setUint8(5, size);
    view.setUint16(6, readings.length, Endian.little);
    final id = ascii.encode(deviceId.padRight(8, '\x00')).sublist(0, 8);
    data.setRange(8, 16, id);

    for (var i = 0; i < readings.length; i++) {
      final r = readings[i];
      final o = headerSize + i * size;
      view.setUint32(o, r.seq, Endian.little);
      view.setUint32(o + 4, r.ts.millisecondsSinceEpoch ~/ 1000, Endian.little);
      view.setUint16(o + 8, r.pm25, Endian.little);
      view.setUint16(o + 10, r.pm10, Endian.little);
      view.setUint8(o + 12, r.flags);
      view.setUint8(o + 13, r.battery ?? 100);
      if (stationary) {
        view.setUint16(o + 14, r.people ?? 0, Endian.little);
        view.setUint16(o + 16, r.dwellMinutes ?? 0, Endian.little);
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
