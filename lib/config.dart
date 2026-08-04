/// 빌드 시점 설정. 코드에 서버 주소를 박지 않는다.
///
/// ```
/// flutter run --dart-define=API_BASE_URL=http://10.0.2.2:8080
/// ```
/// (안드로이드 에뮬레이터에서 호스트 PC 는 10.0.2.2 다)
class AppConfig {
  /// 비워 두면 서버를 쓰지 않고 SQLite 만으로 동작한다.
  static const apiBaseUrl = String.fromEnvironment('API_BASE_URL');

  /// 서버의 API_KEY 와 같은 값. 서버가 AUTH_DISABLED=true 면 비워도 된다.
  /// ⚠ Firebase 로그인이 붙으면 이걸 지우고 ID 토큰으로 갈아탄다.
  static const apiKey = String.fromEnvironment('API_KEY');

  /// 기기 등록 시 붙일 현장 ID.
  /// ⚠ 임시. 현장 선택 화면이 생기면 사용자가 고르게 해야 한다.
  static const defaultSiteId = String.fromEnvironment(
    'SITE_ID',
    defaultValue: 'site-3',
  );

  static bool get useApi => apiBaseUrl.isNotEmpty;
}
