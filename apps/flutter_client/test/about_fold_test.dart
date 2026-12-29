import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_localization.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/core/api/control_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/platform/desktop_startup_registration.dart';
import 'package:p2wlan_flutter_client/features/settings/settings_page.dart';

import 'ui_c_review_helpers.dart';

const _rootKey = ValueKey('about-fold-root');
const _buildDetailsKey = PageStorageKey('settings-build-details');
const _language = 'zh-Hans';

String? _outDir() {
  final env = Platform.environment['P2WLAN_ABOUT_DIR'];
  if (env == null || env.trim().isEmpty) return null;
  return env.trim();
}

class _ReviewControlApi extends ControlApi {
  @override
  Future<AccountProfile> accountProfile({
    required String controlServer,
    required String authToken,
    String? username,
  }) async => AccountProfile(
    email: 'review@example.com',
    username: username ?? 'Review User',
  );
}

class _EnabledStartupRegistration implements StartupRegistration {
  @override
  bool get isSupported => true;

  @override
  Future<bool> isEnabled() async => false;

  @override
  Future<void> setEnabled(bool enabled) async {}
}

final _manifest = <Map<String, Object?>>[];

Future<void> _setView(WidgetTester tester, Size logicalSize) async {
  tester.view.physicalSize = logicalSize;
  tester.view.devicePixelRatio = 1;
  await tester.pump();
}

Future<ReviewStores> _stores(
  WidgetTester tester, {
  String language = _language,
}) async {
  final stores = await makeReviewStores(
    tester,
    api: ReviewDiagnosticsApi(health: false),
    language: language,
  );
  return stores;
}

Widget _host({
  required ReviewStores stores,
  required bool dark,
  required String language,
  required Size logicalSize,
  double textScale = 1,
}) {
  final theme = AppTheme.lightThemeFor(
    language,
    operatingSystem: 'macos',
  ).copyWith(platform: TargetPlatform.macOS);
  final darkTheme = AppTheme.darkThemeFor(
    language,
    operatingSystem: 'macos',
  ).copyWith(platform: TargetPlatform.macOS);
  return RepaintBoundary(
    key: _rootKey,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: appLocaleForLanguageCode(language),
      supportedLocales: appSupportedLocales,
      localizationsDelegates: appLocalizationsDelegates,
      theme: theme,
      darkTheme: darkTheme,
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(size: logicalSize, textScaler: TextScaler.linear(textScale)),
        child: AppStringsScope(
          strings: AppStrings.fromCode(language),
          child: child ?? const SizedBox.shrink(),
        ),
      ),
      home: ScaffoldMessenger(
        child: Scaffold(
          body: SettingsPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            controlApi: _ReviewControlApi(),
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            startupRegistration: _EnabledStartupRegistration(),
            showHeader: false,
          ),
        ),
      ),
    ),
  );
}

Future<void> _openAbout(WidgetTester tester) async {
  final rail = find.byKey(const ValueKey('settings-rail-about'));
  if (rail.evaluate().isEmpty) {
    await tester.tap(
      find.byKey(const ValueKey('settings-category-card-about')),
    );
  } else {
    await tester.ensureVisible(rail);
    await tester.tap(rail);
  }
  await tester.pumpAndSettle();
}

Future<void> _capture(
  WidgetTester tester,
  String name, {
  required String theme,
  required String language,
  required Size logicalSize,
  required String scene,
}) async {
  await tester.pump();
  final exception = tester.takeException();
  expect(exception, isNull, reason: name);
  final dir = _outDir();
  if (dir == null) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_rootKey),
  );
  final image = await tester.runAsync(() => boundary.toImage(pixelRatio: 2));
  final bytes = await tester.runAsync(
    () => image!.toByteData(format: ui.ImageByteFormat.png),
  );
  image?.dispose();
  await tester.runAsync(() async {
    final root = Directory(dir)..createSync(recursive: true);
    final file = File('${root.path}${Platform.pathSeparator}$name.png');
    await file.writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
  });
  final pixels = bytes!.buffer.asUint8List();
  _manifest.add({
    'file': '$name.png',
    'scene': scene,
    'theme': theme,
    'language': language,
    'logical_size':
        '${logicalSize.width.toInt()}x${logicalSize.height.toInt()}',
    'pixel_ratio': 2,
    'bytes': pixels.length,
    'sha256': sha256.convert(pixels).toString(),
  });
}

Future<void> _loadFonts() async {
  Future<void> register(String family, List<File> files) async {
    final loader = FontLoader(family);
    for (final file in files) {
      if (file.existsSync()) {
        loader.addFont(
          file.readAsBytes().then(
            (b) => ByteData.sublistView(Uint8List.fromList(b)),
          ),
        );
      }
    }
    await loader.load();
  }

  final sdkCandidates = <String>[
    if (Platform.environment['FLUTTER_ROOT'] case final root?)
      '$root/bin/cache/artifacts/material_fonts',
    '${File(Platform.resolvedExecutable).parent.parent.parent.path}/artifacts/material_fonts',
  ];
  String? sdk;
  for (final c in sdkCandidates) {
    if (Directory(c).existsSync()) {
      sdk = c;
      break;
    }
  }
  if (sdk != null) {
    final roboto = [
      File('$sdk/Roboto-Regular.ttf'),
      File('$sdk/Roboto-Medium.ttf'),
      File('$sdk/Roboto-Bold.ttf'),
    ];
    for (final family in const [
      'Roboto',
      'SF Pro Text',
      'Segoe UI',
      'Noto Sans',
    ]) {
      await register(family, roboto);
    }
    await register('MaterialIcons', [File('$sdk/MaterialIcons-Regular.otf')]);
  }
  final cjk = [
    File('test/fonts/NotoSansSC-Regular.ttf'),
    File('test/fonts/NotoSansSC-SemiBold.ttf'),
  ];
  for (final family in const [
    'Noto Sans SC',
    'Noto Sans TC',
    'Noto Sans JP',
    'Noto Sans KR',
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
    'Hiragino Sans GB',
    'WenQuanYi Micro Hei',
    'Arial',
    'sans-serif',
  ]) {
    await register(family, cjk);
  }
}

Future<void> _captureAboutMatrix(WidgetTester tester) async {
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  debugDisableShadows = false;
  try {
    for (final locale in [
      ('zh-Hans', const Size(866, 575), 1.0),
      ('en', const Size(866, 575), 1.0),
      ('zh-Hans', const Size(800, 600), 1.0),
      ('en', const Size(800, 600), 1.0),
    ]) {
      for (final dark in [false, true]) {
        final theme = dark ? 'dark' : 'light';
        final language = locale.$1;
        final size = locale.$2;
        final tag = '${size.width.toInt()}x${size.height.toInt()}';
        final stores = await _stores(tester, language: language);
        addTearDown(stores.dispose);
        await _setView(tester, size);
        await tester.pumpWidget(
          _host(
            stores: stores,
            dark: dark,
            language: language,
            logicalSize: size,
          ),
        );
        await tester.pumpAndSettle();
        await _openAbout(tester);
        final expansion = find.byKey(_buildDetailsKey);
        await tester.ensureVisible(expansion);
        await tester.pumpAndSettle();
        await _capture(
          tester,
          'about-build-details-idle-$language-$theme-$tag',
          theme: theme,
          language: language,
          logicalSize: size,
          scene: 'build details collapsed idle',
        );
        final title = find.text(
          AppStrings.fromCode(language).settingsBuildDetails,
        );
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        Focus.of(tester.element(title)).requestFocus();
        await tester.pumpAndSettle();
        await _capture(
          tester,
          'about-build-details-focus-$language-$theme-$tag',
          theme: theme,
          language: language,
          logicalSize: size,
          scene: 'build details collapsed keyboard focus',
        );
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        await mouse.moveTo(tester.getCenter(title));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 65));
        await _capture(
          tester,
          'about-build-details-hover-mid-$language-$theme-$tag',
          theme: theme,
          language: language,
          logicalSize: size,
          scene: 'build details hover mid 65ms',
        );
        await tester.pump(const Duration(milliseconds: 100));
        await _capture(
          tester,
          'about-build-details-hover-$language-$theme-$tag',
          theme: theme,
          language: language,
          logicalSize: size,
          scene: 'build details hover settled',
        );
        await tester.tap(title);
        await tester.pumpAndSettle();
        await _capture(
          tester,
          'about-build-details-expanded-$language-$theme-$tag',
          theme: theme,
          language: language,
          logicalSize: size,
          scene: 'build details expanded',
        );
        await mouse.moveTo(tester.getCenter(title));
        await tester.pump(const Duration(milliseconds: 150));
        await _capture(
          tester,
          'about-build-details-expanded-hover-$language-$theme-$tag',
          theme: theme,
          language: language,
          logicalSize: size,
          scene: 'build details expanded header hover settled',
        );
        await mouse.removePointer();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }
    }
    final dir = _outDir();
    if (dir != null) {
      final root = Directory(dir)..createSync(recursive: true);
      await tester.runAsync(() async {
        final file = File('${root.path}${Platform.pathSeparator}manifest.json');
        await file.writeAsString(
          const JsonEncoder.withIndent('  ').convert({
            'group': 'About fold',
            'harness': 'test/about_fold_test.dart',
            'cases': _manifest,
          }),
          flush: true,
        );
      });
    }
  } finally {
    debugDisableShadows = true;
  }
}

void main() {
  setUpAll(_loadFonts);
  testWidgets(
    'About build details aligns with sibling rows and has a single rounded hover/focus surface',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final stores = await _stores(tester);
      addTearDown(stores.dispose);
      await _setView(tester, const Size(866, 575));
      await tester.pumpWidget(
        _host(
          stores: stores,
          dark: false,
          language: _language,
          logicalSize: const Size(866, 575),
        ),
      );
      await tester.pumpAndSettle();
      await _openAbout(tester);
      final expansion = find.byKey(_buildDetailsKey);
      await tester.ensureVisible(expansion);
      await tester.pumpAndSettle();
      final strings = AppStrings.fromCode(_language);
      final title = find.text(strings.settingsBuildDetails);
      final siblingLabel = find.text(strings.settingsAppVersion);
      final siblingValue = find.text(strings.settingsVersionUnavailable);
      final arrow = find.descendant(
        of: expansion,
        matching: find.byIcon(Icons.expand_more),
      );
      final tileTitleRect = tester.getRect(title);
      final siblingLabelRect = tester.getRect(siblingLabel);
      final siblingValueRect = tester.getRect(siblingValue);
      final arrowRect = tester.getRect(arrow);
      expect(tileTitleRect.left, closeTo(siblingLabelRect.left, 0.5));
      expect(tileTitleRect.height, closeTo(siblingLabelRect.height, 0.5));
      expect(arrowRect.right, closeTo(siblingValueRect.right, 1.0));
      expect(
        tester.widget<Text>(title).style?.height,
        tester.widget<Text>(siblingLabel).style?.height,
      );
      final surface = find.byKey(const ValueKey('app-disclosure-surface'));
      expect(surface, findsOneWidget);
      final idleDecoration =
          tester.widget<DecoratedBox>(surface).decoration as BoxDecoration;
      expect(idleDecoration.border, isNull);
      expect(idleDecoration.borderRadius, BorderRadius.circular(8));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(title));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 65));
      final midDecoration =
          tester.widget<DecoratedBox>(surface).decoration as BoxDecoration;
      await tester.pump(const Duration(milliseconds: 100));
      final hoverDecoration =
          tester.widget<DecoratedBox>(surface).decoration as BoxDecoration;
      expect(midDecoration.color!.a, greaterThan(0));
      expect(hoverDecoration.color!.a, greaterThan(midDecoration.color!.a));
      expect(hoverDecoration.border, isNull);
      Focus.of(tester.element(title)).requestFocus();
      await tester.pumpAndSettle();
      final focusDecoration =
          tester.widget<DecoratedBox>(surface).decoration as BoxDecoration;
      final border = focusDecoration.border! as Border;
      expect(
        border.top.color,
        Theme.of(tester.element(title)).colorScheme.primary,
      );
      expect(border.top.width, 1.5);
      expect(Theme.of(tester.element(title)).focusColor, Colors.transparent);
      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('settings-copy-build-details')),
        findsOneWidget,
      );
      await _setView(tester, const Size(800, 600));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('settings-copy-build-details')),
        findsOneWidget,
      );
      Focus.of(tester.element(find.text(strings.settingsCopyDetails)))
          .requestFocus();
      await tester.pumpAndSettle();
      final childFocusDecoration =
          tester.widget<DecoratedBox>(surface).decoration as BoxDecoration;
      expect(
        childFocusDecoration.border,
        isNull,
        reason: 'focus inside expanded children must not outline the header',
      );
      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('settings-copy-build-details')),
        findsNothing,
      );
      await mouse.removePointer();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'About build details stays aligned in narrow zh/en windows and expands',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final language in ['zh-Hans', 'en']) {
        final stores = await _stores(tester, language: language);
        addTearDown(stores.dispose);
        await _setView(tester, const Size(800, 600));
        await tester.pumpWidget(
          _host(
            stores: stores,
            dark: false,
            language: language,
            logicalSize: const Size(800, 600),
          ),
        );
        await tester.pumpAndSettle();
        await _openAbout(tester);
        final expansion = find.byKey(_buildDetailsKey);
        await tester.ensureVisible(expansion);
        await tester.pumpAndSettle();
        final strings = AppStrings.fromCode(language);
        final title = find.text(strings.settingsBuildDetails);
        final siblingLabel = find.text(strings.settingsAppVersion);
        final siblingValue = find.text(strings.settingsVersionUnavailable);
        final arrow = find.descendant(
          of: expansion,
          matching: find.byIcon(Icons.expand_more),
        );
        expect(
          tester.getRect(title).left,
          closeTo(tester.getRect(siblingLabel).left, 0.5),
          reason: '$language title aligns with sibling row',
        );
        expect(
          tester.getRect(title).height,
          closeTo(tester.getRect(siblingLabel).height, 0.5),
          reason: '$language title height matches sibling row',
        );
        expect(
          tester.getRect(arrow).right,
          closeTo(tester.getRect(siblingValue).right, 1.0),
          reason: '$language arrow aligns with sibling right edge',
        );
        await tester.tap(title);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('settings-copy-build-details')),
          findsOneWidget,
          reason: '$language whole-row expand',
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets('capture About build details focus and hover matrix', (
    tester,
  ) async {
    final dir = _outDir();
    if (dir == null || dir.isEmpty) return;
    _manifest.clear();
    await _captureAboutMatrix(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}
