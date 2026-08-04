import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../data/db.dart';
import '../services/ble_service.dart';
import '../services/sync_controller.dart';
import '../services/uploader.dart';
import '../theme.dart';
import '../widgets/nfc_scan_dialog.dart';

/// 블루투스 연결·동기화 화면.
///
/// 주변 노드를 훑어 목록에서 고르면 BLE 로 바이너리 프레임을 받아
/// SQLite 에 저장하고 서버로 올린다.
///
/// ⚠ 원래 설계는 NFC 태깅으로 시작했으나, iOS 는 NFC entitlement 를
///   유료 Apple Developer Program 계정에서만 프로비저닝해 준다.
///   NFC 경로(`nfc_service.dart`, `SyncController.start`)는 그대로 살아 있고
///   `ios/Runner/Runner.entitlements` 를 연결하면 되살아난다.
class BleSetupScreen extends StatefulWidget {
  const BleSetupScreen({super.key, this.uploader});

  /// null 이면 SQLite 에만 저장하고 서버로 올리지 않는다.
  final Uploader? uploader;

  @override
  State<BleSetupScreen> createState() => _BleSetupScreenState();
}

class _BleSetupScreenState extends State<BleSetupScreen> {
  late final SyncController _controller;

  List<ScanResult>? _found;

  @override
  void initState() {
    super.initState();
    _controller = SyncController(
      db: SentinelDb.instance,
      uploader: widget.uploader,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _scan() async {
    setState(() => _found = null);
    final found = await _controller.scan();
    if (mounted) setState(() => _found = found);
  }

  /// 연결하는 동안 창을 띄운다. 끝나면(완료·실패) 스스로 닫힌다.
  Future<void> _connect(ScanResult result) async {
    final pending = _controller.connect(
      bleId: result.device.remoteId.str,
      advertisedName: result.advertisementData.advName.isNotEmpty
          ? result.advertisementData.advName
          : result.device.platformName,
    );

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => ListenableBuilder(
        listenable: _controller,
        builder: (context, _) {
          if (!_controller.isBusy) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              final navigator = Navigator.of(dialogContext);
              if (navigator.canPop()) navigator.pop();
            });
          }
          // 접속·수신 중에만 취소가 의미 있다. 저장 단계로 넘어가면
          // 받은 데이터를 버릴 이유가 없으니 버튼을 숨긴다.
          final canCancel =
              _controller.phase == SyncPhase.connecting ||
              _controller.phase == SyncPhase.downloading;

          return NfcScanDialog(
            phase: _controller.phase,
            progress: _controller.progress?.fraction,
            onCancel: canCancel ? _controller.cancelTransfer : null,
          );
        },
      ),
    );
    await pending;
  }

  @override
  Widget build(BuildContext context) {
    // D-01: 웹 빌드에서는 BLE 화면을 숨긴다.
    if (kIsWeb) {
      return Scaffold(
        appBar: AppBar(title: const Text('블루투스')),
        body: const _Notice(
          icon: Icons.desktop_access_disabled,
          title: '웹에서는 사용할 수 없습니다',
          body: '노드 연결과 데이터 수신은 앱에서만 동작합니다.',
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('블루투스')),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final horizontal = constraints.maxWidth >= 600 ? 24.0 : 16.0;
          return ListView(
            padding: EdgeInsets.fromLTRB(
              horizontal,
              8,
              horizontal,
              24 + MediaQuery.paddingOf(context).bottom,
            ),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: ListenableBuilder(
                    listenable: _controller,
                    builder: (context, _) => Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _BluetoothCard(controller: _controller),
                        const SizedBox(height: 20),
                        _ScanButton(
                          controller: _controller,
                          onScan: _scan,
                          hasResults: _found != null,
                        ),
                        const SizedBox(height: 16),
                        _Results(
                          controller: _controller,
                          found: _found,
                          onTap: _connect,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _ScanButton extends StatelessWidget {
  const _ScanButton({
    required this.controller,
    required this.onScan,
    required this.hasResults,
  });

  final SyncController controller;
  final VoidCallback onScan;
  final bool hasResults;

  @override
  Widget build(BuildContext context) {
    final scanning = controller.phase == SyncPhase.scanning;

    return FilledButton.icon(
      onPressed: controller.isBusy ? null : onScan,
      icon: scanning
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.bluetooth_searching, size: 18),
      label: Text(
        scanning
            ? '기기 찾는 중…'
            : hasResults
            ? '다시 검색'
            : '기기 검색',
      ),
    );
  }
}

class _Results extends StatelessWidget {
  const _Results({
    required this.controller,
    required this.found,
    required this.onTap,
  });

  final SyncController controller;
  final List<ScanResult>? found;
  final void Function(ScanResult) onTap;

  @override
  Widget build(BuildContext context) {
    if (controller.phase == SyncPhase.failed) {
      return _Notice(
        icon: Icons.error_outline,
        title: '연결 실패',
        body: controller.error ?? '알 수 없는 오류',
      );
    }

    if (controller.phase == SyncPhase.done) {
      final result = controller.result;
      final upload = controller.uploadOutcome;
      return _Notice(
        icon: Icons.check_circle_outline,
        title: '동기화 완료',
        body:
            '${controller.deviceId ?? ''} · '
            '신규 ${result?.inserted ?? 0}건 / 중복 ${result?.duplicated ?? 0}건'
            '${_uploadLabel(upload)}',
      );
    }

    final results = found;
    if (results == null) {
      return const _Notice(
        icon: Icons.bluetooth,
        title: '기기를 검색하세요',
        body: '노드 전원을 켜고 가까이 둔 뒤 위 버튼을 누르세요.\n'
            '주변 블루투스 기기가 모두 나오고, 센티널 노드에는 표시가 붙습니다.',
      );
    }
    if (results.isEmpty) {
      return const _Notice(
        icon: Icons.sensors_off,
        title: '기기를 찾지 못했습니다',
        body: '블루투스가 켜져 있는지, 노드 전원이 들어와 있는지 확인하세요.',
      );
    }

    final nodes = results.where(BleService.isNode).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: 8),
          child: Text(
            nodes > 0
                ? '${results.length}개 발견 · 센티널 노드 $nodes개'
                : '${results.length}개 발견 · 센티널 노드 없음',
            style: const TextStyle(
              fontSize: 12,
              color: SentinelColors.textSecondary,
            ),
          ),
        ),
        for (final result in results)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _NodeTile(result: result, onTap: () => onTap(result)),
          ),
      ],
    );
  }
}

/// 업로드는 실패해도 저장은 이미 끝나 있으므로 실패로 표시하지 않는다.
String _uploadLabel(UploadOutcome? outcome) {
  if (outcome == null) return '';
  if (outcome.isComplete) return '\n서버 업로드 완료';
  return '\n서버 업로드 대기 ${outcome.remaining}건 — 나중에 다시 시도합니다';
}

class _NodeTile extends StatelessWidget {
  const _NodeTile({required this.result, required this.onTap});

  final ScanResult result;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isNode = BleService.isNode(result);
    final advertised = result.advertisementData.advName.isNotEmpty
        ? result.advertisementData.advName
        : result.device.platformName;
    final name = advertised.isNotEmpty ? advertised : '이름 없음';

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          decoration: cardDecoration(),
          child: Row(
            children: [
              Icon(
                isNode ? Icons.sensors : Icons.bluetooth,
                size: 20,
                color: isNode
                    ? SentinelColors.pm25
                    : SentinelColors.textMuted,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            name,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: advertised.isEmpty
                                  ? SentinelColors.textMuted
                                  : SentinelColors.textPrimary,
                            ),
                          ),
                        ),
                        if (isNode) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: SentinelColors.okBg,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: const Text(
                              '노드',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: SentinelColors.okFg,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      // rssi 0 은 이미 연결돼 있어 스캔에 안 잡힌 기기다.
                      result.rssi == 0
                          ? '연결됨 · ${result.device.remoteId.str}'
                          : '${result.rssi} dBm · ${result.device.remoteId.str}',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        color: SentinelColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(
                Icons.chevron_right,
                size: 20,
                color: SentinelColors.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BluetoothCard extends StatelessWidget {
  const _BluetoothCard({required this.controller});

  final SyncController controller;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<BluetoothAdapterState>(
      stream: controller.ble.adapterState,
      builder: (context, snapshot) {
        final state = snapshot.data ?? BluetoothAdapterState.unknown;
        final isOn = state == BluetoothAdapterState.on;
        final canTurnOn = BleService.canTurnOn;
        final needsAction =
            state == BluetoothAdapterState.off ||
            state == BluetoothAdapterState.unauthorized;

        return _StatusTile(
          icon: isOn ? Icons.bluetooth : Icons.bluetooth_disabled,
          title: '블루투스',
          subtitle: switch (state) {
            BluetoothAdapterState.on => '켜짐 — 노드에서 데이터를 받을 수 있습니다',
            BluetoothAdapterState.off when canTurnOn =>
              '꺼짐 — 켜야 데이터를 받을 수 있습니다',
            // iOS·macOS 는 앱이 라디오를 못 켠다. 설정으로 보낼 수밖에 없다.
            BluetoothAdapterState.off => '꺼짐 — 설정에서 켜야 합니다',
            BluetoothAdapterState.unauthorized => '권한이 거부되었습니다',
            BluetoothAdapterState.unavailable => '이 기기는 블루투스를 지원하지 않습니다',
            _ => '상태 확인 중…',
          },
          ok: isOn,
          action: (isOn || !needsAction)
              ? null
              : TextButton(
                  onPressed: () async {
                    if (canTurnOn) {
                      await controller.ble.turnOn();
                      return;
                    }
                    // 열리지 않으면 조용히 넘어가지 말고 이유를 알려준다.
                    final opened = await controller.ble.openBluetoothSettings();
                    if (!opened && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('설정을 열지 못했습니다. 직접 켜주세요.'),
                        ),
                      );
                    }
                  },
                  child: Text(canTurnOn ? '켜기' : '설정 열기'),
                ),
        );
      },
    );
  }
}

class _StatusTile extends StatelessWidget {
  const _StatusTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.ok,
    this.action,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool ok;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      decoration: cardDecoration(),
      child: Row(
        children: [
          Icon(
            icon,
            size: 20,
            color: ok ? SentinelColors.pm25 : SentinelColors.textMuted,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 12,
                    color: SentinelColors.textSecondary,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
          ?action,
        ],
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({
    required this.icon,
    required this.title,
    required this.body,
  });

  final IconData icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
      child: Column(
        children: [
          Icon(icon, size: 40, color: SentinelColors.textMuted),
          const SizedBox(height: 14),
          Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Text(
            body,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: SentinelColors.textSecondary,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}
