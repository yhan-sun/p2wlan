import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/app_tokens.dart';
import 'package:p2wlan_flutter_client/core/api/control_api.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/auth/login_page.dart';

class _UiStores {
  _UiStores(this.dir, this.settings, this.status);
  final Directory dir;
  final SettingsStore settings;
  final StatusStore status;
  void dispose() {
    status.dispose();
    settings.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

Future<_UiStores> _makeStores() async {
  final dir = await Directory.systemTemp.createTemp('p2wlan_ui_b_');
  final settings = SettingsStore(
    settingsFile: File('${dir.path}/settings.json'),
    tokenRepository: InMemorySecureTokenRepository(),
  );
  await settings.load();
  final diagnosticsApi = _OfflineDiagnostics();
  final status = StatusStore(
    settingsStore: settings,
    diagnosticsApi: diagnosticsApi,
    daemonController: _FakeDaemonController(diagnosticsApi),
    enableEventPolling: false,
  );
  return _UiStores(dir, settings, status);
}

class _OfflineDiagnostics extends DiagnosticsApi {
  @override
  void close() {}
  @override
  Future<bool> fetchHealth(String url) async => false;
  @override
  Future<DiagnosticsSnapshot> fetchStatus(String url) =>
      throw const DiagnosticsApiException('offline');
}

class _FakeDaemonController extends DaemonController {
  _FakeDaemonController(DiagnosticsApi api) : super(diagnosticsApi: api);
  @override
  Future<DaemonCommandResult> start(
    AppSettings settings, {
    int? vpnSettingsRevision,
  }) async {
    return const DaemonCommandResult(ok: true, message: 'fake start');
  }

  @override
  Future<DaemonCommandResult> stop(String diagnosticsUrl) async {
    return const DaemonCommandResult(
      ok: true,
      message: 'fake stop',
      graceful: true,
    );
  }
}

class _ScriptedAuthApi extends ControlApi {
  _ScriptedAuthApi(List<Object?> outcomes) : _outcomes = List.of(outcomes);
  final List<Object?> _outcomes;
  int calls = 0;

  @override
  Future<AuthSession> authenticate({
    required AuthMode mode,
    required String controlServer,
    required String email,
    required String password,
  }) async {
    calls += 1;
    final outcome = _outcomes.isNotEmpty
        ? _outcomes.removeAt(0)
        : AuthSession(token: 'token-$calls', controlServer: controlServer);
    if (outcome is AuthSession) return outcome;
    if (outcome is Object) throw outcome;
    return AuthSession(token: 'token-$calls', controlServer: controlServer);
  }
}

void _assertTargetContext(
  WidgetTester tester,
  TargetPlatform target, {
  required bool dark,
}) {
  expect(defaultTargetPlatform, target);
  final context = tester.element(find.byType(LoginPage));
  final theme = Theme.of(context);
  final page = tester.widget<LoginPage>(find.byType(LoginPage));
  expect(theme.platform, target);
  expect(theme.brightness, dark ? Brightness.dark : Brightness.light);
  expect(
    AppTokens.isDesktopPlatform(theme.platform),
    target == TargetPlatform.macOS ||
        target == TargetPlatform.windows ||
        target == TargetPlatform.linux,
  );
  expect(page.capabilities, isNotNull);
  expect(page.capabilities!.platform, target.name.toLowerCase());
  final buttonMin = theme.filledButtonTheme.style!.minimumSize!.resolve({});
  expect(
    buttonMin!.height,
    AppTokens.isDesktopPlatform(target)
        ? AppTokens.desktopControlHeight
        : AppTokens.minTouchTarget,
  );
}

Future<void> _pumpLogin(
  WidgetTester tester,
  _UiStores stores, {
  required TargetPlatform target,
  required String language,
  required bool dark,
  Size size = const Size(390, 844),
  double textScale = 1,
  double bottomInset = 0,
  ControlApi? controlApi,
  VoidCallback? onAuthenticated,
  Key? appKey,
  bool savedServer = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.view.viewInsets = bottomInset == 0
      ? FakeViewPadding.zero
      : FakeViewPadding(bottom: bottomInset);
  addTearDown(tester.view.reset);
  if (savedServer) {
    await tester.runAsync(
      () => stores.settings.updateSettings(
        stores.settings.settings.copyWith(
          controlServer: 'https://control.example.com',
        ),
      ),
    );
  } else {
    await tester.runAsync(
      () => stores.settings.updateSettings(
        stores.settings.settings.copyWith(controlServer: ''),
      ),
    );
  }
  await tester.pumpWidget(
    MaterialApp(
      key: appKey,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: AppStringsScope(
            strings: AppStrings.fromCode(language),
            child: LoginPage(
              settingsStore: stores.settings,
              statusStore: stores.status,
              capabilities: PlatformCapabilities.fromPlatform(
                target.name.toLowerCase(),
              ),
              controlApi: controlApi,
              onAuthenticated: onAuthenticated ?? () {},
              themeMode: dark ? AppThemeMode.dark : AppThemeMode.light,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _buttonFor(String label) => find.ancestor(
  of: find.text(label),
  matching: find.byWidgetPredicate((widget) => widget is ButtonStyleButton),
);

Future<void> _waitForCalls(
  WidgetTester tester,
  _ScriptedAuthApi api,
  int n,
) async {
  await _waitFor(tester, () => api.calls >= n);
  expect(api.calls, n, reason: 'scripted auth call count');
}

Future<void> _waitFor(WidgetTester tester, bool Function() condition) async {
  for (var i = 0; i < 150; i++) {
    if (condition()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(condition(), isTrue, reason: 'condition not met after polling');
}

void _assertVisibleAboveKeyboard(
  WidgetTester tester,
  Finder finder, {
  required double keyboardTop,
}) {
  final rect = tester.getRect(finder);
  expect(rect.top, greaterThanOrEqualTo(-0.5), reason: '$finder off top');
  expect(
    rect.bottom,
    lessThanOrEqualTo(keyboardTop + 0.5),
    reason: '$finder hidden below keyboard ($rect > $keyboardTop)',
  );
}

void main() {
  group('target, capabilities and theme alignment', () {
    for (final target in [
      TargetPlatform.macOS,
      TargetPlatform.android,
      TargetPlatform.iOS,
    ]) {
      testWidgets(
        '${target.name} login target keeps capabilities and theme synchronized',
        (tester) async {
          final stores = (await tester.runAsync(_makeStores))!;
          addTearDown(stores.dispose);
          await _pumpLogin(
            tester,
            stores,
            target: target,
            language: 'en',
            dark: false,
          );
          _assertTargetContext(tester, target, dark: false);
          final strings = AppStrings.fromCode('en');
          final desktopCopy = PlatformCapabilities.fromPlatform(
            target.name.toLowerCase(),
          ).canActAsLocalVpnNode;
          expect(
            find.text(
              desktopCopy
                  ? strings.loginSubtitleDesktop
                  : strings.loginSubtitleMobile,
            ),
            findsOneWidget,
          );
          final theme = Theme.of(tester.element(find.byType(LoginPage)));
          expect(
            theme.scaffoldBackgroundColor,
            AppTokens.isDesktopPlatform(target)
                ? AppTokens.colorDesktopCanvas
                : AppTokens.colorBg,
          );
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant.only(target),
      );
    }
  });

  group('mobile hit targets', () {
    for (final target in [TargetPlatform.android, TargetPlatform.iOS]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets(
          '${target.name} login controls expose real >=48dp hit regions at ${scale}x dark',
          (tester) async {
            final stores = (await tester.runAsync(_makeStores))!;
            addTearDown(stores.dispose);
            final api = _ScriptedAuthApi(const []);
            await _pumpLogin(
              tester,
              stores,
              target: target,
              language: 'en',
              dark: true,
              textScale: scale,
              controlApi: api,
            );
            _assertTargetContext(tester, target, dark: true);
            final handles = <String, Finder>{
              'server': find.byKey(const ValueKey('login-server')),
              'identifier': find.byKey(const ValueKey('login-identifier')),
              'password': find.byKey(const ValueKey('login-password')),
              'language': find.byKey(const ValueKey('login-language-select')),
              'theme': find.byKey(const ValueKey('login-theme-toggle')),
              'show-password': find.byTooltip('Show password'),
              'submit': _buttonFor('Sign in'),
              'mode': _buttonFor("Don't have an account? Create one"),
            };
            for (final entry in handles.entries) {
              final finder = entry.value;
              await tester.ensureVisible(finder);
              await tester.pumpAndSettle();
              expect(finder, findsOneWidget, reason: entry.key);
              final rect = tester.getRect(finder);
              expect(rect.left, greaterThanOrEqualTo(-0.5), reason: entry.key);
              expect(rect.right, lessThanOrEqualTo(390.5), reason: entry.key);
              expect(
                rect.height,
                greaterThanOrEqualTo(48),
                reason: '${entry.key} height at ${target.name} ${scale}x',
              );
              if (entry.key == 'theme' || entry.key == 'show-password') {
                expect(rect.width, greaterThanOrEqualTo(48), reason: entry.key);
              }
              expect(
                tester.hitTestOnBinding(rect.center),
                isNotNull,
                reason: entry.key,
              );
            }
            // Real edge taps within the visible target rectangles must actuate.
            final themeRect = tester.getRect(
              find.byKey(const ValueKey('login-theme-toggle')),
            );
            await tester.tapAt(
              Offset(themeRect.center.dx, themeRect.bottom - 4),
            );
            await tester.pumpAndSettle();
            expect(find.byIcon(Icons.dark_mode_outlined), findsOneWidget);
            expect(find.byTooltip('Switch appearance theme'), findsOneWidget);
            final passwordFinder = find.byKey(const ValueKey('login-password'));
            await tester.ensureVisible(passwordFinder);
            await tester.pumpAndSettle();
            await tester.tap(passwordFinder);
            await tester.enterText(passwordFinder, 'secret123');
            await tester.tap(find.byTooltip('Show password'));
            await tester.pumpAndSettle();
            expect(
              tester.widget<TextField>(passwordFinder).obscureText,
              isFalse,
            );
            expect(tester.takeException(), isNull);
          },
          variant: TargetPlatformVariant.only(target),
        );
      }
    }
  });

  group('keyboard occlusion, focus return and error recovery', () {
    for (final target in [TargetPlatform.android, TargetPlatform.iOS]) {
      testWidgets(
        '${target.name} keyboard inset keeps focused field and credential retry visible at 200%',
        (tester) async {
          final stores = (await tester.runAsync(_makeStores))!;
          addTearDown(stores.dispose);
          final api = _ScriptedAuthApi([
            const ControlApiException(
              'fixture rejection',
              code: ControlApiErrorCode.authentication,
            ),
            const AuthSession(
              token: 'retry-token',
              controlServer: 'https://control.example.com',
            ),
          ]);
          var authenticated = 0;
          await _pumpLogin(
            tester,
            stores,
            target: target,
            language: 'en',
            dark: true,
            textScale: 2,
            controlApi: api,
            onAuthenticated: () => authenticated++,
          );
          final identifier = find.byKey(const ValueKey('login-identifier'));
          final passwordFinder = find.byKey(const ValueKey('login-password'));
          await tester.ensureVisible(identifier);
          await tester.pumpAndSettle();
          await tester.enterText(identifier, 'demo@example.com');
          await tester.ensureVisible(passwordFinder);
          await tester.pumpAndSettle();
          await tester.enterText(passwordFinder, 'wrong-pass');
          final password = tester.widget<TextField>(passwordFinder);
          password.focusNode!.requestFocus();
          await tester.pump();
          // Keyboard appears while password has focus: the page must not lose focus.
          tester.view.viewInsets = const FakeViewPadding(bottom: 300);
          await tester.pumpAndSettle();
          expect(
            password.focusNode!.hasFocus,
            isTrue,
            reason: 'keyboard must not drop password focus',
          );
          await tester.testTextInput.receiveAction(TextInputAction.done);
          await _waitForCalls(tester, api, 1);
          await tester.pumpAndSettle();
          expect(find.text('Incorrect email or password.'), findsOneWidget);
          final banner = find.byKey(const Key('login-error-banner'));
          expect(banner, findsOneWidget);
          _assertVisibleAboveKeyboard(tester, banner, keyboardTop: 844 - 300);
          _assertVisibleAboveKeyboard(
            tester,
            passwordFinder,
            keyboardTop: 844 - 300,
          );
          expect(password.focusNode!.hasFocus, isTrue);
          expect(
            password.controller!.selection,
            const TextSelection(baseOffset: 0, extentOffset: 10),
          );
          final liveRegion = find.ancestor(
            of: banner,
            matching: find.byType(Semantics),
          );
          expect(
            liveRegion.evaluate().any(
              (element) =>
                  (element.widget as Semantics).properties.liveRegion == true,
            ),
            isTrue,
            reason: 'error banner must be a live region',
          );
          await tester.enterText(passwordFinder, 'new-password');
          await tester.pumpAndSettle();
          expect(find.text('Incorrect email or password.'), findsNothing);
          password.focusNode!.requestFocus();
          await tester.pump();
          await tester.testTextInput.receiveAction(TextInputAction.done);
          await _waitForCalls(tester, api, 2);
          await _waitFor(tester, () => authenticated == 1);
          await tester.pump();
          expect(authenticated, 1);
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant.only(target),
      );
    }

    for (final target in [
      TargetPlatform.macOS,
      TargetPlatform.android,
      TargetPlatform.iOS,
    ]) {
      testWidgets(
        '${target.name} validation, network rejection and retry preserve focus and recover',
        (tester) async {
          final stores = (await tester.runAsync(_makeStores))!;
          addTearDown(stores.dispose);
          final api = _ScriptedAuthApi([
            const ControlApiException('无法连接控制服务器：无法连接'),
            const AuthSession(
              token: 'ok-token',
              controlServer: 'https://control.example.com',
            ),
          ]);
          var authenticated = 0;
          await _pumpLogin(
            tester,
            stores,
            target: target,
            language: 'zh-Hans',
            dark: false,
            size: target == TargetPlatform.macOS
                ? const Size(680, 500)
                : const Size(390, 844),
            textScale: 2,
            controlApi: api,
            onAuthenticated: () => authenticated++,
            savedServer: false,
          );
          // Empty submit focuses the first invalid field (server).
          final submit = _buttonFor('登录');
          await tester.ensureVisible(submit);
          await tester.pumpAndSettle();
          await tester.tap(submit);
          await tester.pumpAndSettle();
          final serverField = tester.widget<TextField>(
            find.byKey(const ValueKey('login-server')),
          );
          expect(serverField.focusNode!.hasFocus, isTrue);
          expect(api.calls, 0);
          await tester.enterText(
            find.byKey(const ValueKey('login-server')),
            'https://control.example.com',
          );
          await tester.enterText(
            find.byKey(const ValueKey('login-identifier')),
            'demo@example.com',
          );
          final passwordFinder = find.byKey(const ValueKey('login-password'));
          await tester.ensureVisible(passwordFinder);
          await tester.pumpAndSettle();
          await tester.enterText(passwordFinder, 'secret123');
          final password = tester.widget<TextField>(passwordFinder);
          password.focusNode!.requestFocus();
          await tester.pump();
          await tester.testTextInput.receiveAction(TextInputAction.done);
          await _waitForCalls(tester, api, 1);
          await tester.pumpAndSettle();
          expect(find.text('无法连接控制服务器'), findsOneWidget);
          expect(
            password.focusNode!.hasFocus,
            isTrue,
            reason: 'network failure restores password focus for retry',
          );
          await tester.enterText(passwordFinder, 'new-password');
          await tester.pumpAndSettle();
          expect(find.text('无法连接控制服务器'), findsNothing);
          password.focusNode!.requestFocus();
          await tester.pump();
          await tester.testTextInput.receiveAction(TextInputAction.done);
          await _waitForCalls(tester, api, 2);
          await _waitFor(tester, () => authenticated == 1);
          await tester.pump();
          expect(authenticated, 1);
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant.only(target),
      );
    }
  });

  group('scaling and narrow window', () {
    testWidgets(
      'macOS minimum window 680x500 and larger sizes preserve draft and focus at 200%',
      (tester) async {
        final stores = (await tester.runAsync(_makeStores))!;
        addTearDown(stores.dispose);
        final api = _ScriptedAuthApi(const []);
        await _pumpLogin(
          tester,
          stores,
          target: TargetPlatform.macOS,
          language: 'en',
          dark: false,
          size: const Size(680, 500),
          textScale: 2,
          controlApi: api,
          savedServer: false,
        );
        _assertTargetContext(tester, TargetPlatform.macOS, dark: false);
        final identifier = find.byKey(const ValueKey('login-identifier'));
        await tester.ensureVisible(identifier);
        await tester.pumpAndSettle();
        await tester.enterText(identifier, 'draft@example.com');
        final field = tester.widget<TextField>(identifier);
        field.focusNode!.requestFocus();
        await tester.pump();
        for (final size in const [
          Size(1024, 768),
          Size(1280, 800),
          Size(1440, 900),
          Size(680, 500),
        ]) {
          tester.view.physicalSize = size;
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: 'resize to $size');
          expect(
            tester.widget<TextField>(identifier).controller!.text,
            'draft@example.com',
          );
          expect(
            tester.widget<TextField>(identifier).focusNode!.hasFocus,
            isTrue,
          );
          final submit = _buttonFor('Sign in');
          await tester.ensureVisible(submit);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }
        // Validation error remains recoverable after returning to minimum window.
        await tester.enterText(
          find.byKey(const ValueKey('login-password')),
          'secret123',
        );
        await tester.ensureVisible(_buttonFor('Sign in'));
        await tester.pumpAndSettle();
        await tester.tap(_buttonFor('Sign in'));
        await tester.pumpAndSettle();
        expect(find.text('Server address required'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    for (final target in [TargetPlatform.android, TargetPlatform.iOS]) {
      testWidgets(
        '${target.name} 320x640 at 200% dark keeps controls horizontally reachable',
        (tester) async {
          final stores = (await tester.runAsync(_makeStores))!;
          addTearDown(stores.dispose);
          await _pumpLogin(
            tester,
            stores,
            target: target,
            language: 'zh-Hans',
            dark: true,
            size: const Size(320, 640),
            textScale: 2,
          );
          for (final key in const [
            'login-server',
            'login-identifier',
            'login-password',
          ]) {
            final finder = find.byKey(ValueKey(key));
            await tester.ensureVisible(finder);
            await tester.pumpAndSettle();
            final rect = tester.getRect(finder);
            expect(rect.left, greaterThanOrEqualTo(-0.5), reason: key);
            expect(rect.right, lessThanOrEqualTo(320.5), reason: key);
          }
          final submit = _buttonFor('登录');
          await tester.ensureVisible(submit);
          await tester.pumpAndSettle();
          final rect = tester.getRect(submit);
          expect(rect.left, greaterThanOrEqualTo(-0.5));
          expect(rect.right, lessThanOrEqualTo(320.5));
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant.only(target),
      );
    }
  });

  group('macOS keyboard focus contract', () {
    testWidgets(
      'macOS next/done field progression and Tab/Shift-Tab keep focus inside login',
      (tester) async {
        final stores = (await tester.runAsync(_makeStores))!;
        addTearDown(stores.dispose);
        final api = _ScriptedAuthApi(const []);
        await _pumpLogin(
          tester,
          stores,
          target: TargetPlatform.macOS,
          language: 'en',
          dark: false,
          size: const Size(680, 500),
          controlApi: api,
          savedServer: false,
        );
        final server = find.byKey(const ValueKey('login-server'));
        final identifier = find.byKey(const ValueKey('login-identifier'));
        final password = find.byKey(const ValueKey('login-password'));
        await tester.enterText(server, 'https://control.example.com');
        await tester.testTextInput.receiveAction(TextInputAction.next);
        await tester.pump();
        expect(
          tester.widget<TextField>(identifier).focusNode!.hasFocus,
          isTrue,
        );
        await tester.enterText(identifier, 'demo@example.com');
        await tester.testTextInput.receiveAction(TextInputAction.next);
        await tester.pump();
        expect(tester.widget<TextField>(password).focusNode!.hasFocus, isTrue);
        bool focusInsideLogin() {
          final context = FocusManager.instance.primaryFocus?.context;
          return context != null &&
              (context.widget is LoginPage ||
                  context.findAncestorWidgetOfExactType<LoginPage>() != null);
        }

        expect(focusInsideLogin(), isTrue);
        var sawSubmit = false;
        var sawTheme = false;
        for (var i = 0; i < 24; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          expect(focusInsideLogin(), isTrue, reason: 'Tab $i escaped login');
          final context = FocusManager.instance.primaryFocus?.context;
          if (context != null) {
            if (context.findAncestorWidgetOfExactType<FilledButton>() != null) {
              sawSubmit = true;
            }
            if (context.findAncestorWidgetOfExactType<OutlinedButton>() !=
                null) {
              sawTheme = true;
            }
          }
        }
        expect(sawSubmit, isTrue, reason: 'Tab must reach Sign in');
        expect(sawTheme, isTrue, reason: 'Tab must reach appearance toggle');
        for (var i = 0; i < 24; i++) {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await tester.pump();
          expect(
            focusInsideLogin(),
            isTrue,
            reason: 'Shift-Tab $i escaped login',
          );
        }
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );
  });

  group('screen reader semantics', () {
    for (final target in [
      TargetPlatform.macOS,
      TargetPlatform.android,
      TargetPlatform.iOS,
    ]) {
      testWidgets(
        '${target.name} login exposes labels and actions for language, theme and password toggle',
        (tester) async {
          final stores = (await tester.runAsync(_makeStores))!;
          addTearDown(stores.dispose);
          await _pumpLogin(
            tester,
            stores,
            target: target,
            language: 'en',
            dark: false,
          );
          final semantics = tester.ensureSemantics();
          try {
            final language = find.byKey(
              const ValueKey('login-language-select'),
            );
            final data = tester.getSemantics(language).getSemanticsData();
            expect(data.label, 'Language');
            expect(data.value, 'English');
            expect(data.hasAction(SemanticsAction.tap), isTrue);
            expect(find.byTooltip('Switch appearance theme'), findsOneWidget);
            expect(find.byTooltip('Show password'), findsOneWidget);
            expect(find.bySemanticsLabel('Sign in'), findsOneWidget);
          } finally {
            semantics.dispose();
          }
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant.only(target),
      );
    }
  });
}
