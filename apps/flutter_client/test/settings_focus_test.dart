import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/core/api/control_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/platform/desktop_startup_registration.dart';
import 'package:p2wlan_flutter_client/features/settings/settings_page.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_select.dart';

import 'ui_c_review_helpers.dart';

const _language = 'zh-Hans';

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

class _PendingStartupRegistration implements StartupRegistration {
  final pending = Completer<bool>();

  @override
  bool get isSupported => true;

  @override
  Future<bool> isEnabled() => pending.future;

  @override
  Future<void> setEnabled(bool enabled) async {}
}

Future<ReviewStores> _pumpSettings(
  WidgetTester tester, {
  Size size = const Size(866, 575),
  double textScale = 1,
  bool dark = false,
  StartupRegistration? startupRegistration,
  bool signedIn = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final stores = await makeReviewStores(
    tester,
    api: ReviewDiagnosticsApi(health: false),
    language: _language,
  );
  addTearDown(stores.dispose);
  if (signedIn) {
    await tester.runAsync(
      () => stores.settingsStore.updateSettings(
        stores.settingsStore.settings.copyWith(
          authToken: 'synthetic-token',
          accountUsername: 'Review User',
          accountEmail: 'review@example.com',
        ),
      ),
    );
  }
  final strings = AppStrings.fromCode(_language);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightThemeFor(
        _language,
        operatingSystem: 'macos',
      ).copyWith(platform: TargetPlatform.macOS),
      darkTheme: AppTheme.darkThemeFor(
        _language,
        operatingSystem: 'macos',
      ).copyWith(platform: TargetPlatform.macOS),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: AppStringsScope(
          strings: strings,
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
            startupRegistration:
                startupRegistration ?? _EnabledStartupRegistration(),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return stores;
}

Future<void> _openCategory(WidgetTester tester, String category) async {
  final back = find.byKey(const Key('settings-category-back'));
  if (back.evaluate().isNotEmpty) {
    await tester.tap(back);
    await tester.pumpAndSettle();
  }
  final rail = find.byKey(const Key('settings-category-rail'));
  final target = rail.evaluate().isNotEmpty
      ? find.byKey(ValueKey('settings-rail-$category'))
      : find.byKey(ValueKey('settings-category-card-$category'));
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Finder _field(String label) => find.byKey(ValueKey('settings-field-$label'));

bool _focusWithin(WidgetTester tester, Finder target) {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return false;
  final targetElement = tester.element(target);
  var inside = false;
  (context as Element).visitAncestorElements((element) {
    if (identical(element, targetElement)) {
      inside = true;
      return false;
    }
    return true;
  });
  return inside;
}

Element? _nearestElementAncestor(Element focus, Set<Element> targets) {
  Element? found;
  focus.visitAncestorElements((element) {
    if (targets.contains(element)) {
      found = element;
      return false;
    }
    return true;
  });
  return found;
}

Iterable<Material> _ancestorMaterials(WidgetTester tester, Finder target) =>
    tester.widgetList<Material>(
      find.ancestor(of: target, matching: find.byType(Material)),
    );

void _expectNoRowFocusBorder(
  WidgetTester tester,
  Finder target, {
  String? reason,
}) {
  for (final material in _ancestorMaterials(tester, target)) {
    final shape = material.shape;
    if (shape is RoundedRectangleBorder) {
      expect(
        shape.side.color.a,
        0,
        reason:
            '${reason ?? 'settings row container'}: '
            '${shape.side} must not draw focus for a focused descendant '
            '(${target.describeMatch(Plurality.one)})',
      );
    }
  }
}

int _focusedFieldFrameCount(WidgetTester tester, Finder field, Color primary) {
  var count = 0;
  for (final box in tester.widgetList<DecoratedBox>(
    find.ancestor(of: field, matching: find.byType(DecoratedBox)),
  )) {
    final decoration = box.decoration;
    if (decoration is BoxDecoration && decoration.border is Border) {
      final border = decoration.border! as Border;
      if (border.top.width == 1.5 && border.top.color == primary) {
        count += 1;
      }
    }
  }
  return count;
}

void _expectSingleFieldCue(
  WidgetTester tester,
  Finder field,
  Color primary, {
  String? reason,
}) {
  _expectNoRowFocusBorder(tester, field, reason: reason);
  final decoration = tester.widget<TextField>(field).decoration;
  final focusedBorder = decoration?.focusedBorder;
  if (focusedBorder is OutlineInputBorder) {
    expect(focusedBorder.borderSide.color, primary, reason: reason);
    expect(focusedBorder.borderSide.width, 1.5, reason: reason);
  } else {
    expect(
      _focusedFieldFrameCount(tester, field, primary),
      1,
      reason: '${reason ?? 'settings field'} must keep one focus frame',
    );
  }
}

void _expectSingleSelectCue(
  WidgetTester tester,
  Finder select,
  Color primary, {
  String? reason,
}) {
  _expectNoRowFocusBorder(tester, select, reason: reason);
  final button = tester.widget<OutlinedButton>(
    find.descendant(of: select, matching: find.byType(OutlinedButton)),
  );
  expect(button.onPressed, isNotNull, reason: reason);
  final side = button.style?.side?.resolve({WidgetState.focused});
  expect(side, isNotNull, reason: reason);
  expect(side!.color, primary, reason: reason);
  expect(side.width, 1.5, reason: reason);
}

bool _isAppSelect(Widget widget) =>
    widget is AppSelect<String> ||
    widget is AppSelect<FecOverride> ||
    widget is AppSelect<CompressionOverride> ||
    widget is AppSelect<QosOverride>;

void _desktopTest(
  String description,
  Future<void> Function(WidgetTester tester) body,
) {
  testWidgets(
    description,
    body,
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}

void main() {
  _desktopTest(
    'General device field keeps one visible focus cue through mouse, Tab, '
    'reverse Tab, pointer leave, blur, and error',
    (tester) async {
      final stores = await _pumpSettings(tester);
      await _openCategory(tester, 'general');
      final strings = AppStrings.fromCode(_language);
      final device = _field(strings.deviceName);
      await tester.ensureVisible(device);
      await tester.pumpAndSettle();
      final primary = Theme.of(tester.element(device)).colorScheme.primary;

      expect(tester.widget<TextField>(device).textAlign, TextAlign.start);
      expect(_focusWithin(tester, device), isFalse);
      _expectNoRowFocusBorder(tester, device);
      expect(_focusedFieldFrameCount(tester, device, primary), 0);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(device));
      await tester.pumpAndSettle();
      expect(_focusWithin(tester, device), isFalse);
      _expectNoRowFocusBorder(tester, device);
      expect(_focusedFieldFrameCount(tester, device, primary), 0);

      await tester.tap(device);
      await tester.pumpAndSettle();
      expect(_focusWithin(tester, device), isTrue);
      expect(FocusManager.instance.primaryFocus, isNotNull);
      _expectSingleFieldCue(tester, device, primary);

      await mouse.moveTo(const Offset(2, 2));
      await tester.pumpAndSettle();
      expect(_focusWithin(tester, device), isTrue);
      _expectSingleFieldCue(tester, device, primary);

      await tester.tapAt(const Offset(860, 570));
      await tester.pumpAndSettle();
      expect(_focusWithin(tester, device), isFalse);
      _expectNoRowFocusBorder(tester, device);
      expect(_focusedFieldFrameCount(tester, device, primary), 0);

      await tester.tap(device);
      await tester.pumpAndSettle();
      final languageSelect = find.byKey(
        const ValueKey('settings-language-select'),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      for (var i = 0; i < 80 && !_focusWithin(tester, languageSelect); i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      expect(_focusWithin(tester, languageSelect), isTrue);
      expect(FocusManager.instance.primaryFocus, isNotNull);
      _expectSingleSelectCue(tester, languageSelect, primary);

      for (var i = 0; i < 80 && !_focusWithin(tester, device); i++) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();
      }
      expect(_focusWithin(tester, device), isTrue);
      expect(FocusManager.instance.primaryFocus, isNotNull);
      _expectSingleFieldCue(tester, device, primary);

      await tester.enterText(device, '');
      await tester.pump();
      final save = find.byKey(const Key('settings-save-button'));
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(device).decoration!.errorText,
        strings.settingsDeviceNameRequiredDraft,
      );
      if (!_focusWithin(tester, device)) {
        await tester.ensureVisible(device);
        await tester.tap(device);
        await tester.pumpAndSettle();
      }
      expect(_focusWithin(tester, device), isTrue);
      _expectSingleFieldCue(tester, device, primary, reason: 'device error');
      expect(stores.settingsStore.settings.deviceName, 'review-workstation');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  _desktopTest(
    'All settings categories keep one focus cue for every input and select',
    (tester) async {
      await _pumpSettings(tester, size: const Size(1280, 1000));
      final strings = AppStrings.fromCode(_language);
      final categories = [
        'general',
        'appearance',
        'accountNetwork',
        'advancedNetwork',
        'developer',
        'about',
      ];
      var totalFields = 0;
      var totalSelects = 0;
      var totalSwitches = 0;
      for (final category in categories) {
        await _openCategory(tester, category);
        final primary = Theme.of(tester.element(find.byType(SettingsPage)))
            .colorScheme
            .primary;
        final fields = find.byType(TextField);
        final fieldCount = fields.evaluate().length;
        for (var i = 0; i < fieldCount; i++) {
          final field = fields.at(i);
          await tester.ensureVisible(field);
          await tester.pumpAndSettle();
          await tester.tap(field);
          await tester.pumpAndSettle();
          expect(
            _focusWithin(tester, field),
            isTrue,
            reason: '$category TextField #$i must receive focus',
          );
          expect(
            tester.widget<TextField>(field).textAlign,
            TextAlign.start,
            reason: '$category TextField #$i must use start alignment',
          );
          _expectSingleFieldCue(
            tester,
            field,
            primary,
            reason: '$category TextField #$i',
          );
        }

        final selectElements = find
            .byWidgetPredicate(_isAppSelect)
            .evaluate()
            .toSet();
        final switchElements = find.byType(Switch).evaluate().toSet();
        final enabledSelects = <Element>{};
        for (final element in selectElements) {
          final select = find.byElementPredicate((e) => identical(e, element));
          final button = tester.widget<OutlinedButton>(
            find.descendant(of: select, matching: find.byType(OutlinedButton)),
          );
          if (button.onPressed != null) enabledSelects.add(element);
        }
        final enabledSwitches = <Element>{};
        for (final element in switchElements) {
          final toggle = find.byElementPredicate((e) => identical(e, element));
          if (tester.widget<Switch>(toggle).onChanged != null) {
            enabledSwitches.add(element);
          }
        }

        final fieldElements = find.byType(TextField).evaluate().toSet();
        totalFields += fieldElements.length;
        totalSelects += enabledSelects.length;
        totalSwitches += enabledSwitches.length;
        final seenFields = <Element>{};
        final seenSelects = <Element>{};
        final seenSwitches = <Element>{};
        if (fieldCount > 0) {
          await tester.tap(fields.first);
          await tester.pump();
        }
        for (var step = 0; step < 160; step++) {
          final focusContext = FocusManager.instance.primaryFocus?.context;
          if (focusContext is Element) {
            final focusedField = _nearestElementAncestor(
              focusContext,
              fieldElements,
            );
            final focusedSelect = _nearestElementAncestor(
              focusContext,
              selectElements,
            );
            final focusedSwitch = _nearestElementAncestor(
              focusContext,
              switchElements,
            );
            if (focusedField != null) {
              seenFields.add(focusedField);
              final field = find.byElementPredicate(
                (e) => identical(e, focusedField),
              );
              expect(
                tester.widget<TextField>(field).textAlign,
                TextAlign.start,
                reason: '$category Tab-focused TextField',
              );
              _expectSingleFieldCue(
                tester,
                field,
                primary,
                reason: '$category Tab-focused TextField',
              );
            } else if (focusedSelect != null) {
              seenSelects.add(focusedSelect);
              if (enabledSelects.contains(focusedSelect)) {
                final select = find.byElementPredicate(
                  (e) => identical(e, focusedSelect),
                );
                _expectSingleSelectCue(
                  tester,
                  select,
                  primary,
                  reason: '$category Tab-focused AppSelect',
                );
              }
            } else if (focusedSwitch != null) {
              seenSwitches.add(focusedSwitch);
              if (enabledSwitches.contains(focusedSwitch)) {
                final toggle = find.byElementPredicate(
                  (e) => identical(e, focusedSwitch),
                );
                _expectNoRowFocusBorder(
                  tester,
                  toggle,
                  reason: '$category Tab-focused Switch',
                );
              }
            }
          }
          if (seenFields.length == fieldElements.length &&
              seenSelects.containsAll(enabledSelects) &&
              seenSwitches.containsAll(enabledSwitches)) {
            break;
          }
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
        }
        expect(
          seenFields.length,
          fieldElements.length,
          reason: '$category must Tab through all text fields',
        );
        expect(
          seenSelects.containsAll(enabledSelects),
          isTrue,
          reason: '$category must Tab through all enabled selects',
        );
        expect(
          seenSwitches.containsAll(enabledSwitches),
          isTrue,
          reason: '$category must Tab through all enabled switches',
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: category);
      }

      expect(totalFields, greaterThanOrEqualTo(11));
      expect(totalSelects, greaterThanOrEqualTo(6));
      expect(totalSwitches, greaterThanOrEqualTo(2));

      // Advanced MTU validation error keeps one focus cue on the field.
      await _openCategory(tester, 'advancedNetwork');
      final mtu = _field(strings.mtu);
      await tester.ensureVisible(mtu);
      await tester.tap(mtu);
      await tester.pumpAndSettle();
      await tester.enterText(mtu, 'not-a-number');
      await tester.pump();
      final save = find.byKey(const Key('settings-save-button'));
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(mtu).decoration!.errorText, isNotNull);
      if (!_focusWithin(tester, mtu)) {
        await tester.ensureVisible(mtu);
        await tester.tap(mtu);
        await tester.pumpAndSettle();
      }
      final advancedPrimary = Theme.of(tester.element(mtu)).colorScheme.primary;
      _expectSingleFieldCue(
        tester,
        mtu,
        advancedPrimary,
        reason: 'advanced MTU error',
      );

      // Read-only preference values keep their end alignment; only editors
      // moved to the shared directional start alignment.
      await _openCategory(tester, 'accountNetwork');
      final readOnlyValue = tester.widget<Text>(
        find.text(strings.changeCredential),
      );
      expect(readOnlyValue.textAlign, TextAlign.end);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  _desktopTest(
    'Clickable rows retain own focus outline while sub-buttons do not inherit '
    'a row outline',
    (tester) async {
      await _pumpSettings(tester);
      final strings = AppStrings.fromCode(_language);
      await _openCategory(tester, 'accountNetwork');
      final primary = Theme.of(tester.element(find.byType(SettingsPage)))
          .colorScheme
          .primary;
      final credentialLabel = find.text(strings.credentialSectionTitle);
      final credentialRow = find
          .ancestor(of: credentialLabel, matching: find.byType(InkWell))
          .first;
      final inkWell = tester.widget<InkWell>(credentialRow);
      expect(inkWell.canRequestFocus, isTrue);
      inkWell.focusNode!.requestFocus();
      await tester.pumpAndSettle();
      final rowMaterial = tester.widget<Material>(
        find.ancestor(of: credentialRow, matching: find.byType(Material)).first,
      );
      final shape = rowMaterial.shape! as RoundedRectangleBorder;
      expect(shape.side.color, primary);
      expect(shape.side.width, 1.5);

      await _openCategory(tester, 'developer');
      final copyPath = find.widgetWithText(OutlinedButton, '复制路径').first;
      await tester.ensureVisible(copyPath);
      await tester.pumpAndSettle();
      final url = _field(strings.diagnosticsUrl);
      await tester.ensureVisible(url);
      await tester.tap(url);
      await tester.pumpAndSettle();
      for (var i = 0; i < 50 && !_focusWithin(tester, copyPath); i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      expect(_focusWithin(tester, copyPath), isTrue);
      _expectNoRowFocusBorder(
        tester,
        copyPath,
        reason: 'developer path copy sub-button',
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  _desktopTest(
    'Disabled startup switch has no row focus outline and does not take focus',
    (tester) async {
      final registration = _PendingStartupRegistration();
      await _pumpSettings(tester, startupRegistration: registration);
      await _openCategory(tester, 'general');
      final toggle = find.byKey(
        const ValueKey('settings-start-at-login-switch'),
      );
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(toggle).onChanged, isNull);
      _expectNoRowFocusBorder(
        tester,
        toggle,
        reason: 'disabled startup switch',
      );
      await tester.tap(toggle, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(_focusWithin(tester, toggle), isFalse);
      _expectNoRowFocusBorder(
        tester,
        toggle,
        reason: 'disabled startup switch after tap',
      );
      final startupRow = find
          .ancestor(of: toggle, matching: find.byType(InkWell))
          .first;
      expect(
        tester.widget<InkWell>(startupRow).focusNode!.hasPrimaryFocus,
        isFalse,
      );
      registration.pending.complete(false);
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(toggle).onChanged, isNotNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  _desktopTest(
    'Narrow 680x500 at 200 percent keeps the focused device field reachable '
    'with one cue and start alignment',
    (tester) async {
      await _pumpSettings(tester, size: const Size(680, 500), textScale: 2);
      await _openCategory(tester, 'general');
      final strings = AppStrings.fromCode(_language);
      final device = _field(strings.deviceName);
      await tester.ensureVisible(device);
      await tester.pumpAndSettle();
      await tester.tap(device);
      await tester.pumpAndSettle();
      expect(_focusWithin(tester, device), isTrue);
      expect(tester.widget<TextField>(device).textAlign, TextAlign.start);
      final primary = Theme.of(tester.element(device)).colorScheme.primary;
      _expectSingleFieldCue(tester, device, primary);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  _desktopTest(
    'Compact settings keeps Escape back shortcut and restores category focus '
    'after editing a field',
    (tester) async {
      await _pumpSettings(tester, size: const Size(751, 617));
      final strings = AppStrings.fromCode(_language);
      final card = find.byKey(const ValueKey('settings-category-card-general'));
      await tester.ensureVisible(card);
      await tester.tap(card);
      await tester.pumpAndSettle();
      final device = _field(strings.deviceName);
      await tester.ensureVisible(device);
      await tester.tap(device);
      await tester.pumpAndSettle();
      expect(_focusWithin(tester, device), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('settings-category-card-general')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('settings-category-back')), findsNothing);
      expect(
        _focusWithin(
          tester,
          find.byKey(const ValueKey('settings-category-card-general')),
        ),
        isTrue,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  _desktopTest(
    'Account username editor keeps a single start-aligned focus cue',
    (tester) async {
      await _pumpSettings(tester, signedIn: true);
      await _openCategory(tester, 'accountNetwork');
      final username = find.byKey(const ValueKey('settings-username-field'));
      await tester.ensureVisible(username);
      await tester.pumpAndSettle();
      await tester.tap(username);
      await tester.pumpAndSettle();
      expect(_focusWithin(tester, username), isTrue);
      expect(tester.widget<TextField>(username).textAlign, TextAlign.start);
      final primary = Theme.of(tester.element(username)).colorScheme.primary;
      _expectSingleFieldCue(tester, username, primary, reason: 'username');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  _desktopTest(
    'Wide desktop field column matches select width and text start',
    (tester) async {
      await _pumpSettings(tester, size: const Size(1280, 800));
      await _openCategory(tester, 'general');
      final strings = AppStrings.fromCode(_language);
      final device = _field(strings.deviceName);
      final language = find.byKey(const ValueKey('settings-language-select'));
      final languageButton = find.descendant(
        of: language,
        matching: find.byType(OutlinedButton),
      );
      final deviceEditable = find
          .descendant(of: device, matching: find.byType(EditableText))
          .first;
      final selectLabel = find.descendant(
        of: language,
        matching: find.text(strings.languageLabel(_language)),
      );
      final deviceRect = tester.getRect(device);
      final languageRect = tester.getRect(languageButton);
      expect(deviceRect.left, closeTo(languageRect.left, 1));
      expect(deviceRect.right, closeTo(languageRect.right, 1));
      expect(
        tester.getRect(deviceEditable).left,
        closeTo(tester.getRect(selectLabel).left, 1),
      );
      expect(tester.widget<TextField>(device).textAlign, TextAlign.start);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
