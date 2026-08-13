/// 노드 펌웨어가 레코드에 실어 보내는 상태 비트.
/// 서버(app/models.py)의 flags 비트 정의와 값이 일치해야 한다.
class NodeFlags {
  static const sensorFault = 0x01;
  static const lowBattery = 0x02;

  /// RTC 미탑재/리셋으로 타임스탬프를 신뢰할 수 없음.
  static const rtcUnset = 0x04;
  static const calibrating = 0x08;

  /// 노드가 자체 판단한 임계치 초과.
  static const thresholdExceeded = 0x10;

  /// 프레젠스 노드에서 트래커가 돌지 않았다.
  ///
  /// ⚠ 이 비트가 서면 `people` 은 **인원 수가 아니라 하한선**이다 — 디바이스쪽
  /// presence 구역이 "뭔가 움직인다"만 알려주므로 0 아니면 1이 된다.
  /// 여러 노드의 people 을 사람 수로 더하면 안 된다.
  static const noTracker = 0x20;

  /// SEN5x 무응답, 또는 상태 레지스터가 팬/레이저 고장을 알림.
  /// 레이더의 [sensorFault] 와 분리돼 있다 — 한 노드에 센서가 둘이고 따로 죽는다.
  static const aqFault = 0x40;

  static List<String> describe(int flags) => [
    if (flags & sensorFault != 0) 'sensor_fault',
    if (flags & lowBattery != 0) 'low_battery',
    if (flags & rtcUnset != 0) 'rtc_unset',
    if (flags & calibrating != 0) 'calibrating',
    if (flags & thresholdExceeded != 0) 'threshold_exceeded',
    if (flags & noTracker != 0) 'no_tracker',
    if (flags & aqFault != 0) 'aq_fault',
  ];
}

/// 앱이 부여하는 품질 태그.
///
/// 이상값 비파기 원칙(설계 결정): 범위를 벗어난 데이터도 버리지 않고
/// 태그만 붙여 저장한다. 안전관리 데이터는 법적 증빙이 될 수 있다.
class QualityTag {
  static const tsFuture = 'ts_future';
  static const tsStale = 'ts_stale';

  /// RTC 없는 노드의 카운터를 수신 시각 기준으로 역산한 값.
  /// 측정값 자체는 정확하지만 시각은 추정이다.
  static const tsDerived = 'ts_derived';

  /// PM 센서가 없는 노드(프레젠스 전용)라 pm25/pm10 이 측정값이 아니다.
  /// 스키마상 0 이 들어가 있을 뿐이니 공기질 집계·등급 판정에서 제외해야 한다.
  static const pmAbsent = 'pm_absent';
}

class Reading {
  const Reading({
    required this.deviceId,
    required this.seq,
    required this.ts,
    required this.pm25,
    required this.pm10,
    this.flags = 0,
    this.quality = const [],
    this.battery,
    this.people,
    this.occSeconds,
    this.dwellMinutes,
    this.tempC,
    this.rh,
    this.voc,
  });

  final String deviceId;
  final int seq;

  /// 측정 시각 (UTC).
  final DateTime ts;
  final int pm25;
  final int pm10;
  final int flags;
  final List<String> quality;
  final int? battery;

  /// 거치형 기기만 채운다 — 구역 안 인원 수 (mmWave 레이더).
  /// 웨어러블 노드는 레이더가 없어 null 이다.
  final int? people;

  /// 거치형 기기만 채운다 — 그 구역 평균 체류 시간 (분).
  final int? dwellMinutes;

  /// 거치형 기기만 채운다 — 그 창(기본 30초) 중 점유였던 초.
  /// 재실 '여부'가 아니라 '비율'을 볼 때 쓴다.
  final int? occSeconds;

  /// SEN5x 가 달린 노드만 채운다. null 은 "센서가 그 값을 안 줬다" 이고
  /// 0 과 다르다 — SEN50 에는 온습도 센서가 아예 없다.
  final double? tempC;
  final double? rh;

  /// VOC 지수 (SEN54/55만). 절대 농도가 아니라 100 기준 상대 지수다.
  final double? voc;

  /// 재실 정보를 실어 보내는 레코드인지. 거치형 기기 판정에 쓴다.
  bool get hasOccupancy => people != null || dwellMinutes != null;

  Map<String, Object?> toRow() => {
    'device_id': deviceId,
    'seq': seq,
    'ts': ts.millisecondsSinceEpoch ~/ 1000,
    'pm25': pm25,
    'pm10': pm10,
    'flags': flags,
    'quality': quality.join(','),
    'battery': battery,
    'people': people,
    'occ_s': occSeconds,
    'dwell_minutes': dwellMinutes,
    'temp_c': tempC,
    'rh': rh,
    'voc': voc,
  };

  static Reading fromRow(Map<String, Object?> row) => Reading(
    deviceId: row['device_id']! as String,
    seq: row['seq']! as int,
    ts: DateTime.fromMillisecondsSinceEpoch(
      (row['ts']! as int) * 1000,
      isUtc: true,
    ),
    pm25: row['pm25']! as int,
    pm10: row['pm10']! as int,
    flags: (row['flags'] as int?) ?? 0,
    quality: ((row['quality'] as String?) ?? '')
        .split(',')
        .where((e) => e.isNotEmpty)
        .toList(),
    battery: row['battery'] as int?,
    people: row['people'] as int?,
    occSeconds: row['occ_s'] as int?,
    dwellMinutes: row['dwell_minutes'] as int?,
    tempC: (row['temp_c'] as num?)?.toDouble(),
    rh: (row['rh'] as num?)?.toDouble(),
    voc: (row['voc'] as num?)?.toDouble(),
  );
}

class DeviceInfo {
  const DeviceInfo({
    required this.deviceId,
    this.siteName,
    this.bleId,
    this.lastSyncAt,
    this.stationary = false,
  });

  final String deviceId;

  /// 소속 공구 (예: '3공구').
  final String? siteName;

  /// BLE 스캔에 사용할 광고 이름 또는 remoteId.
  final String? bleId;
  final DateTime? lastSyncAt;

  /// 거치형(고정 설치) 기기인지. false 면 작업자가 착용하는 웨어러블이다.
  /// 동기화할 때 프레임이 재실 정보를 싣고 있으면 자동으로 켜진다.
  final bool stationary;

  DeviceInfo copyWith({bool? stationary}) => DeviceInfo(
    deviceId: deviceId,
    siteName: siteName,
    bleId: bleId,
    lastSyncAt: lastSyncAt,
    stationary: stationary ?? this.stationary,
  );

  Map<String, Object?> toRow() => {
    'device_id': deviceId,
    'site_name': siteName,
    'ble_id': bleId,
    'last_sync_at': lastSyncAt == null
        ? null
        : lastSyncAt!.millisecondsSinceEpoch ~/ 1000,
    'stationary': stationary ? 1 : 0,
  };

  static DeviceInfo fromRow(Map<String, Object?> row) => DeviceInfo(
    deviceId: row['device_id']! as String,
    siteName: row['site_name'] as String?,
    bleId: row['ble_id'] as String?,
    lastSyncAt: row['last_sync_at'] == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(
            (row['last_sync_at']! as int) * 1000,
            isUtc: true,
          ),
    stationary: ((row['stationary'] as int?) ?? 0) != 0,
  );
}
