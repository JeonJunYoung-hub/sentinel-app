import 'package:flutter/material.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'config.dart';
import 'data/api_client.dart';
import 'data/db.dart';
import 'data/reading_repository.dart';
import 'screens/home_shell.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 일간 리포트가 요일('E')을 찍는다. 이걸 안 하면 DateFormat 이 던진다.
  await initializeDateFormatting('ko');

  final db = await SentinelDb.open();

  // API_BASE_URL 을 주지 않으면 서버 없이 SQLite 만으로 동작한다.
  final api = AppConfig.useApi
      ? ApiClient(
          baseUrl: AppConfig.apiBaseUrl,
          tokenProvider: AppConfig.apiKey.isEmpty
              ? null
              : () async => AppConfig.apiKey,
        )
      : null;
  final repository = ReadingRepository(db, api: api);

  // 설계 검토용 예시 데이터. 서버를 붙였거나 실제 데이터가 있으면 넣지 않는다.
  if (api == null) {
    await repository.seedSampleDataIfEmpty();
  }

  // 거치형은 서버를 붙였을 때도 넣는다 — 펌웨어가 아직 없어서 화면 아래
  // 구역을 볼 방법이 이것뿐이다. 업로드는 안 되고, 진짜 거치형이 한 대라도
  // 붙어 있으면 넣지 않는다.
  await repository.seedStationaryDemoIfNone();

  runApp(SentinelApp(repository: repository, api: api));
}

class SentinelApp extends StatelessWidget {
  const SentinelApp({
    super.key,
    required this.repository,
    this.api,
  });

  final ReadingRepository repository;
  final ApiClient? api;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Sentinel Labs',
      debugShowCheckedModeBanner: false,
      theme: buildSentinelTheme(),
      home: HomeShell(repository: repository, api: api),
    );
  }
}
