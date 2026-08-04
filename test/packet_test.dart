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

}
