import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_localization.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/p2wlan_app.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';

void main() {
  final clipboard = <String, Object?>{'text': 'fixture clipboard'};
  setUp(() {
    clipboard['text'] = 'fixture clipboard';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          switch (call.method) {
            case 'Clipboard.getData':
              return <String, Object?>{'text': clipboard['text']};
            case 'Clipboard.setData':
              final arguments = call.arguments as Map?;
              clipboard['text'] = arguments?['text'];
              return null;
            case 'Clipboard.hasStrings':
              return <String, Object?>{
                'value': ((clipboard['text'] as String?) ?? '').isNotEmpty,
              };
            default:
              return null;
          }
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test('supported locales and delegates cover every app language', () {
    expect(appSupportedLocales, const [
      Locale('en'),
      Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
      Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      Locale('ja'),
      Locale('ko'),
    ]);
    const aliases = <String, Locale>{
      'en': Locale('en'),
      'en-US': Locale('en'),
      'zh-Hans': Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
      'zh-CN': Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
      'zh-Hant': Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      'zh-TW': Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      'zh-Hant-TW': Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      'ja': Locale('ja'),
      'ja-JP': Locale('ja'),
      'ko': Locale('ko'),
      'ko-KR': Locale('ko'),
      // AppLanguage.fromCode falls back to English for unsupported tags.
      'fr-FR': Locale('en'),
    };
    for (final entry in aliases.entries) {
      expect(
        appLocaleForLanguageCode(entry.key),
        entry.value,
        reason: 'language alias ${entry.key}',
      );
    }
    expect(
      appLocalizationsDelegates,
      containsAll(<LocalizationsDelegate<dynamic>>[
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ]),
    );
    for (final locale in appSupportedLocales) {
      expect(GlobalMaterialLocalizations.delegate.isSupported(locale), isTrue);
      expect(GlobalCupertinoLocalizations.delegate.isSupported(locale), isTrue);
      expect(GlobalWidgetsLocalizations.delegate.isSupported(locale), isTrue);
    }
  });

  test('settings default language follows system locale tags', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'p2wlan_input_locale_settings_',
    );
    addTearDown(() => tempDir.deleteSync(recursive: true));
    const cases = <String, String>{
      'en-US': 'en',
      'zh-CN': 'zh-Hans',
      'zh-Hans': 'zh-Hans',
      'zh-TW': 'zh-Hant',
      'zh-Hant-TW': 'zh-Hant',
      'ja-JP': 'ja',
      'ko-KR': 'ko',
      'fr-FR': 'en',
    };
    var index = 0;
    for (final entry in cases.entries) {
      final store = SettingsStore(
        settingsFile: File('${tempDir.path}/settings-$index.json'),
        tokenRepository: InMemorySecureTokenRepository(),
        resolveSystemLanguageCode: () => entry.key,
      );
      await store.load();
      expect(
        store.settings.languageCode,
        entry.value,
        reason: 'system locale ${entry.key}',
      );
      store.dispose();
      index += 1;
    }
  });

  testWidgets(
    'Material menus follow zh-Hans, runtime switches and restricted fields',
    (tester) async {
      await _setSurface(tester);
      final fixture = await _pumpLoginApp(
        tester,
        systemLanguageCode: 'zh-CN',
        expectedInitialLanguage: 'zh-Hans',
      );
      final store = fixture.store;

      await _expectLocalizations(tester, 'zh-Hans');

      const server = ValueKey('login-server');
      const identifier = ValueKey('login-identifier');
      const password = ValueKey('login-password');

      await _openSelectionMenu(
        tester,
        find.byKey(server),
        'https://control.example.com',
        selectionEnd: 4,
      );
      _expectMenu(tester, 'zh-Hans', includeSelectAll: true);
      await _dismissMenu(tester);

      await _openSelectionMenu(
        tester,
        find.byKey(identifier),
        'user@example.com',
        selectionEnd: 4,
      );
      _expectMenu(tester, 'zh-Hans', includeSelectAll: true);
      await _dismissMenu(tester);

      // A collapsed selection is a restricted menu: no cut/copy, only
      // paste/select-all, still localized.
      await _openCollapsedMenu(
        tester,
        find.byKey(identifier),
        'user@example.com',
      );
      _expectMenu(
        tester,
        'zh-Hans',
        includeSelectAll: true,
        includeCut: false,
        includeCopy: false,
      );
      await _dismissMenu(tester);

      // An obscured password field cannot copy or cut, but can paste or
      // select all on Material.
      await _openSelectionMenu(
        tester,
        find.byKey(password),
        'secret123',
        selectionEnd: 4,
      );
      _expectMenu(
        tester,
        'zh-Hans',
        includeSelectAll: true,
        includeCut: false,
        includeCopy: false,
      );
      expect(find.text(_copyFor('zh-Hans').cut), findsNothing);
      expect(find.text(_copyFor('zh-Hans').copy), findsNothing);
      await _dismissMenu(tester);

      // Runtime switch through the real login language selector.
      await _tapLanguageOption(tester, store, 'ja');
      await _expectLocalizations(tester, 'ja');
      await _openSelectionMenu(
        tester,
        find.byKey(server),
        'https://control.example.com',
        selectionEnd: 4,
      );
      _expectMenu(tester, 'ja', includeSelectAll: true);
      await _dismissMenu(tester);

      // Long press opens the same localized menu path.
      await _longPressField(
        tester,
        find.byKey(server),
        'https://control.example.com',
      );
      _expectMenu(tester, 'ja', includeSelectAll: true);
      await _dismissMenu(tester);

      // Explicit switches cover the remaining languages for Material menus.
      for (final code in ['zh-Hant', 'ko', 'en', 'zh-Hans']) {
        await tester.runAsync(() => store.updateLanguageCode(code));
        await tester.pumpAndSettle();
        await _expectLocalizations(tester, code);
        await _openSelectionMenu(
          tester,
          find.byKey(identifier),
          'user@example.com',
          selectionEnd: 4,
        );
        _expectMenu(tester, code, includeSelectAll: true);
        await _dismissMenu(tester);
      }

      // Revealing the password restores cut/copy actions with the active
      // language still controlling their labels.
      final strings = AppStrings.fromCode('zh-Hans');
      await tester.tap(find.byTooltip(strings.showPassword));
      await tester.pumpAndSettle();
      await _openSelectionMenu(
        tester,
        find.byKey(password),
        'secret123',
        selectionEnd: 4,
      );
      _expectMenu(tester, 'zh-Hans', includeSelectAll: true);
      await _dismissMenu(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'macOS Cupertino menus follow system zh-Hant and keep password restrictions',
    (tester) async {
      await _setSurface(tester);
      await _pumpLoginApp(
        tester,
        systemLanguageCode: 'zh-TW',
        expectedInitialLanguage: 'zh-Hant',
      );

      await _expectLocalizations(tester, 'zh-Hant');
      const server = ValueKey('login-server');
      const identifier = ValueKey('login-identifier');
      const password = ValueKey('login-password');

      await _openSelectionMenu(
        tester,
        find.byKey(server),
        'https://control.example.com',
        selectionEnd: 4,
      );
      _expectMenu(tester, 'zh-Hant', includeSelectAll: false);
      await _dismissMenu(tester);

      await _openSelectionMenu(
        tester,
        find.byKey(identifier),
        'user@example.com',
        selectionEnd: 4,
      );
      _expectMenu(tester, 'zh-Hant', includeSelectAll: false);
      await _dismissMenu(tester);

      await _openSelectionMenu(
        tester,
        find.byKey(password),
        'secret123',
        selectionEnd: 4,
      );
      _expectMenu(
        tester,
        'zh-Hant',
        includeSelectAll: false,
        includeCut: false,
        includeCopy: false,
      );
      await _dismissMenu(tester);

      final strings = AppStrings.fromCode('zh-Hant');
      await tester.tap(find.byTooltip(strings.showPassword));
      await tester.pumpAndSettle();
      await _openSelectionMenu(
        tester,
        find.byKey(password),
        'secret123',
        selectionEnd: 4,
      );
      _expectMenu(tester, 'zh-Hant', includeSelectAll: false);
      await _dismissMenu(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}

class _MenuCopy {
  const _MenuCopy(this.cut, this.copy, this.paste, this.selectAll);

  final String cut;
  final String copy;
  final String paste;
  final String selectAll;
}

const _menuCopies = <String, _MenuCopy>{
  'zh-Hans': _MenuCopy('剪切', '复制', '粘贴', '全选'),
  'zh-Hant': _MenuCopy('剪下', '複製', '貼上', '全部選取'),
  'ja': _MenuCopy('切り取り', 'コピー', '貼り付け', 'すべてを選択'),
  'ko': _MenuCopy('잘라내기', '복사', '붙여넣기', '전체 선택'),
  'en': _MenuCopy('Cut', 'Copy', 'Paste', 'Select all'),
};

_MenuCopy _copyFor(String code) => _menuCopies[code]!;

_MenuCopy _cupertinoCopyFor(String code) {
  final copy = _copyFor(code);
  final selectAll = switch (code) {
    'zh-Hant' => '全選',
    'en' => 'Select All',
    _ => copy.selectAll,
  };
  return _MenuCopy(copy.cut, copy.copy, copy.paste, selectAll);
}

Locale _localeFor(String code) => switch (code) {
  'zh-Hans' => const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
  'zh-Hant' => const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
  'ja' => const Locale('ja'),
  'ko' => const Locale('ko'),
  _ => const Locale('en'),
};

Future<void> _setSurface(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<({SettingsStore store})> _pumpLoginApp(
  WidgetTester tester, {
  required String systemLanguageCode,
  required String expectedInitialLanguage,
}) async {
  final tempDir = await tester.runAsync(
    () => Directory.systemTemp.createTemp('p2wlan_input_locale_app_'),
  );
  addTearDown(() => tempDir!.deleteSync(recursive: true));
  final store = SettingsStore(
    settingsFile: File('${tempDir!.path}/settings.json'),
    tokenRepository: InMemorySecureTokenRepository(),
    resolveSystemLanguageCode: () => systemLanguageCode,
  );
  await tester.runAsync(() async {
    await store.load();
    expect(store.settings.languageCode, expectedInitialLanguage);
    // Preload the temp settings file used by the app bootstrap.
    await store.updateLanguageCode(store.settings.languageCode);
  });
  await tester.pumpWidget(
    P2WlanApp(
      initialRefresh: false,
      autoStartPolling: false,
      autoCheckForUpdates: false,
      settingsStore: store,
      diagnosticsApi: _OfflineDiagnosticsApi(),
      daemonController: _FakeDaemonController(),
    ),
  );
  for (var attempt = 0; attempt < 50; attempt += 1) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    final error = tester.takeException();
    if (error != null) fail('P2WlanApp pump exception: $error');
    if (find.byKey(const ValueKey('login-server')).evaluate().isNotEmpty) {
      await tester.pumpAndSettle();
      return (store: store);
    }
  }
  fail('LoginPage did not become ready');
}

Future<void> _expectLocalizations(WidgetTester tester, String code) async {
  final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
  expect(app.locale, _localeFor(code));
  expect(app.supportedLocales, appSupportedLocales);
  expect(app.localizationsDelegates, isNotNull);
  expect(
    app.localizationsDelegates,
    containsAll(<LocalizationsDelegate<dynamic>>[
      GlobalMaterialLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
    ]),
  );
  final context = tester.element(find.byKey(const ValueKey('login-server')));
  expect(Localizations.localeOf(context), _localeFor(code));
  final material = Localizations.of<MaterialLocalizations>(
    context,
    MaterialLocalizations,
  )!;
  final cupertino = Localizations.of<CupertinoLocalizations>(
    context,
    CupertinoLocalizations,
  )!;
  final widgets = Localizations.of<WidgetsLocalizations>(
    context,
    WidgetsLocalizations,
  )!;
  expect(material, isA<GlobalMaterialLocalizations>());
  expect(cupertino, isA<GlobalCupertinoLocalizations>());
  expect(widgets, isA<GlobalWidgetsLocalizations>());
  expect(material, isNot(isA<DefaultMaterialLocalizations>()));
  expect(cupertino, isNot(isA<DefaultCupertinoLocalizations>()));
  expect(widgets, isNot(isA<DefaultWidgetsLocalizations>()));
  final copy = _copyFor(code);
  expect(material.cutButtonLabel, copy.cut);
  expect(material.copyButtonLabel, copy.copy);
  expect(material.pasteButtonLabel, copy.paste);
  expect(material.selectAllButtonLabel, copy.selectAll);
  final cupertinoCopy = _cupertinoCopyFor(code);
  expect(cupertino.cutButtonLabel, cupertinoCopy.cut);
  expect(cupertino.copyButtonLabel, cupertinoCopy.copy);
  expect(cupertino.pasteButtonLabel, cupertinoCopy.paste);
  expect(cupertino.selectAllButtonLabel, cupertinoCopy.selectAll);
}

void _expectMenu(
  WidgetTester tester,
  String code, {
  required bool includeSelectAll,
  bool includeCut = true,
  bool includeCopy = true,
}) {
  final copy = _copyFor(code);
  final expected = <String>[
    if (includeCut) copy.cut,
    if (includeCopy) copy.copy,
    copy.paste,
    if (includeSelectAll) copy.selectAll,
  ];
  final unexpected = <String>[
    if (!includeCut) copy.cut,
    if (!includeCopy) copy.copy,
    if (!includeSelectAll) copy.selectAll,
  ];
  for (final label in expected) {
    expect(find.text(label), findsOneWidget, reason: 'menu label $label');
  }
  for (final label in unexpected) {
    expect(find.text(label), findsNothing, reason: 'restricted label $label');
  }
}

Future<void> _openSelectionMenu(
  WidgetTester tester,
  Finder field,
  String text, {
  required int selectionEnd,
}) async {
  await tester.ensureVisible(field);
  await tester.pumpAndSettle();
  await tester.enterText(field, text);
  await tester.pump();
  final controller = tester.widget<TextField>(field).controller!;
  controller.selection = TextSelection(
    baseOffset: 0,
    extentOffset: selectionEnd.clamp(0, text.length),
  );
  await tester.pump();
  await _rightClickInside(tester, field);
}

Future<void> _openCollapsedMenu(
  WidgetTester tester,
  Finder field,
  String text,
) async {
  await tester.ensureVisible(field);
  await tester.pumpAndSettle();
  await tester.enterText(field, text);
  await tester.pump();
  final controller = tester.widget<TextField>(field).controller!;
  controller.selection = TextSelection.collapsed(offset: text.length);
  await tester.pump();
  await _rightClickInside(tester, field);
}

Future<void> _longPressField(
  WidgetTester tester,
  Finder field,
  String text,
) async {
  await tester.ensureVisible(field);
  await tester.pumpAndSettle();
  await tester.enterText(field, text);
  await tester.pump();
  final editable = find.descendant(
    of: field,
    matching: find.byType(EditableText),
  );
  final position =
      tester.getTopLeft(editable) +
      Offset(12, tester.getSize(editable).height / 2);
  await tester.longPressAt(position);
  await tester.pumpAndSettle();
}

Future<void> _rightClickInside(WidgetTester tester, Finder field) async {
  final editable = find.descendant(
    of: field,
    matching: find.byType(EditableText),
  );
  final position =
      tester.getTopLeft(editable) +
      Offset(8, tester.getSize(editable).height / 2);
  final gesture = await tester.startGesture(
    position,
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await tester.pump();
  await gesture.up();
  await gesture.removePointer();
  await tester.pumpAndSettle();
}

Future<void> _dismissMenu(WidgetTester tester) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pumpAndSettle();
}

Future<void> _tapLanguageOption(
  WidgetTester tester,
  SettingsStore store,
  String code,
) async {
  await tester.tap(find.byKey(const ValueKey('login-language-select')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(ValueKey<Object>(('app-select-option', code))));
  await tester.pumpAndSettle();
  for (var attempt = 0; attempt < 50; attempt += 1) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    if (store.settings.languageCode == code &&
        tester.widget<MaterialApp>(find.byType(MaterialApp)).locale ==
            _localeFor(code)) {
      await tester.pumpAndSettle();
      return;
    }
  }
  fail('language did not switch to $code');
}

class _FakeDaemonController implements DaemonController {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'Unexpected shell daemon call: ${invocation.memberName}',
  );
}

class _OfflineDiagnosticsApi implements DiagnosticsApi {
  @override
  void cancelSpeedTest() {}

  @override
  DiagnosticsApiException? healthFailureFor(String diagnosticsUrl) => null;

  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async => false;

  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async =>
      throw const DiagnosticsApiException('offline shell fixture');

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'Unexpected shell diagnostics call: ${invocation.memberName}',
  );
}
