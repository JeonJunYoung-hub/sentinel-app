import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sentinel_app/data/air_quality.dart';
import 'package:sentinel_app/data/api_client.dart';

/// sentinel-api 가 실제로 뱉은 응답을 그대로 붙였다.
/// 서버 스키마가 바뀌면 이 테스트가 먼저 깨져야 한다 —
/// 앱 계측 화면이 통째로 이 응답 하나로 그려지기 때문이다.
///
/// 재수집:
///   curl -s $API/v1/devices/SL-A3F92C/summary | python -m json.tool
const _realSummary = '''
{
  "device": {
    "device_id": "SL-A3F92C",
    "site_id": "site-3",
    "site_name": "3공구",
    "ble_id": null,
    "label": null,
    "last_sync_at": "2026-08-04T02:30:59.349000Z",
    "last_seq": 1,
    "registered_at": "2026-08-04T02:30:59.333000Z"
  },
  "latest": {
    "ts": "2026-08-04T02:00:59Z",
    "pm25": 57,
    "pm10": 214,
    "grade": "very_bad"
  },
  "today_max_pm10": 214,
  "exceed_minutes": 1,
  "alert_level": "none",
  "hourly": [
    {
      "ts": "2026-08-04T02:00:00Z",
      "pm25_avg": 57.0,
      "pm25_max": 57,
      "pm10_avg": 214.0,
      "pm10_max": 214,
      "count": 1
    }
  ]
}
''';

void main() {
  group('서버 응답 파싱', () {
    test('실제 summary 응답을 계측 화면 값으로 읽어낸다', () async {
      late Uri requested;
      final api = ApiClient(
        baseUrl: 'https://sentinel.example',
        httpClient: MockClient((request) async {
          requested = request.url;
          return http.Response(_realSummary, 200, headers: {
            'content-type': 'application/json; charset=utf-8',
          });
        }),
      );

      final summary = await api.deviceSummary('SL-A3F92C');

      expect(requested.path, '/v1/devices/SL-A3F92C/summary');
      // 한글이 깨지면 utf8 디코딩 경로가 무너진 것이다.
      expect(summary.device.siteName, '3공구');
      expect(summary.latest!.pm10, 214);
      expect(summary.latest!.ts.isUtc, isTrue);
      expect(summary.todayMaxPm10, 214);
      expect(summary.exceedMinutes, 1);
      expect(summary.alertLevel, AirAlertLevel.none);
      expect(summary.hourly.single.pm10Avg, 214.0);
      expect(summary.hourly.single.pm25Max, 57);
    });

    test('API 키를 Authorization 헤더로 보낸다', () async {
      String? sent;
      final api = ApiClient(
        baseUrl: 'https://sentinel.example',
        tokenProvider: () async => 'secret-key',
        httpClient: MockClient((request) async {
          sent = request.headers['Authorization'];
          return http.Response(_realSummary, 200, headers: {
            'content-type': 'application/json; charset=utf-8',
          });
        }),
      );

      await api.deviceSummary('SL-A3F92C');
      expect(sent, 'Bearer secret-key');
    });

    test('키가 없으면 Authorization 을 붙이지 않는다', () async {
      var hasHeader = true;
      final api = ApiClient(
        baseUrl: 'https://sentinel.example',
        httpClient: MockClient((request) async {
          hasHeader = request.headers.containsKey('Authorization');
          return http.Response(_realSummary, 200, headers: {
            'content-type': 'application/json; charset=utf-8',
          });
        }),
      );

      await api.deviceSummary('SL-A3F92C');
      expect(hasHeader, isFalse);
    });

    test('401 의 한글 에러 메시지가 깨지지 않는다', () async {
      // FastAPI 는 charset 없이 `application/json` 만 보낸다. 그 상태에서
      // http 패키지의 `.body` 를 쓰면 latin-1 로 읽혀 한글이 깨진다.
      final api = ApiClient(
        baseUrl: 'https://sentinel.example',
        httpClient: MockClient(
          (_) async => http.Response.bytes(
            utf8.encode(jsonEncode({'detail': '유효하지 않은 토큰입니다'})),
            401,
            headers: {'content-type': 'application/json'},
          ),
        ),
      );

      expect(
        () => api.deviceSummary('SL-A3F92C'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 401)
              .having((e) => e.isOffline, 'isOffline', isFalse)
              .having((e) => e.detail, 'detail', '유효하지 않은 토큰입니다'),
        ),
      );
    });

    test('네트워크가 끊기면 isOffline 으로 구분된다', () async {
      final api = ApiClient(
        baseUrl: 'https://sentinel.example',
        httpClient: MockClient(
          (_) async => throw http.ClientException('no route to host'),
        ),
      );

      expect(
        () => api.deviceSummary('SL-A3F92C'),
        throwsA(isA<ApiException>().having((e) => e.isOffline, 'isOffline', true)),
      );
    });
  });
}
