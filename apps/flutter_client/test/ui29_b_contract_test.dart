import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/p2wlan_colors.dart';
import 'package:p2wlan_flutter_client/app/navigation.dart';
import 'package:p2wlan_flutter_client/core/api/control_api.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/permission_preflight.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/core/update/update_models.dart';
import 'package:p2wlan_flutter_client/features/auth/login_page.dart';
import 'package:p2wlan_flutter_client/features/onboarding/onboarding_page.dart';
import 'package:p2wlan_flutter_client/features/settings/settings_page.dart';
import 'package:p2wlan_flutter_client/features/update/update_banner.dart';
import 'package:p2wlan_flutter_client/shared/layout/ui29_b_visual.dart';
import 'package:p2wlan_flutter_client/shared/widgets/p2wlan_brand.dart';

const _fixtureServer = 'https://control.example.com';
const _languages = ['en', 'zh-Hans', 'zh-Hant', 'ja', 'ko'];

String _materialFontsDirectory() {
  final candidates = <String>[
    if (Platform.environment['FLUTTER_ROOT'] case final root?)
      '$root/bin/cache/artifacts/material_fonts',
    '${File(Platform.resolvedExecutable).parent.parent.parent.path}/artifacts/material_fonts',
  ];
  for (final candidate in candidates) {
    if (Directory(candidate).existsSync()) return candidate;
  }
  throw StateError('Flutter material_fonts not found');
}

Future<void> _loadFonts() async {
  final sdkRoboto = _materialFontsDirectory();
  Future<void> register(String family, List<File> files) async {
    final loader = FontLoader(family);
    for (final file in files) {
      if (file.existsSync()) {
        loader.addFont(
          file.readAsBytes().then(
            (bytes) => ByteData.sublistView(Uint8List.fromList(bytes)),
          ),
        );
      }
    }
    await loader.load();
  }

  final roboto = [
    File('$sdkRoboto/Roboto-Regular.ttf'),
    File('$sdkRoboto/Roboto-Medium.ttf'),
    File('$sdkRoboto/Roboto-Bold.ttf'),
  ];
  for (final family in const [
    'Roboto',
    'SF Pro Text',
    'Segoe UI',
    'Noto Sans',
  ]) {
    await register(family, roboto);
  }
  await register('MaterialIcons', [
    File('$sdkRoboto/MaterialIcons-Regular.otf'),
  ]);
  const fontsDir = 'test/fonts';
  final cjk = [
    File('$fontsDir/NotoSansSC-Regular.ttf'),
    File('$fontsDir/NotoSansSC-SemiBold.ttf'),
  ];
  for (final family in const [
    'Microsoft YaHei UI',
    'Microsoft JhengHei UI',
    'Yu Gothic UI',
    'Malgun Gothic',
    'Microsoft YaHei',
    'PingFang SC',
    'PingFang TC',
    'Hiragino Sans',
    'Apple SD Gothic Neo',
    'Noto Sans CJK SC',
    'Noto Sans CJK TC',
    'Noto Sans CJK JP',
    'Noto Sans CJK KR',
    'Source Han Sans SC',
    'Source Han Sans TC',
    'Source Han Sans JP',
    'Source Han Sans KR',
    'Hiragino Sans GB',
    'WenQuanYi Micro Hei',
    'Arial',
    'sans-serif',
  ]) {
    await register(family, cjk);
  }
}

class _StaticStatus extends StatusStore {
  _StaticStatus(SettingsStore settings)
    : super(
        settingsStore: settings,
        diagnosticsApi: DiagnosticsApi(),
        enableEventPolling: false,
      );

  final _snapshot = DiagnosticsSnapshot.fromJson(
    jsonDecode(File('test/fixtures/status_connected.json').readAsStringSync())
        as Map<String, dynamic>,
  );

  @override
  DiagnosticsSnapshot get snapshot => _snapshot;
  @override
  bool get healthReachable => true;
  @override
  bool get daemonReachable => true;
  @override
  int get sessionRevision => 0;
  @override
  DateTime? get lastSuccessfulStatusAt => DateTime.utc(2026, 12, 27, 12);
  @override
  bool get snapshotStale => false;
}

class _Fixture {
  _Fixture(this.dir, this.settings, this.status);
  final Directory dir;
  final SettingsStore settings;
  final _StaticStatus status;

  static Future<_Fixture> create(
    String language, {
    bool savedServer = true,
  }) async {
    final dir = Directory.systemTemp.createTempSync('p2wlan_ui29_b_contract_');
    final settings = SettingsStore(
      settingsFile: File('${dir.path}/settings.json'),
      tokenRepository: InMemorySecureTokenRepository(),
      resolveSystemLanguageCode: () => language,
    );
    await settings.load();
    await settings.updateSettings(
      settings.settings.copyWith(
        controlServer: savedServer ? _fixtureServer : '',
        languageCode: language,
        authToken: savedServer ? 'fixture-token' : '',
        accountEmail: savedServer ? 'demo@example.com' : '',
        accountUsername: savedServer ? 'demo' : '',
        deviceName: savedServer ? 'demo-workstation' : '',
      ),
    );
    return _Fixture(dir, settings, _StaticStatus(settings));
  }

  void dispose() {
    status.dispose();
    settings.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

class _NoopControlApi extends ControlApi {
  @override
  Future<AuthSession> authenticate({
    required AuthMode mode,
    required String controlServer,
    required String email,
    required String password,
  }) {
    throw UnimplementedError('contract fixture does not authenticate');
  }
}

Widget _host({
  required bool dark,
  required String language,
  required Widget child,
  required Size size,
  double textScale = 1,
}) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: AppTheme.lightThemeFor(language, operatingSystem: 'macos'),
    darkTheme: AppTheme.darkThemeFor(language, operatingSystem: 'macos'),
    themeMode: dark ? ThemeMode.dark : ThemeMode.light,
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(size: size, textScaler: TextScaler.linear(textScale)),
        child: AppStringsScope(
          strings: AppStrings.fromCode(language),
          child: ScaffoldMessenger(child: Scaffold(body: child)),
        ),
      ),
    ),
  );
}

void _setView(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

bool _focusWithin(WidgetTester tester, Finder finder) {
  final focusContext = FocusManager.instance.primaryFocus?.context;
  if (focusContext == null) return false;
  final targets = finder.evaluate().toSet();
  var found = false;
  focusContext.visitAncestorElements((element) {
    if (targets.contains(element)) {
      found = true;
      return false;
    }
    return true;
  });
  return found;
}

double _contrast(Color a, Color b) {
  final l1 = a.computeLuminance();
  final l2 = b.computeLuminance();
  final hi = l1 > l2 ? l1 : l2;
  final lo = l1 > l2 ? l2 : l1;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  setUpAll(_loadFonts);

  test('B palette contrast meets WCAG AA for normal text', () {
    final light = P2WlanColors.light;
    final dark = P2WlanColors.dark;
    final pairs = <(String, Color, Color)>[
      // The first-design hero/wave is decorative artwork, not a text surface.
      // Text and action contrast is verified on the real semantic pairs.
      ('light primary / canvas', light.textPrimary, light.surface),
      ('light secondary / soft', light.textSecondary, light.surfaceMuted),
      ('light muted / canvas', light.textMuted, light.surface),
      (
        'white / light action start',
        Colors.white,
        Ui29BVisual.lightActionStart,
      ),
      ('white / light action end', Colors.white, Ui29BVisual.lightActionEnd),
      (
        'dark action text / dark action start',
        Ui29BVisual.darkActionForeground,
        Ui29BVisual.darkActionStart,
      ),
      (
        'dark action text / dark action end',
        Ui29BVisual.darkActionForeground,
        Ui29BVisual.darkActionEnd,
      ),
      ('dark primary / dark canvas', dark.textPrimary, dark.surface),
      ('dark muted / dark canvas', dark.textMuted, dark.surface),
      (
        'light accent / light surface',
        Ui29BVisual.lightAccent,
        AppTheme.lightTheme.extension<P2WlanColors>()!.surface,
      ),
      (
        'dark accent / dark surface',
        Ui29BVisual.darkAccent,
        AppTheme.darkTheme.extension<P2WlanColors>()!.surface,
      ),
    ];
    for (final (name, fg, bg) in pairs) {
      final ratio = _contrast(fg, bg);
      expect(
        ratio,
        greaterThanOrEqualTo(4.5),
        reason: '$name contrast ${ratio.toStringAsFixed(2)} < 4.5',
      );
    }
  });

  testWidgets('wide login fits all five languages at 200% and keeps focus', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final fixtures = <_Fixture>[];
    try {
      _setView(tester, const Size(1280, 800));
      for (final code in _languages) {
        final fixture = (await tester.runAsync(() => _Fixture.create(code)))!;
        fixtures.add(fixture);
        final strings = AppStrings.fromCode(code);
        await tester.pumpWidget(
          _host(
            dark: false,
            language: code,
            size: const Size(1280, 800),
            textScale: 2,
            child: LoginPage(
              settingsStore: fixture.settings,
              statusStore: fixture.status,
              capabilities: PlatformCapabilities.fromPlatform('macos'),
              onAuthenticated: () {},
              languageCode: code,
              themeMode: AppThemeMode.light,
              controlApi: _NoopControlApi(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 850));
        expect(tester.takeException(), isNull, reason: 'wide login $code');
        expect(
          find.byType(Ui29BBrandReveal),
          findsWidgets,
          reason: 'brand ribbon ($code)',
        );
        expect(
          tester.getRect(find.byKey(const ValueKey('login-server'))).left,
          greaterThan(600),
          reason: 'wide split form panel ($code)',
        );
        final signIn = find.text(strings.signIn);
        await tester.ensureVisible(signIn);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'wide login $code');
        final languageSelect = find.byKey(
          const ValueKey('login-language-select'),
        );
        expect(languageSelect, findsOneWidget);
        final semantics = tester
            .getSemantics(languageSelect)
            .getSemanticsData();
        expect(semantics.label, strings.language);
        expect(semantics.hasAction(SemanticsAction.tap), isTrue);
      }

      // Keyboard traversal stays inside the wide login card and reaches all
      // primary controls (server, account, password, language, theme, submit).
      final fixture = fixtures[0];
      final strings = AppStrings.fromCode('en');
      await tester.pumpWidget(
        _host(
          dark: false,
          language: 'en',
          size: const Size(1280, 800),
          textScale: 1,
          child: LoginPage(
            settingsStore: fixture.settings,
            statusStore: fixture.status,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            onAuthenticated: () {},
            languageCode: 'en',
            themeMode: AppThemeMode.light,
            controlApi: _NoopControlApi(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 850));
      final known = <String, Finder>{
        'server': find.byKey(const ValueKey('login-server')),
        'identifier': find.byKey(const ValueKey('login-identifier')),
        'password': find.byKey(const ValueKey('login-password')),
        'language': find.byKey(const ValueKey('login-language-select')),
        'theme': find.byKey(const ValueKey('login-theme-toggle')),
        'signIn': find.ancestor(
          of: find.text(strings.signIn),
          matching: find.byType(FilledButton),
        ),
      };
      final seen = <String>{};
      for (var i = 0; i < 20; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(
          _focusWithin(tester, find.byType(LoginPage)),
          isTrue,
          reason: 'Tab escaped wide login at step $i',
        );
        for (final entry in known.entries) {
          if (_focusWithin(tester, entry.value)) seen.add(entry.key);
        }
      }
      expect(seen, containsAll(known.keys));
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      for (final fixture in fixtures) {
        fixture.dispose();
      }
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('narrow login fits all five languages at 200% without overflow', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final fixtures = <_Fixture>[];
    try {
      _setView(tester, const Size(390, 844));
      for (final code in _languages) {
        final fixture = (await tester.runAsync(() => _Fixture.create(code)))!;
        fixtures.add(fixture);
        final strings = AppStrings.fromCode(code);
        await tester.pumpWidget(
          _host(
            dark: code == 'ko',
            language: code,
            size: const Size(390, 844),
            textScale: 2,
            child: LoginPage(
              settingsStore: fixture.settings,
              statusStore: fixture.status,
              capabilities: PlatformCapabilities.fromPlatform('android'),
              onAuthenticated: () {},
              languageCode: code,
              themeMode: code == 'ko' ? AppThemeMode.dark : AppThemeMode.light,
              controlApi: _NoopControlApi(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 850));
        expect(tester.takeException(), isNull, reason: 'narrow login $code');
        final signIn = find.text(strings.signIn);
        await tester.ensureVisible(signIn);
        await tester.pumpAndSettle();
        expect(
          tester.getRect(signIn).right,
          lessThanOrEqualTo(390.5),
          reason: 'narrow login reachable $code',
        );
        final semantics = tester
            .getSemantics(find.byKey(const ValueKey('login-language-select')))
            .getSemanticsData();
        expect(semantics.label, strings.language);
        expect(tester.takeException(), isNull, reason: 'narrow login $code');
      }
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      for (final fixture in fixtures) {
        fixture.dispose();
      }
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets(
    'login 680x500 to 1024x768 at 200% avoids overflow and keeps draft',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final fixture = (await tester.runAsync(
        () => _Fixture.create('en', savedServer: false),
      ))!;
      try {
        _setView(tester, const Size(680, 500));
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.lightThemeFor('en', operatingSystem: 'macos'),
            home: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(2)),
                child: AppStringsScope(
                  strings: AppStrings.fromCode('en'),
                  child: Scaffold(
                    body: LoginPage(
                      settingsStore: fixture.settings,
                      statusStore: fixture.status,
                      capabilities: PlatformCapabilities.fromPlatform('macos'),
                      onAuthenticated: () {},
                      languageCode: 'en',
                      themeMode: AppThemeMode.light,
                      controlApi: _NoopControlApi(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final identifier = find.byKey(const ValueKey('login-identifier'));
        await tester.ensureVisible(identifier);
        await tester.pumpAndSettle();
        await tester.enterText(identifier, 'draft@example.com');
        tester.widget<TextField>(identifier).focusNode!.requestFocus();
        await tester.pump();
        for (final size in const [
          Size(1024, 768),
          Size(1280, 800),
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
        }
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        fixture.dispose();
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets('compact login keeps focused password reachable above keyboard', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final fixture = (await tester.runAsync(() => _Fixture.create('en')))!;
    try {
      _setView(tester, const Size(390, 844));
      await tester.pumpWidget(
        _host(
          dark: false,
          language: 'en',
          size: const Size(390, 844),
          child: LoginPage(
            settingsStore: fixture.settings,
            statusStore: fixture.status,
            capabilities: PlatformCapabilities.fromPlatform('android'),
            onAuthenticated: () {},
            languageCode: 'en',
            themeMode: AppThemeMode.light,
            controlApi: _NoopControlApi(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 850));
      final password = find.byKey(const ValueKey('login-password'));
      final passwordField = tester.widget<TextField>(password);
      passwordField.focusNode!.requestFocus();
      await tester.pump();
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      expect(passwordField.focusNode!.hasFocus, isTrue);
      await tester.ensureVisible(password);
      await tester.pumpAndSettle();
      final rect = tester.getRect(password);
      expect(rect.top, greaterThanOrEqualTo(-0.5));
      expect(rect.bottom, lessThanOrEqualTo(844 - 300 + 0.5));
      expect(passwordField.focusNode!.hasFocus, isTrue);
      expect(tester.takeException(), isNull);
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pumpAndSettle();
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      fixture.dispose();
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('shared double ring keeps full inset in compact and wide login', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final fixture = (await tester.runAsync(() => _Fixture.create('zh-Hans')))!;
    try {
      _setView(tester, const Size(390, 844));
      await tester.pumpWidget(
        _host(
          dark: false,
          language: 'zh-Hans',
          size: const Size(390, 844),
          child: LoginPage(
            settingsStore: fixture.settings,
            statusStore: fixture.status,
            capabilities: PlatformCapabilities.fromPlatform('android'),
            onAuthenticated: () {},
            languageCode: 'zh-Hans',
            themeMode: AppThemeMode.light,
            controlApi: _NoopControlApi(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 850));
      expect(tester.takeException(), isNull);
      final ribbon = tester.getRect(
        find.byKey(const Key('login-compact-ribbon')),
      );
      final ringBox = tester.getRect(
        find.byKey(const Key('login-compact-ring')),
      );
      expect(ringBox.left, greaterThanOrEqualTo(ribbon.left + 8));
      expect(ribbon.right - ringBox.right, greaterThanOrEqualTo(10));
      expect(ringBox.top, greaterThanOrEqualTo(ribbon.top + 8));
      expect(ribbon.bottom - ringBox.bottom, greaterThanOrEqualTo(8));
      final ring = tester.widget<P2WlanDoubleRing>(
        find.descendant(
          of: find.byKey(const Key('login-compact-ring')),
          matching: find.byType(P2WlanDoubleRing),
        ),
      );
      expect(ring.width, closeTo(190, .01));
      expect(ring.height, closeTo(190 * 100 / 220, .01));
      expect(ring.showNodes, isFalse);

      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      tester.view.physicalSize = const Size(1280, 800);
      await tester.pumpWidget(
        _host(
          dark: false,
          language: 'zh-Hans',
          size: const Size(1280, 800),
          child: LoginPage(
            settingsStore: fixture.settings,
            statusStore: fixture.status,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            onAuthenticated: () {},
            languageCode: 'zh-Hans',
            themeMode: AppThemeMode.light,
            controlApi: _NoopControlApi(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 850));
      expect(tester.takeException(), isNull);
      final panel = tester.getRect(
        find.byKey(const Key('login-wide-brand-panel')),
      );
      final wideRing = tester.getRect(
        find.byKey(const Key('login-wide-brand-ring')),
      );
      expect(wideRing.left, greaterThanOrEqualTo(panel.left + 20));
      expect(panel.right - wideRing.right, greaterThanOrEqualTo(20));
      expect(wideRing.top, greaterThanOrEqualTo(panel.top + 20));
      expect(panel.bottom - wideRing.bottom, greaterThanOrEqualTo(20));
      expect(wideRing.width / wideRing.height, closeTo(220 / 100, .01));

      // Right panel: controls pinned top-right, form optical center, roomy fields.
      final formPanel = tester.getRect(
        find.byKey(const Key('login-wide-form-panel')),
      );
      final scroll = tester.getRect(find.byKey(const Key('login-wide-scroll')));
      final titleRect = tester.getRect(
        find.byKey(const Key('login-wide-title')),
      );
      final modeRect = tester.getRect(
        find.text(AppStrings.fromCode('zh-Hans').noAccountYet),
      );
      final themeRect = tester.getRect(
        find.byKey(const ValueKey('login-theme-toggle')),
      );
      final selectRect = tester.getRect(
        find.byKey(const ValueKey('login-language-select')),
      );
      expect(themeRect.top, lessThan(titleRect.top));
      expect(selectRect.top, lessThan(titleRect.top));
      expect(formPanel.right - selectRect.right, inInclusiveRange(24, 36));
      expect(themeRect.right, lessThan(selectRect.left));
      final visibleCenter = (titleRect.top + modeRect.bottom) / 2;
      expect(
        (visibleCenter - scroll.center.dy).abs(),
        lessThan(40),
        reason: 'title-to-registration should be optically centered',
      );
      final identifierRect = tester.getRect(
        find.byKey(const ValueKey('login-identifier')),
      );
      final passwordRect = tester.getRect(
        find.byKey(const ValueKey('login-password')),
      );
      expect(identifierRect.height, greaterThanOrEqualTo(42));
      expect(passwordRect.height, greaterThanOrEqualTo(42));
      expect(
        passwordRect.top - identifierRect.bottom,
        greaterThanOrEqualTo(16),
      );
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      fixture.dispose();
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('wide login short window at 200% scrolls and keeps focus/draft', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final fixture = (await tester.runAsync(() => _Fixture.create('en')))!;
    try {
      _setView(tester, const Size(1024, 500));
      await tester.pumpWidget(
        _host(
          dark: false,
          language: 'en',
          size: const Size(1024, 500),
          textScale: 2,
          child: LoginPage(
            settingsStore: fixture.settings,
            statusStore: fixture.status,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            onAuthenticated: () {},
            languageCode: 'en',
            themeMode: AppThemeMode.light,
            controlApi: _NoopControlApi(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 850));
      expect(tester.takeException(), isNull);
      final identifier = find.byKey(const ValueKey('login-identifier'));
      final password = find.byKey(const ValueKey('login-password'));
      final identifierField = tester.widget<TextField>(identifier);
      identifierField.focusNode!.requestFocus();
      await tester.enterText(identifier, 'draft@example.com');
      await tester.pump();
      expect(identifierField.focusNode!.hasFocus, isTrue);
      await tester.ensureVisible(password);
      await tester.pumpAndSettle();
      final passwordField = tester.widget<TextField>(password);
      passwordField.focusNode!.requestFocus();
      await tester.pump();
      expect(passwordField.focusNode!.hasFocus, isTrue);
      await tester.ensureVisible(find.byKey(const ValueKey('login-server')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(identifier).controller!.text,
        'draft@example.com',
      );
      expect(passwordField.focusNode!.hasFocus, isTrue);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      fixture.dispose();
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('shell, settings, onboarding and update fit five languages at '
      '680x500 and 200%', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final fixtures = <_Fixture>[];
    try {
      _setView(tester, const Size(680, 500));
      for (final code in _languages) {
        final fixture = (await tester.runAsync(() => _Fixture.create(code)))!;
        fixtures.add(fixture);
        final strings = AppStrings.fromCode(code);
        final capabilities = PlatformCapabilities.fromPlatform('macos');

        await tester.pumpWidget(
          _host(
            dark: code == 'ja',
            language: code,
            size: const Size(680, 500),
            textScale: 2,
            child: P2WlanShell(
              settingsStore: fixture.settings,
              statusStore: fixture.status,
              capabilities: capabilities,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull, reason: 'shell $code');
        expect(
          find.byKey(const ValueKey('compact-sidebar-brand')),
          findsOneWidget,
          reason: 'compact rail $code',
        );

        await tester.pumpWidget(
          _host(
            dark: code == 'ja',
            language: code,
            size: const Size(680, 500),
            textScale: 2,
            child: SettingsPage(
              settingsStore: fixture.settings,
              statusStore: fixture.status,
              capabilities: capabilities,
              onLogout: () {},
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull, reason: 'settings $code');
        expect(find.text(strings.settings), findsOneWidget);

        await tester.pumpWidget(
          _host(
            dark: code == 'ja',
            language: code,
            size: const Size(680, 500),
            textScale: 2,
            child: OnboardingPage(
              settingsStore: fixture.settings,
              statusStore: fixture.status,
              capabilities: capabilities,
              permissionCheck: () async => const PermissionPreflight(
                platform: 'macOS',
                state: PermissionPreflightState.satisfied,
                canCreateTun: true,
                canModifyRoutes: true,
                elevationSupported: true,
                reasonCode: 'ready',
                message: 'ready',
                checks: [],
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull, reason: 'onboarding $code');
        expect(find.byKey(const Key('onboarding-step-title')), findsOneWidget);

        await tester.pumpWidget(
          _host(
            dark: code == 'ja',
            language: code,
            size: const Size(680, 500),
            textScale: 2,
            child: Align(
              alignment: Alignment.topCenter,
              child: UpdateBanner(
                result: UpdateCheckResult(
                  status: UpdateCheckStatus.updateAvailable,
                  currentAppVersion: '1.0.5',
                  update: UpdateInfo(
                    version: ClientReleaseVersion.tryParseTag('v1.0.6')!,
                    releaseUrl: Uri.parse('https://example.com/release'),
                    name: 'Update',
                  ),
                ),
                onOpen: () {},
                onDismiss: () {},
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull, reason: 'update $code');
        expect(
          find.byKey(const Key('automatic-update-banner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('automatic-update-open-button')),
          findsOneWidget,
        );
      }
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      for (final fixture in fixtures) {
        fixture.dispose();
      }
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
