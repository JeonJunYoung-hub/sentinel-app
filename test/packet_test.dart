import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sentinel_app/data/models.dart';
import 'package:sentinel_app/data/packet.dart';

void main() {
  final base = DateTime.utc(2026, 8, 3, 4);

  List<Reading> sample() => [
    Reading(
      deviceId: 'SL-A3F9',
      seq: 0,
      ts: base,
      pm25: 26,
      pm10: 68,
      battery: 91,
    ),
    Reading(
      deviceId: 'SL-A3F9',
      seq: 1,
      ts: base.add(const Duration(minutes: 1)),
      pm25: 70,
      pm10: 214,
      flags: NodeFlags.thresholdExceeded,
      battery: 91,
    ),
  ];

  test('인코딩한 프레임을 그대로 되읽는다', () {
    final bytes = SentinelPacket.encode('SL-A3F9', sample());
    final packet = SentinelPacket.parse(bytes, now: base);

    expect(packet.deviceId, 'SL-A3F9');
    expect(packet.readings.length, 2);
    expect(packet.readings[1].pm10, 214);
    expect(packet.readings[1].ts, base.add(const Duration(minutes: 1)));
    expect(packet.readings[1].flags & NodeFlags.thresholdExceeded, isNonZero);
    expect(packet.readings[0].battery, 91);
  });

  test('헤더만 보고 전체 길이를 계산한다', () {
    final bytes = SentinelPacket.encode('SL-A3F9', sample());
    expect(
      SentinelPacket.expectedLength(bytes.sublist(0, 16)),
      bytes.length,
    );
    // 헤더가 덜 왔으면 아직 알 수 없다.
    expect(SentinelPacket.expectedLength(bytes.sublist(0, 8)), isNull);
  });

  test('한 바이트만 틀어져도 CRC 에서 걸린다', () {
    final bytes = SentinelPacket.encode('SL-A3F9', sample());
    bytes[20] = bytes[20] ^ 0xFF;
    expect(
      () => SentinelPacket.parse(bytes, now: base),
      throwsA(isA<PacketException>()),
    );
  });

  test('잘린 프레임은 파싱하지 않는다', () {
    final bytes = SentinelPacket.encode('SL-A3F9', sample());
    expect(
      () => SentinelPacket.parse(bytes.sublist(0, bytes.length - 3), now: base),
      throwsA(isA<PacketException>()),
    );
  });

  test('범위를 벗어난 ts 는 버리지 않고 태그만 붙인다', () {
    final bytes = SentinelPacket.encode('SL-A3F9', [
      Reading(
        deviceId: 'SL-A3F9',
        seq: 0,
        ts: base.add(const Duration(days: 3)),
        pm25: 10,
        pm10: 20,
      ),
    ]);
    final packet = SentinelPacket.parse(bytes, now: base);

    expect(packet.readings.length, 1, reason: '폐기하면 안 된다');
    expect(packet.readings.first.quality, contains(QualityTag.tsFuture));
  });

  test('핸드셰이크 텍스트를 읽는다', () {
    final h = NodeHandshake.tryParse('SNTL1|SL-A3F92C|SL-NODE-01|3공구');
    expect(h, isNotNull);
    expect(h!.deviceId, 'SL-A3F92C');
    expect(h.bleId, 'SL-NODE-01');
    expect(h.siteName, '3공구');

    expect(NodeHandshake.tryParse('그냥 텍스트'), isNull);
  });

  // ── RTC 없는 노드의 시각 역산 ────────────────────────────
  // 실제 노드는 ts 자리에 부팅 후 경과 초(카운터)를 넣어 보낸다.
  // 역산하지 않으면 전부 1970년으로 저장돼 차트가 무의미해진다.
  group('RTC 없는 노드', () {
    final receivedAt = DateTime.utc(2026, 8, 4, 6, 21, 53);

    Uint8List counterFrame(List<int> counters) {
      final data = SentinelPacket.encode('SLBC5A69', [
        for (var i = 0; i < counters.length; i++)
          Reading(
            deviceId: 'SLBC5A69',
            seq: i,
            // 카운터를 유닉스초 자리에 그대로 넣는다 (노드가 하는 그대로).
            ts: DateTime.fromMillisecondsSinceEpoch(
              counters[i] * 1000,
              isUtc: true,
            ),
            pm25: 9,
            pm10: 13,
            flags: NodeFlags.rtcUnset,
            battery: 100,
          ),
      ]);
      return data;
    }

    test('카운터를 수신 시각 기준으로 되돌린다', () {
      // 60,120,...,480 초. 마지막(480)이 '지금'이 된다.
      final packet = SentinelPacket.parse(
        counterFrame([60, 120, 180, 240, 300, 360, 420, 480]),
        now: receivedAt,
      );

      expect(packet.readings.last.ts, receivedAt);
      expect(
        packet.readings.first.ts,
        receivedAt.subtract(const Duration(seconds: 420)),
      );
      // 간격은 1분 그대로 유지돼야 한다.
      expect(
        packet.readings[1].ts.difference(packet.readings[0].ts),
        const Duration(minutes: 1),
      );
    });

    test('1970년이 아니라 실제 날짜로 저장된다', () {
      final packet = SentinelPacket.parse(counterFrame([60, 120]), now: receivedAt);

      for (final r in packet.readings) {
        expect(r.ts.year, 2026, reason: '1970 이면 역산이 안 된 것');
      }
    });

    test('시각이 추정값임을 태그로 남긴다', () {
      final packet = SentinelPacket.parse(counterFrame([60]), now: receivedAt);

      expect(packet.readings.single.quality, contains(QualityTag.tsDerived));
      // 역산했으니 stale 태그는 붙지 않아야 한다.
      expect(
        packet.readings.single.quality,
        isNot(contains(QualityTag.tsStale)),
      );
      // 플래그는 그대로 남겨 downstream 이 추정값임을 알 수 있게 한다.
      expect(packet.readings.single.flags & NodeFlags.rtcUnset, isNot(0));
    });

    test('RTC 가 있는 노드의 시각은 건드리지 않는다', () {
      final real = DateTime.utc(2026, 8, 4, 5, 0);
      final frame = SentinelPacket.encode('SL-OK', [
        Reading(deviceId: 'SL-OK', seq: 0, ts: real, pm25: 20, pm10: 45),
      ]);

      final packet = SentinelPacket.parse(frame, now: receivedAt);

      expect(packet.readings.single.ts, real);
      expect(
        packet.readings.single.quality,
        isNot(contains(QualityTag.tsDerived)),
      );
    });
  });

  group('version 3 — 프레젠스 + 공기질 노드', () {
    /// 펌웨어 `src/frame.h` 의 sntl_encode_header/record 를 바이트 단위로 그대로
    /// 흉내낸다. 앱 인코더를 재사용하면 "앱과 펌웨어의 바이트 해석이 어긋나는
    /// 것"을 못 잡으므로 손으로 짓는다.
    Uint8List v3Frame({
      String deviceId = 'PRBA5CCE',
      int seq = 1290,
      int ts = 38688,
      int headcount = 1,
      int occS = 30,
      int dwellS = 8603,
      int flags = 0x24, // RTC_UNSET | NO_TRACKER
      int batt = 100,
      int pm25 = 16, // 0.1 µg/m³
      int pm10 = 16,
      int temp = 2380, // 0.01 °C
      int rh = 6510, // 0.01 %RH
      int voc = 1050, // 0.1 지수
    }) {
      final data = Uint8List(16 + 24 + 2);
      final view = ByteData.sublistView(data);

      view.setUint32(0, SentinelPacket.magic, Endian.little);
      view.setUint8(4, SentinelPacket.presenceVersion);
      view.setUint8(5, SentinelPacket.presenceRecordSize);
      view.setUint16(6, 1, Endian.little);
      for (var i = 0; i < deviceId.length && i < 8; i++) {
        view.setUint8(8 + i, deviceId.codeUnitAt(i));
      }

      view.setUint32(16, seq, Endian.little);
      view.setUint32(20, ts, Endian.little);
      view.setUint8(24, headcount);
      view.setUint8(25, occS);
      view.setUint16(26, dwellS, Endian.little);
      view.setUint8(28, flags);
      view.setUint8(29, batt);
      view.setUint16(30, pm25, Endian.little);
      view.setUint16(32, pm10, Endian.little);
      view.setInt16(34, temp, Endian.little);
      view.setInt16(36, rh, Endian.little);
      view.setInt16(38, voc, Endian.little);

      view.setUint16(
        40,
        SentinelPacket.crc16(data.sublist(0, 40)),
        Endian.little,
      );
      return data;
    }

    final receivedAt = DateTime.utc(2026, 8, 13, 6, 3, 10);

    test('실측 프레임을 던지지 않고 읽는다', () {
      // 회귀 방지: 예전 앱은 '지원하지 않는 프레임 버전: 3' 을 던졌고,
      // 그래서 BLE 는 붙는데 화면에 아무것도 안 떴다.
      final packet = SentinelPacket.parse(v3Frame(), now: receivedAt);

      expect(packet.deviceId, 'PRBA5CCE');
      expect(packet.stationary, isTrue);

      final r = packet.readings.single;
      expect(r.seq, 1290);
      expect(r.people, 1);
      expect(r.occSeconds, 30);
      expect(r.dwellMinutes, 143, reason: 'dwell_s 8603초 → 143분');
      expect(r.battery, 100);
      expect(r.flags & NodeFlags.noTracker, isNonZero);
    });

    test('스케일을 되돌린다 — 0.1 µg/m³, 0.01 °C, 0.1 지수', () {
      final r = SentinelPacket.parse(v3Frame(), now: receivedAt).readings.single;

      expect(r.pm25, 2, reason: '16 * 0.1 = 1.6 µg/m³ → 정수 2');
      expect(r.pm10, 2);
      expect(r.tempC, closeTo(23.80, 0.001));
      expect(r.rh, closeTo(65.10, 0.001));
      expect(r.voc, closeTo(105.0, 0.001));
      expect(r.quality, isNot(contains(QualityTag.pmAbsent)));
    });

    test('센티널은 0 이 아니라 "측정 안 됨" 이다', () {
      // 팬이 멈춘 센서의 PM 0 이 화면에 '아주 좋음' 으로 뜨면 안 된다.
      final r = SentinelPacket.parse(
        v3Frame(
          pm25: 0xFFFF,
          pm10: 0xFFFF,
          temp: 0x7FFF,
          rh: 0x7FFF,
          voc: 0x7FFF,
        ),
        now: receivedAt,
      ).readings.single;

      expect(r.quality, contains(QualityTag.pmAbsent));
      expect(r.tempC, isNull);
      expect(r.rh, isNull);
      expect(r.voc, isNull);
    });

    test('영하와 -1 을 센티널로 착각하지 않는다', () {
      // int16 에서 0xFFFF 는 -1 이다. 부호 있는 필드의 센티널이 0x7FFF 인 이유.
      final r = SentinelPacket.parse(
        v3Frame(temp: -1, rh: -250),
        now: receivedAt,
      ).readings.single;

      expect(r.tempC, closeTo(-0.01, 0.001));
      expect(r.rh, closeTo(-2.5, 0.001));
    });

    test('CRC 가 틀리면 거부한다', () {
      final bad = v3Frame();
      bad[40] ^= 0xFF;

      expect(
        () => SentinelPacket.parse(bad, now: receivedAt),
        throwsA(isA<PacketException>()),
      );
    });

    test('v1 웨어러블 프레임은 그대로 읽힌다', () {
      // v3 를 붙이면서 14바이트 경로를 깨먹지 않았는지.
      final frame = SentinelPacket.encode('SL-A3F9', [
        Reading(
          deviceId: 'SL-A3F9',
          seq: 3,
          ts: DateTime.utc(2026, 8, 13, 5),
          pm25: 26,
          pm10: 68,
          battery: 91,
        ),
      ]);
      final packet = SentinelPacket.parse(frame, now: receivedAt);

      expect(packet.stationary, isFalse);
      expect(packet.readings.single.pm25, 26);
      expect(packet.readings.single.people, isNull);
      expect(packet.readings.single.tempC, isNull);
    });
  });
}
