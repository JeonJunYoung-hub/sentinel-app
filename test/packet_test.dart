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

  group('version 2 — 프레젠스 노드 (IWRL6432)', () {
    /// 펌웨어 `src/frame.c` 의 sntl_encode_header/record 를 바이트 단위로 그대로
    /// 흉내낸다. encode() 는 v1 만 쓰므로 여기서 손으로 짓는다 — 이 테스트가
    /// 잡아야 하는 게 정확히 "앱과 펌웨어의 바이트 해석이 어긋나는 것"이라
    /// 앱 인코더를 재사용하면 의미가 없다.
    Uint8List v2Frame({
      String deviceId = 'PRBA5CCE',
      int seq = 1290,
      int ts = 38688,
      int headcount = 1,
      int occS = 30,
      int dwellS = 8603,
      int flags = 0x24, // RTC_UNSET | NO_TRACKER
      int batt = 100,
    }) {
      final data = Uint8List(16 + 14 + 2);
      final view = ByteData.sublistView(data);

      view.setUint32(0, SentinelPacket.magic, Endian.little);
      view.setUint8(4, SentinelPacket.presenceVersion);
      view.setUint8(5, SentinelPacket.recordSize);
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

      view.setUint16(30, SentinelPacket.crc16(data.sublist(0, 30)),
          Endian.little);
      return data;
    }

    final receivedAt = DateTime.utc(2026, 8, 13, 6, 3, 10);

    test('v2 프레임을 던지지 않고 읽는다', () {
      // 회귀 방지: 예전 앱은 여기서 '지원하지 않는 프레임 버전: 2' 를 던졌고,
      // 그래서 BLE 는 붙는데 화면에 아무것도 안 떴다.
      final packet = SentinelPacket.parse(v2Frame(), now: receivedAt);

      expect(packet.deviceId, 'PRBA5CCE');
      expect(packet.stationary, isTrue);

      final r = packet.readings.single;
      expect(r.seq, 1290);
      expect(r.people, 1, reason: 'headcount 는 오프셋 8의 uint8');
      expect(r.dwellMinutes, 143, reason: 'dwell_s 8603초 → 143분');
      expect(r.battery, 100);
      expect(r.flags & NodeFlags.noTracker, isNonZero);
      expect(r.hasOccupancy, isTrue);
    });

    test('PM 은 측정값이 아니라 pm_absent 로 표시된다', () {
      final r = SentinelPacket.parse(v2Frame(), now: receivedAt).readings.single;

      expect(r.pm25, 0);
      expect(r.pm10, 0);
      expect(r.quality, contains(QualityTag.pmAbsent));
    });

    test('v1 과 겹치는 필드는 같은 자리에서 읽힌다', () {
      // 8~11 네 바이트만 다르다는 전제가 깨지면 여기서 걸린다.
      final r = SentinelPacket.parse(
        v2Frame(seq: 7, ts: 100, flags: 0, batt: 42),
        now: receivedAt,
      ).readings.single;

      expect(r.seq, 7);
      expect(r.battery, 42);
      expect(r.ts, DateTime.fromMillisecondsSinceEpoch(100 * 1000, isUtc: true),
          reason: 'RTC_UNSET 가 없으면 ts 를 그대로 쓴다');
      expect(r.quality, isNot(contains(QualityTag.tsDerived)));
    });

    test('CRC 가 틀리면 여전히 거부한다', () {
      final bad = v2Frame();
      bad[30] ^= 0xFF;

      expect(() => SentinelPacket.parse(bad, now: receivedAt),
          throwsA(isA<PacketException>()));
    });

    test('모르는 버전은 계속 거부한다', () {
      final future = v2Frame();
      future[4] = 3;
      // CRC 를 다시 맞춰 줘야 버전 검사까지 도달한다.
      ByteData.sublistView(future).setUint16(
          30, SentinelPacket.crc16(future.sublist(0, 30)), Endian.little);

      expect(() => SentinelPacket.parse(future, now: receivedAt),
          throwsA(isA<PacketException>()));
    });
  });
}
