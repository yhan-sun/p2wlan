part of '../p15_widget_test.dart';

typedef _Ui06bUploadAttempt = Future<SupportLogUploadResult> Function(
  String controlServer,
  String token,
);

class _Ui06bUploadApi extends ControlApi {
  _Ui06bUploadApi(this.attempts);

  final List<_Ui06bUploadAttempt> attempts;
  int calls = 0;
  final List<String> servers = [];
  final List<String> tokens = [];

  @override
  Future<SupportLogUploadResult> uploadSupportLogs({
    required String controlServer,
    required String authToken,
    required String deviceName,
    required ClientBuildInfo clientBuild,
    required DaemonBuildInfo? daemonBuild,
    required Iterable<SessionLogFile> files,
    String? mainStatusSummary,
    Iterable<String> omittedRoomProfileIds = const [],
  }) {
    calls += 1;
    servers.add(controlServer);
    tokens.add(authToken);
    return attempts[calls - 1](controlServer, authToken);
  }
}

Future<void> _ui06bWaitFor(
  WidgetTester tester,
  bool Function() condition,
) async {
  for (var i = 0; i < 100; i++) {
    if (condition()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  fail('Condition not met after polling.');
}

Future<_Stores> _ui06bSettingsStores(WidgetTester tester) async {
  final stores = (await tester.runAsync(
    () => _makeStores(
      api: _FakeDiagnosticsApi(health: false),
      authToken: 'existing-secret',
    ),
  ))!;
  addTearDown(stores.dispose);
  return stores;
}

Future<void> _pumpUi06bSettings(
  WidgetTester tester,
  _Stores stores,
  ControlApi controlApi, {
  Size size = const Size(1280, 1000),
  double textScale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    _TestApp(
      child: Theme(
        data: AppTheme.lightTheme.copyWith(platform: TargetPlatform.macOS),
        child: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: SettingsPage(
              settingsStore: stores.settingsStore,
              statusStore: stores.statusStore,
              capabilities: PlatformCapabilities.fromPlatform('macos'),
              controlApi: controlApi,
              sessionLogBundleLoader: () async => const CurrentSessionLogBundle(
                files: [
                  SessionLogFile(
                    name: 'p2wlan-client.log',
                    content: 'synthetic redacted ui06b log line',
                  ),
                ],
              ),
              onLogout: () {},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _ui06bOpenUploadDialog(WidgetTester tester) async {
  await _openCategory(tester, 'Diagnostics');
  final upload = find.byKey(const Key('settings-upload-current-session-logs'));
  await tester.ensureVisible(upload);
  await tester.pumpAndSettle();
  await tester.tap(upload);
  await tester.pumpAndSettle();
}

Future<void> _ui06bConfirmUpload(WidgetTester tester) async {
  final strings = AppStrings.fromCode('en');
  final confirm = find.text(strings.uploadLogsConfirm);
  expect(confirm, findsOneWidget);
  await tester.tap(confirm);
  await tester.pump();
}

void _registerUi06bTests() {
  for (final code in ['en', 'zh-Hans']) {
    test('support-log upload errors use safe typed localized copy ($code)', () {
      final strings = AppStrings.fromCode(code);
      const host = 'secret.example.test';
      final cases = [
        (
          const ControlApiException(
            '控制服务器 TLS 握手失败：https://secret.example.test',
            code: ControlApiErrorCode.networkTls,
          ),
          strings.loginErrorTlsBody,
        ),
        (
          const ControlApiException(
            '无法连接控制服务器：https://secret.example.test',
            code: ControlApiErrorCode.networkUnreachable,
          ),
          strings.loginErrorNetworkBody,
        ),
        (
          const ControlApiException(
            '无法解析控制服务器域名：https://secret.example.test',
            code: ControlApiErrorCode.networkDns,
          ),
          strings.loginErrorNetworkBody,
        ),
        (
          const ControlApiException(
            '日志上传超时：https://secret.example.test',
            code: ControlApiErrorCode.networkTimeout,
          ),
          strings.loginErrorTimeoutBody,
        ),
        (
          const ControlApiException(
            '控制服务器 TLS 握手失败：https://secret.example.test',
            code: ControlApiErrorCode.permissionDenied,
          ),
          strings.runtimeLogUploadForbidden,
        ),
        (
          const ControlApiException(
            '登录状态已过期',
            code: ControlApiErrorCode.authentication,
          ),
          strings.runtimeLogUploadUnauthorized,
        ),
        (
          const ControlApiException(
            '日志文件过大',
            code: ControlApiErrorCode.payloadTooLarge,
          ),
          strings.runtimeLogUploadTooLarge,
        ),
        (
          Exception('https://secret.example.test token=raw-secret'),
          strings.logsUploadFailed,
        ),
      ];
      for (final (error, expected) in cases) {
        final copy = localizeLogUploadError(strings, error);
        expect(copy, expected);
        expect(copy, isNot(contains(host)));
        expect(copy, isNot(contains('raw-secret')));
        expect(copy, isNot(contains('token=')));
      }
    });
  }

  testWidgets(
    'settings log upload shows safe TLS error, retries, and allows URL/token refresh',
    (tester) async {
      final stores = await _ui06bSettingsStores(tester);
      final api = _Ui06bUploadApi([
        (server, token) async => throw const ControlApiException(
          '控制服务器 TLS 握手失败：https://secret.example.test',
          code: ControlApiErrorCode.networkTls,
        ),
        (server, token) async => throw const ControlApiException(
          '当前账号没有权限执行该操作',
          code: ControlApiErrorCode.permissionDenied,
        ),
        (server, token) async =>
            const SupportLogUploadResult(uploadId: 'upload-123', instances: 1),
      ]);
      await _pumpUi06bSettings(tester, stores, api);
      await _ui06bOpenUploadDialog(tester);
      await _ui06bConfirmUpload(tester);
      await _ui06bWaitFor(tester, () => api.calls == 1);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      final strings = AppStrings.fromCode('en');
      expect(find.text(strings.loginErrorTlsBody), findsOneWidget);
      expect(
        find.textContaining('secret.example.test'),
        findsNothing,
        reason: 'settings notice must not leak the endpoint origin',
      );
      expect(find.text(strings.logsUploadFailed), findsOneWidget);
      expect(
        tester
            .widget<OutlinedButton>(
              find.byKey(const Key('settings-upload-current-session-logs')),
            )
            .onPressed,
        isNotNull,
      );

      await _ui06bOpenUploadDialog(tester);
      await _ui06bConfirmUpload(tester);
      await _ui06bWaitFor(tester, () => api.calls == 2);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(find.text(strings.runtimeLogUploadForbidden), findsOneWidget);
      expect(find.text(strings.loginErrorTlsBody), findsNothing);

      await _ui06bOpenUploadDialog(tester);
      await _ui06bConfirmUpload(tester);
      await _ui06bWaitFor(tester, () => api.calls == 3);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(
        find.text(strings.logsUploadedWithInstances('upload-123', 1)),
        findsOneWidget,
      );
      expect(find.text(strings.runtimeLogUploadForbidden), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'late log upload success after token/server change does not notice new identity',
    (tester) async {
      final stores = await _ui06bSettingsStores(tester);
      final completer = Completer<SupportLogUploadResult>();
      final api = _Ui06bUploadApi([(server, token) => completer.future]);
      await _pumpUi06bSettings(tester, stores, api);
      await _ui06bOpenUploadDialog(tester);
      await _ui06bConfirmUpload(tester);
      await _ui06bWaitFor(tester, () => api.calls == 1);
      await tester.runAsync(
        () => stores.settingsStore.updateSettings(
          stores.settingsStore.settings.copyWith(
            authToken: 'other-secret',
            controlServer: 'https://other.example.com',
          ),
        ),
      );
      completer.complete(
        const SupportLogUploadResult(uploadId: 'late-upload', instances: 1),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      final strings = AppStrings.fromCode('en');
      expect(find.textContaining('late-upload'), findsNothing);
      expect(
        find.text(strings.logsUploadedWithInstances('late-upload', 1)),
        findsNothing,
      );
      final upload = find.byKey(
        const Key('settings-upload-current-session-logs'),
      );
      expect(tester.widget<OutlinedButton>(upload).onPressed, isNotNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'late log upload result after same-account room switch does not affect new room',
    (tester) async {
      final stores = await _ui06bSettingsStores(tester);
      final completer = Completer<SupportLogUploadResult>();
      final api = _Ui06bUploadApi([(server, token) => completer.future]);
      await _pumpUi06bSettings(tester, stores, api);
      await _ui06bOpenUploadDialog(tester);
      await _ui06bConfirmUpload(tester);
      await _ui06bWaitFor(tester, () => api.calls == 1);
      const nextRoom = 'room-00000000000000000000000000000010';
      await tester.runAsync(
        () => stores.settingsStore.updateSettings(
          stores.settingsStore.settings.copyWith(networkId: nextRoom),
        ),
      );
      completer.complete(
        const SupportLogUploadResult(
          uploadId: 'stale-room-upload',
          instances: 1,
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      final strings = AppStrings.fromCode('en');
      expect(find.textContaining('stale-room-upload'), findsNothing);
      expect(
        find.text(strings.logsUploadedWithInstances('stale-room-upload', 1)),
        findsNothing,
      );
      expect(stores.settingsStore.settings.networkId, nextRoom);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'small 200% settings shows typed upload error without overflow or host leak',
    (tester) async {
      final stores = await _ui06bSettingsStores(tester);
      final api = _Ui06bUploadApi([
        (server, token) async => throw const ControlApiException(
          '控制服务器 TLS 握手失败：https://secret.example.test',
          code: ControlApiErrorCode.networkTls,
        ),
      ]);
      await _pumpUi06bSettings(
        tester,
        stores,
        api,
        size: const Size(700, 520),
        textScale: 2,
      );
      await _ui06bOpenUploadDialog(tester);
      await _ui06bConfirmUpload(tester);
      await _ui06bWaitFor(tester, () => api.calls == 1);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      final strings = AppStrings.fromCode('en');
      final error = find.text(strings.loginErrorTlsBody);
      expect(error, findsOneWidget);
      expect(find.textContaining('secret.example.test'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
