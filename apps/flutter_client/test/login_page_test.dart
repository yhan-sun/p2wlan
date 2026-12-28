import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart';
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
import 'package:p2wlan_flutter_client/features/auth/login_errors.dart';
import 'package:p2wlan_flutter_client/features/auth/login_page.dart';
import 'package:p2wlan_flutter_client/shared/widgets/windows_window_controls.dart';

void main() {
  testWidgets(
    'login keeps account controls reachable in a narrow window at 200%',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final stores = (await tester.runAsync(_makeStores))!;
      addTearDown(stores.dispose);
      await _pumpLogin(
        tester,
        stores,
        textScale: 2,
        capabilities: PlatformCapabilities.fromPlatform('android'),
      );
      for (final key in [
        'login-server',
        'login-identifier',
        'login-password',
      ]) {
        final finder = find.byKey(ValueKey(key));
        await tester.ensureVisible(finder);
        final field = tester.widget<TextField>(finder);
        expect(field.autocorrect, isFalse);
        expect(field.enableSuggestions, isFalse);
        expect(tester.getTopLeft(finder).dx, greaterThanOrEqualTo(0));
        expect(tester.getBottomRight(finder).dx, lessThanOrEqualTo(320));
      }
      final submit = find.text('Sign in');
      await tester.ensureVisible(submit);
      await tester.pumpAndSettle();
      await tester.tap(submit);
      await tester.pumpAndSettle();
      expect(find.text('Server address required'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('reduced motion login resizes without losing draft or focus', (
    tester,
  ) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    await tester.binding.setSurfaceSize(const Size(820, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pumpLogin(tester, stores, disableAnimations: true);
    final identifier = find.byKey(const ValueKey('login-identifier'));
    await tester.enterText(identifier, 'my-account');
    await tester.pumpAndSettle();
    await tester.binding.setSurfaceSize(const Size(320, 640));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final field = tester.widget<TextField>(identifier);
    expect(field.controller!.text, 'my-account');
    expect(field.focusNode!.hasFocus, isTrue);
    await tester.binding.setSurfaceSize(const Size(820, 600));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.widget<TextField>(identifier).focusNode!.hasFocus, isTrue);
    await _pumpLogin(tester, stores, disableAnimations: false);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(identifier).controller!.text, 'my-account');
    expect(tester.widget<TextField>(identifier).focusNode!.hasFocus, isTrue);
    await _pumpLogin(tester, stores, disableAnimations: true);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(identifier).controller!.text, 'my-account');
    expect(tester.widget<TextField>(identifier).focusNode!.hasFocus, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Login page uses dark surfaces in dark theme', (tester) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeMode.dark,
        home: AppStringsScope(
          strings: AppStrings.fromCode(
            stores.settingsStore.settings.languageCode,
          ),
          child: LoginPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            onAuthenticated: () {},
          ),
        ),
      ),
    );

    final solidColors = [
      ...tester
          .widgetList<ColoredBox>(find.byType(ColoredBox))
          .map((box) => box.color)
          .whereType<Color>(),
      ...tester
          .widgetList<DecoratedBox>(find.byType(DecoratedBox))
          .map((box) => box.decoration)
          .whereType<BoxDecoration>()
          .map((decoration) => decoration.color)
          .whereType<Color>(),
    ];
    final inputDecorations = tester
        .widgetList<InputDecorator>(find.byType(InputDecorator))
        .map((decorator) => decorator.decoration);

    // Compact login paints a flat neutral workspace (no card/frame); field
    // surfaces still follow the dark semantic theme.
    expect(solidColors, contains(AppTokens.colorDarkBg));
    expect(solidColors, isNot(contains(AppTokens.colorDesktopCanvas)));
    expect(inputDecorations, hasLength(3));
    expect(
      inputDecorations.map((decoration) => decoration.fillColor),
      everyElement(AppTokens.colorDarkSurface),
    );
  });

  testWidgets('first launch keeps the required server field visible', (
    tester,
  ) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);

    await _pumpLogin(tester, stores);

    expect(find.text('Email or username'), findsOneWidget);
    expect(find.text('Password'), findsOneWidget);
    expect(find.text('Sign in'), findsOneWidget);
    expect(find.text("Don't have an account? Create one"), findsOneWidget);
    expect(find.text('Advanced options'), findsNothing);
    expect(find.text('Server address (required)'), findsOneWidget);
    expect(find.text('Continue in manual / offline mode'), findsNothing);
  });

  testWidgets('login mode changes never retain contradictory button labels', (
    tester,
  ) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    await _pumpLogin(tester, stores);
    final create = find.text("Don't have an account? Create one");
    await tester.ensureVisible(create);
    await tester.pumpAndSettle();
    await tester.tap(create);
    await tester.pump();
    final strings = AppStrings.fromCode('en');
    expect(find.text(strings.createAccount), findsOneWidget);
    expect(find.text(strings.signIn), findsNothing);
    expect(find.text(strings.noAccountYet), findsNothing);
    final back = find.text(strings.alreadyHaveAccount);
    expect(back, findsOneWidget);
    await tester.ensureVisible(back);
    await tester.tap(back);
    await tester.pump();
    expect(find.text(strings.signIn), findsOneWidget);
    expect(find.text(strings.createAccount), findsNothing);
    expect(find.text(strings.alreadyHaveAccount), findsNothing);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('sign in requires an explicitly configured control server', (
    tester,
  ) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    final fake = _FakeControlApi();

    await _pumpLogin(tester, stores, controlApi: fake);
    await tester.enterText(
      find.byKey(const ValueKey('login-identifier')),
      'a@example.com',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-password')),
      'secret123',
    );
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();

    expect(fake.authenticateCalls, 0);
    expect(find.text('Server address required'), findsOneWidget);
    expect(
      find.textContaining('Enter a server address and sign in'),
      findsWidgets,
    );
  });

  testWidgets('saved custom server is indicated and used', (tester) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    final fake = _FakeControlApi();
    await tester.runAsync(
      () => stores.settingsStore.updateSettings(
        stores.settingsStore.settings.copyWith(
          controlServer: 'https://custom.example.com',
        ),
      ),
    );

    await _pumpLogin(tester, stores, controlApi: fake);

    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('login-server')))
          .controller!
          .text,
      'https://custom.example.com',
    );

    await tester.enterText(
      find.byKey(const ValueKey('login-identifier')),
      'a@example.com',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-password')),
      'secret123',
    );
    await tester.tap(find.text('Sign in'));
    await _waitFor(tester, () => fake.authenticateCalls == 1);

    expect(fake.lastControlServer, 'https://custom.example.com');
  });

  testWidgets('register switch keeps email and uses newPassword hint', (
    tester,
  ) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);

    await _pumpLogin(tester, stores);
    await tester.enterText(
      find.byKey(const ValueKey('login-identifier')),
      'a@example.com',
    );
    final password = find.byKey(const ValueKey('login-password'));
    await tester.enterText(password, 'existing-password');
    await tester.tap(find.byTooltip('Show password'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(password).obscureText, isFalse);
    await tester.tap(find.text("Don't have an account? Create one"));
    await tester.pumpAndSettle();

    expect(find.text('Create account'), findsOneWidget);
    expect(tester.widget<TextField>(password).controller!.text, isEmpty);
    expect(tester.widget<TextField>(password).obscureText, isTrue);
    expect(find.text('Already have an account? Sign in'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('login-password')))
          .autofillHints,
      contains(AutofillHints.newPassword),
    );

    await tester.tap(find.text('Already have an account? Sign in'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('login-identifier')))
          .controller!
          .text,
      'a@example.com',
    );
  });

  for (final reduced in [false, true]) {
    testWidgets(
      'pending registration shows the receipt without signing in (reduced: $reduced)',
      (tester) async {
        final stores = (await tester.runAsync(_makeStores))!;
        addTearDown(stores.dispose);
        const receipt = RegistrationPending(
          'req-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
        );
        final api = _FakeControlApi(error: receipt);
        addTearDown(api.close);
        var authenticated = false;
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 640);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await _pumpLogin(
          tester,
          stores,
          controlApi: api,
          controlServer: 'https://control.example.test',
          onAuthenticated: () => authenticated = true,
          textScale: 1.5,
          disableAnimations: reduced,
        );
        final switchMode = find.text("Don't have an account? Create one");
        await tester.ensureVisible(switchMode);
        await tester.pumpAndSettle();
        await tester.tap(switchMode);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('login-identifier')),
          'new@example.test',
        );
        final password = find.byKey(const ValueKey('login-password'));
        await tester.enterText(password, 'fixture-password');
        final create = find.text('Create account');
        await tester.ensureVisible(create);
        await tester.pumpAndSettle();
        await tester.tap(create);
        await tester.pumpAndSettle();

        expect(api.lastMode, AuthMode.register);
        expect(find.text('Application submitted'), findsOneWidget);
        final route = ModalRoute.of(tester.element(find.byType(AlertDialog)))!;
        final expectedDuration = reduced
            ? Duration.zero
            : AppTokens.durationNavigation;
        expect(route.transitionDuration, expectedDuration);
        // Flutter DialogRoute uses the same duration in both directions.
        expect(route.reverseTransitionDuration, expectedDuration);
        expect(find.text(receipt.applicationId), findsOneWidget);
        expect(find.text(receipt.approvalCode), findsOneWidget);
        expect(stores.settingsStore.settings.authToken, isEmpty);
        expect(authenticated, isFalse);
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Done'));
        await tester.pumpAndSettle();
        expect(find.text('Sign in'), findsOneWidget);
        expect(tester.widget<TextField>(password).controller!.text, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('password visibility toggles with tooltip', (tester) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);

    await _pumpLogin(tester, stores);
    final passwordField = find.byKey(const ValueKey('login-password'));
    expect(tester.widget<TextField>(passwordField).obscureText, isTrue);

    await tester.tap(find.byIcon(Icons.visibility_outlined));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(passwordField).obscureText, isFalse);
    expect(find.byTooltip('Hide password'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.visibility_off_outlined));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(passwordField).obscureText, isTrue);
    expect(find.byTooltip('Show password'), findsOneWidget);
  });

  testWidgets('desktop platforms get local-node subtitle copy', (tester) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);

    await _pumpLogin(
      tester,
      stores,
      capabilities: PlatformCapabilities.fromPlatform('macos'),
    );

    expect(
      find.text('Sign in to connect this device to your P2WLAN network.'),
      findsOneWidget,
    );
    expect(find.textContaining('view and manage'), findsNothing);
    expect(find.textContaining('TUN'), findsNothing);
  });

  testWidgets('iOS keeps the remote-management subtitle copy', (tester) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);

    await _pumpLogin(
      tester,
      stores,
      capabilities: PlatformCapabilities.fromPlatform('ios'),
    );

    expect(
      find.text('Sign in to view and manage your P2WLAN network and devices.'),
      findsOneWidget,
    );
    expect(find.textContaining('TUN'), findsNothing);
  });

  testWidgets('English UI shows English text for Chinese API errors', (
    tester,
  ) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    final fake = _FakeControlApi(error: const ControlApiException('邮箱或密码错误'));

    await _pumpLogin(
      tester,
      stores,
      controlApi: fake,
      controlServer: 'https://control.example.com',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-identifier')),
      'a@example.com',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-password')),
      'secret123',
    );
    await tester.tap(find.text('Sign in'));
    await _waitFor(tester, () => fake.authenticateCalls == 1);
    await tester.pumpAndSettle();

    expect(find.text('Sign in failed'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    expect(find.text('Incorrect email or password.'), findsOneWidget);
    expect(find.textContaining('邮箱'), findsNothing);
  });

  testWidgets('desktop credential rejection is inline and ready to correct', (
    tester,
  ) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    final api = _FakeControlApi(
      error: const ControlApiException(
        'fixture rejection',
        code: ControlApiErrorCode.authentication,
      ),
    );
    await _pumpLogin(
      tester,
      stores,
      controlApi: api,
      platform: TargetPlatform.macOS,
      controlServer: 'https://control.example.com',
    );
    final password = find.byKey(const ValueKey('login-password'));
    final signIn = find.text('Sign in');
    await tester.enterText(
      find.byKey(const ValueKey('login-identifier')),
      'demo@example.com',
    );
    await tester.enterText(password, 'wrong-pass');
    await tester.tap(find.byTooltip('Show password'));
    await tester.pumpAndSettle();
    await tester.tap(signIn);
    await tester.pumpAndSettle();
    final message = find.text('Incorrect email or password.');
    expect(
      tester.getTopLeft(message).dy,
      greaterThan(tester.getBottomLeft(password).dy),
    );
    expect(
      tester.getBottomLeft(message).dy,
      lessThan(tester.getTopLeft(signIn).dy),
    );
    final field = tester.widget<TextField>(password);
    expect(field.obscureText, isTrue);
    expect(field.focusNode!.hasFocus, isTrue);
    expect(
      field.controller!.selection,
      const TextSelection(baseOffset: 0, extentOffset: 10),
    );
    await tester.enterText(password, 'new-password');
    await tester.pumpAndSettle();
    expect(message, findsNothing);
  });

  testWidgets('late rejection from a replaced login scope is ignored', (
    tester,
  ) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    final api = _FakeControlApi(completer: Completer<AuthSession>());
    await _pumpLogin(
      tester,
      stores,
      controlApi: api,
      controlServer: 'https://control.example.com',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-identifier')),
      'demo@example.com',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-password')),
      'fixture-password',
    );
    await tester.tap(find.text('Sign in'));
    await tester.pump();
    await tester.runAsync(
      () => stores.settingsStore.updateSettings(
        stores.settingsStore.settings.copyWith(
          controlServer: 'https://next.example.com',
        ),
      ),
    );
    api.completer!.completeError(
      const ControlApiException(
        'fixture error',
        code: ControlApiErrorCode.authentication,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Incorrect email or password.'), findsNothing);
    expect(find.text('Sign in'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('network failures map to reachability message', (tester) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    final fake = _FakeControlApi(
      error: const ControlApiException('无法连接控制服务器：无法连接'),
    );

    await _pumpLogin(
      tester,
      stores,
      controlApi: fake,
      controlServer: 'https://control.example.com',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-identifier')),
      'a@example.com',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-password')),
      'secret123',
    );
    await tester.tap(find.text('Sign in'));
    await _waitFor(tester, () => fake.authenticateCalls == 1);
    await tester.pumpAndSettle();

    expect(find.text('Cannot reach control server'), findsOneWidget);
    expect(
      find.text('Check your network or the self-hosted server address.'),
      findsOneWidget,
    );
    expect(find.textContaining('无法连接'), findsNothing);
  });

  testWidgets('unknown errors never surface raw exception text', (
    tester,
  ) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    final fake = _FakeControlApi(error: Exception('Something broke'));

    await _pumpLogin(
      tester,
      stores,
      controlApi: fake,
      controlServer: 'https://control.example.com',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-identifier')),
      'a@example.com',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-password')),
      'secret123',
    );
    await tester.tap(find.text('Sign in'));
    await _waitFor(tester, () => fake.authenticateCalls == 1);
    await tester.pumpAndSettle();

    expect(find.text('Sign in failed. Please try again.'), findsOneWidget);
    expect(find.textContaining('Something broke'), findsNothing);
  });

  testWidgets('client-side validation blocks empty email and short password', (
    tester,
  ) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    final fake = _FakeControlApi();

    await _pumpLogin(
      tester,
      stores,
      controlApi: fake,
      controlServer: 'https://control.example.com',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-identifier')),
      'a@example.com',
    );
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(find.text('Password must be at least 6 characters'), findsOneWidget);
    expect(fake.authenticateCalls, 0);

    await tester.enterText(find.byKey(const ValueKey('login-identifier')), '');
    await tester.enterText(
      find.byKey(const ValueKey('login-password')),
      'secret123',
    );
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(find.text('Enter your email or username'), findsOneWidget);
    expect(fake.authenticateCalls, 0);
  });

  testWidgets('Chinese UI shows Chinese auth error', (tester) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    final fake = _FakeControlApi(error: const ControlApiException('邮箱或密码错误'));

    await _pumpLogin(
      tester,
      stores,
      controlApi: fake,
      controlServer: 'https://control.example.com',
      languageCode: 'zh-Hans',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-identifier')),
      'a@example.com',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-password')),
      'secret123',
    );
    await tester.tap(find.text('登录'));
    await _waitFor(tester, () => fake.authenticateCalls == 1);
    await tester.pumpAndSettle();

    expect(find.text('邮箱或密码不正确。'), findsOneWidget);
  });

  testWidgets('successful sign in saves session without rendering the token', (
    tester,
  ) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    var authenticated = 0;
    final fake = _FakeControlApi(
      session: const AuthSession(
        token: 'test-token',
        controlServer: 'https://cs.example.com',
        user: {'email': 'account@example.com', 'username': 'pyu'},
      ),
    );

    await _pumpLogin(
      tester,
      stores,
      controlApi: fake,
      controlServer: 'https://control.example.com',
      onAuthenticated: () {
        authenticated += 1;
      },
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-identifier')),
      'a@example.com',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-password')),
      'secret123',
    );
    await tester.tap(find.text('Sign in'));
    await _waitFor(tester, () => authenticated == 1);
    await tester.pumpAndSettle();

    final settings = stores.settingsStore.settings;
    expect(settings.authToken, 'test-token');
    expect(settings.controlServer, 'https://cs.example.com');
    expect(settings.accountEmail, 'account@example.com');
    expect(settings.accountUsername, 'pyu');
    expect(settings.toJson(), isNot(contains('manualMode')));
    expect(authenticated, 1);
    expect(find.textContaining('test-token'), findsNothing);
  });

  testWidgets('no offline action can authenticate an unconfigured client', (
    tester,
  ) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    final fake = _FakeControlApi();
    var authenticated = 0;
    await _pumpLogin(
      tester,
      stores,
      controlApi: fake,
      onAuthenticated: () => authenticated += 1,
    );
    expect(find.text('Continue in manual / offline mode'), findsNothing);
    expect(find.text('Advanced options'), findsNothing);
    expect(find.byIcon(Icons.offline_bolt_outlined), findsNothing);
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(find.text('Server address required'), findsOneWidget);
    expect(fake.authenticateCalls, 0);
    expect(authenticated, 0);
    expect(stores.settingsStore.settings.authToken, isEmpty);
  });

  testWidgets('duplicate taps do not submit twice', (tester) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    final fake = _FakeControlApi(completer: Completer<AuthSession>());
    var authenticated = 0;

    await _pumpLogin(
      tester,
      stores,
      controlApi: fake,
      controlServer: 'https://control.example.com',
      onAuthenticated: () {
        authenticated += 1;
      },
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-identifier')),
      'a@example.com',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-password')),
      'secret123',
    );
    await tester.tap(find.text('Sign in'));
    await tester.pump();

    final button = tester.widget<FilledButton>(
      find.ancestor(
        of: find.text('Signing in...'),
        matching: find.byType(FilledButton),
      ),
    );
    expect(button.onPressed, isNull);
    await tester.tap(find.byType(FilledButton), warnIfMissed: false);
    await tester.pump();
    expect(fake.authenticateCalls, 1);

    fake.completer!.complete(
      const AuthSession(
        token: 'test-token',
        controlServer: 'https://control.example.com',
      ),
    );
    await _waitFor(tester, () => authenticated == 1);
    await tester.pump();
    expect(fake.authenticateCalls, 1);
  });

  testWidgets('login error keeps the submit button in the same vertical slot', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    final fake = _FakeControlApi(
      error: const ControlApiException('请求过于频繁，请稍后再试'),
    );

    await _pumpLogin(
      tester,
      stores,
      controlApi: fake,
      controlServer: 'https://control.example.com',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-identifier')),
      'pyu',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-password')),
      'secret123',
    );
    final before = tester.getTopLeft(find.byType(FilledButton)).dy;
    await tester.tap(find.text('Sign in'));
    await _waitFor(tester, () => fake.authenticateCalls == 1);
    await tester.pumpAndSettle();

    final after = tester.getTopLeft(find.byType(FilledButton)).dy;
    expect(after, before);
    expect(
      find.text('Too many attempts. Please try again later.'),
      findsOneWidget,
    );
  });

  testWidgets('disposing the page mid-submit does not throw', (tester) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    final fake = _FakeControlApi(completer: Completer<AuthSession>());

    await _pumpLogin(
      tester,
      stores,
      controlApi: fake,
      controlServer: 'https://control.example.com',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-identifier')),
      'a@example.com',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-password')),
      'secret123',
    );
    await tester.tap(find.text('Sign in'));
    await tester.pump();

    await tester.pumpWidget(const SizedBox.shrink());
    fake.completer!.complete(
      const AuthSession(
        token: 'test-token',
        controlServer: 'https://control.example.com',
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
  });

  testWidgets('invalid custom control server is rejected before authenticate', (
    tester,
  ) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    final fake = _FakeControlApi();

    await _pumpLogin(tester, stores, controlApi: fake);
    await _enterInvalidServerAndSubmit(tester, 'abc.com');
    expect(find.text('Invalid control server address'), findsOneWidget);
    expect(
      find.text(
        'Enter a complete HTTP or HTTPS URL, for example https://example.com',
      ),
      findsOneWidget,
    );
    expect(fake.authenticateCalls, 0);

    await _enterInvalidServerAndSubmit(tester, 'ftp://example.com');
    expect(find.text('Invalid control server address'), findsOneWidget);
    expect(fake.authenticateCalls, 0);
  });

  testWidgets(
    'login persistence failure stays on the configured sign-in page',
    (tester) async {
      final tempDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('p2wlan_login_test_'),
      );
      addTearDown(() {
        tempDir?.deleteSync(recursive: true);
      });
      final settingsStore = SettingsStore(
        settingsFile: File('${tempDir!.path}/settings.json'),
        tokenRepository: _ThrowingTokenRepository(),
      );
      await tester.runAsync(settingsStore.load);
      final diagnosticsApi = _OfflineDiagnosticsApi();
      final statusStore = StatusStore(
        settingsStore: settingsStore,
        diagnosticsApi: diagnosticsApi,
        daemonController: _FakeDaemonController(diagnosticsApi),
      );
      addTearDown(() {
        statusStore.dispose();
        settingsStore.dispose();
      });
      var authenticated = 0;

      await _pumpLogin(
        tester,
        _Stores(tempDir, settingsStore, statusStore),
        controlServer: 'https://control.example.com',
        controlApi: _FakeControlApi(),
        onAuthenticated: () {
          authenticated += 1;
        },
      );
      await tester.enterText(
        find.byKey(const ValueKey('login-identifier')),
        'a@example.com',
      );
      await tester.enterText(
        find.byKey(const ValueKey('login-password')),
        'secret123',
      );
      await tester.tap(find.text('Sign in'));
      await _waitFor(
        tester,
        () => find
            .text('Sign in failed. Please try again.')
            .evaluate()
            .isNotEmpty,
      );
      expect(authenticated, 0);
      expect(find.textContaining('token write failed'), findsNothing);
      expect(find.text('Continue in manual / offline mode'), findsNothing);
      expect(find.byKey(const ValueKey('login-server')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('account Next focuses password and password Done submits once', (
    tester,
  ) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    final fake = _FakeControlApi();
    var authenticated = false;
    await _pumpLogin(
      tester,
      stores,
      controlApi: fake,
      controlServer: 'https://control.example.com',
      onAuthenticated: () => authenticated = true,
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-identifier')),
      'account',
    );
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pump();
    final password = tester.widget<TextField>(
      find.byKey(const ValueKey('login-password')),
    );
    expect(password.focusNode!.hasFocus, isTrue);
    expect(fake.authenticateCalls, 0);
    await tester.enterText(
      find.byKey(const ValueKey('login-password')),
      'secret123',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _waitFor(tester, () => authenticated);
    await tester.pumpAndSettle();
    expect(fake.lastEmail, 'account');
  });

  testWidgets('validation stays beside the field and focuses the first error', (
    tester,
  ) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    await _pumpLogin(
      tester,
      stores,
      controlServer: 'https://control.example.com',
    );
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    final identifier = tester.widget<TextField>(
      find.byKey(const ValueKey('login-identifier')),
    );
    expect(identifier.decoration!.errorText, 'Enter your email or username');
    expect(identifier.focusNode!.hasFocus, isTrue);
    await tester.pump(const Duration(seconds: 10));
    expect(find.text('Enter your email or username'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('login-identifier')),
      'account',
    );
    await tester.pump();
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('login-identifier')))
          .decoration!
          .errorText,
      isNull,
    );
  });

  testWidgets(
    'small-screen sign-in failure scrolls into view with large text',
    (tester) async {
      final stores = (await tester.runAsync(_makeStores))!;
      addTearDown(stores.dispose);
      await tester.binding.setSurfaceSize(const Size(320, 568));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final api = _FakeControlApi(
        error: const ControlApiException('无法连接控制服务器：无法连接'),
      );
      await _pumpLogin(
        tester,
        stores,
        controlApi: api,
        controlServer: 'https://control.example.com',
        textScale: 1.5,
      );
      await tester.enterText(
        find.byKey(const ValueKey('login-identifier')),
        'demo@example.com',
      );
      await tester.enterText(
        find.byKey(const ValueKey('login-password')),
        'example-password',
      );
      final submit = find.text('Sign in');
      await tester.ensureVisible(submit);
      await tester.pumpAndSettle();
      await tester.tap(submit);
      await _waitFor(
        tester,
        () => find.text('Cannot reach control server').evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      final message = find.text(
        'Check your network or the self-hosted server address.',
      );
      expect(tester.getBottomLeft(message).dy, lessThanOrEqualTo(568));
      expect(
        tester.getTopLeft(find.text('Cannot reach control server')).dy,
        greaterThanOrEqualTo(0),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('reauthentication prefills the known identity and can cancel', (
    tester,
  ) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    await tester.runAsync(
      () => stores.settingsStore.updateSettings(
        stores.settingsStore.settings.copyWith(
          accountUsername: 'saved-account',
          accountEmail: 'saved@example.com',
        ),
      ),
    );
    var cancellations = 0;
    await _pumpLogin(
      tester,
      stores,
      isReauthentication: true,
      onCancel: () => cancellations++,
    );
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('login-identifier')))
          .controller!
          .text,
      'saved-account',
    );
    expect(find.text("Don't have an account? Create one"), findsNothing);
    await tester.tap(find.byKey(const ValueKey('login-cancel')));
    expect(cancellations, 1);
  });

  testWidgets('switching accounts does not reuse the previous username', (
    tester,
  ) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    await tester.runAsync(
      () => stores.settingsStore.updateSettings(
        stores.settingsStore.settings.copyWith(
          accountEmail: 'previous@example.com',
          accountUsername: 'previous-account',
        ),
      ),
    );
    var authenticated = false;
    await _pumpLogin(
      tester,
      stores,
      controlApi: _FakeControlApi(),
      controlServer: 'https://control.example.com',
      onAuthenticated: () => authenticated = true,
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-identifier')),
      'next@example.com',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-password')),
      'secret123',
    );
    await tester.tap(find.text('Sign in'));
    await _waitFor(tester, () => authenticated);
    expect(stores.settingsStore.settings.accountEmail, 'next@example.com');
    expect(stores.settingsStore.settings.accountUsername, isEmpty);
  });

  testWidgets('reauthentication disables cancellation while submitting', (
    tester,
  ) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    final fake = _FakeControlApi(completer: Completer<AuthSession>());
    await _pumpLogin(
      tester,
      stores,
      controlApi: fake,
      controlServer: 'https://control.example.com',
      isReauthentication: true,
      onCancel: () {},
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-identifier')),
      'account',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-password')),
      'secret123',
    );
    await tester.tap(find.text('Sign in'));
    await tester.pump();
    expect(
      tester
          .widget<TextButton>(find.byKey(const ValueKey('login-cancel')))
          .onPressed,
      isNull,
    );
    expect(tester.widget<PopScope>(find.byType(PopScope)).canPop, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    fake.completer!.complete(
      const AuthSession(
        token: 'late-token',
        controlServer: 'https://control.example.com',
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    expect(stores.settingsStore.settings.authToken, isEmpty);
  });

  for (final language in ['en', 'zh-Hans']) {
    testWidgets(
      'credential recovery failure explains sign in again in $language',
      (tester) async {
        final stores = (await tester.runAsync(_makeStores))!;
        addTearDown(stores.dispose);
        final fake = _FakeControlApi(
          error: SettingsCredentialRestoreException(
            StateError('private save detail'),
            StateError('private restore detail'),
          ),
        );
        await _pumpLogin(
          tester,
          stores,
          controlApi: fake,
          controlServer: 'https://control.example.com',
          languageCode: language,
        );
        await tester.enterText(
          find.byKey(const ValueKey('login-identifier')),
          'demo@example.com',
        );
        await tester.enterText(
          find.byKey(const ValueKey('login-password')),
          'demo-password',
        );
        final submit = find.text(AppStrings.fromCode(language).signIn);
        await tester.ensureVisible(submit);
        await tester.tap(submit);
        await tester.pumpAndSettle();
        expect(
          find.text(
            language == 'en'
                ? 'Settings could not be saved and your sign-in credential could not be restored. Sign in again before reconnecting.'
                : '配置保存失败，登录凭据未能恢复，请重新登录后再连接。',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('private restore detail'), findsNothing);
        expect(
          tester
              .widget<TextField>(find.byKey(const ValueKey('login-identifier')))
              .controller!
              .text,
          'demo@example.com',
        );
      },
    );
  }

  for (final size in const [Size(390, 844), Size(700, 1000), Size(1280, 900)]) {
    testWidgets('layout fits ${size.width.toInt()}x${size.height.toInt()}', (
      tester,
    ) async {
      final stores = (await tester.runAsync(_makeStores))!;
      addTearDown(stores.dispose);

      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await _pumpLogin(
        tester,
        stores,
        capabilities: PlatformCapabilities.fromPlatform('macos'),
      );
      expect(tester.takeException(), isNull);

      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'layout fits 360x640 dark with 1.5x text scale and error banner',
    (tester) async {
      final stores = (await tester.runAsync(_makeStores))!;
      addTearDown(stores.dispose);
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 640),
              textScaler: TextScaler.linear(1.5),
            ),
            child: AppStringsScope(
              strings: AppStrings.fromCode('en'),
              child: LoginPage(
                settingsStore: stores.settingsStore,
                statusStore: stores.statusStore,
                capabilities: PlatformCapabilities.fromPlatform('macos'),
                controlApi: _FakeControlApi(),
                onAuthenticated: () {},
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Sign in'));
      await tester.pumpAndSettle();
      expect(find.text('Server address required'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'header language selector switches all supported locales and re-localizes errors',
    (tester) async {
      final stores = (await tester.runAsync(_makeStores))!;
      addTearDown(stores.dispose);
      final api = _FakeControlApi(
        error: const ControlApiException('无法连接控制服务器：无法连接'),
      );
      await _pumpLogin(
        tester,
        stores,
        controlApi: api,
        controlServer: 'https://control.example.com',
      );
      await tester.enterText(
        find.byKey(const ValueKey('login-identifier')),
        'demo@example.com',
      );
      await tester.enterText(
        find.byKey(const ValueKey('login-password')),
        'example-password',
      );
      await tester.tap(find.text(AppStrings.fromCode('en').signIn));
      await _waitFor(
        tester,
        () => find
            .text(AppStrings.fromCode('en').loginErrorNetworkTitle)
            .evaluate()
            .isNotEmpty,
      );
      await tester.pumpAndSettle();

      var currentCode = 'en';
      for (final target in const [
        AppLanguage.japanese,
        AppLanguage.korean,
        AppLanguage.traditionalChinese,
        AppLanguage.simplifiedChinese,
      ]) {
        await tester.tap(find.byKey(const ValueKey('login-language-select')));
        await tester.pumpAndSettle();
        final optionLabel = AppStrings.fromCode(currentCode)
            .languageLabel(target.code);
        await tester.tap(find.text(optionLabel).last);
        await tester.pumpAndSettle();

        currentCode = target.code;
        final localized = AppStrings(target);
        await _waitFor(
          tester,
          () => stores.settingsStore.settings.languageCode == target.code,
        );
        expect(find.text(localized.signIn), findsOneWidget);
        expect(find.text(localized.loginErrorNetworkTitle), findsOneWidget);
        expect(find.text(localized.loginErrorNetworkBody), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'header theme toggle switches surfaces between light and dark modes',
    (tester) async {
      final stores = (await tester.runAsync(_makeStores))!;
      addTearDown(stores.dispose);
      await _pumpLogin(tester, stores);

      Iterable<Color> surfaceColors() sync* {
        yield* tester
            .widgetList<ColoredBox>(find.byType(ColoredBox))
            .map((box) => box.color)
            .whereType<Color>();
        yield* tester
            .widgetList<DecoratedBox>(find.byType(DecoratedBox))
            .map((box) => box.decoration)
            .whereType<BoxDecoration>()
            .map((decoration) => decoration.color)
            .whereType<Color>();
      }

      expect(surfaceColors(), contains(AppTokens.colorDesktopCanvas));
      expect(surfaceColors(), isNot(contains(AppTokens.colorDarkBg)));

      await tester.tap(find.byKey(const ValueKey('login-theme-toggle')));
      await _waitFor(
        tester,
        () => stores.settingsStore.settings.themeMode == AppThemeMode.dark.code,
      );
      await tester.pumpAndSettle();
      expect(surfaceColors(), contains(AppTokens.colorDarkBg));

      await tester.tap(find.byKey(const ValueKey('login-theme-toggle')));
      await _waitFor(
        tester,
        () =>
            stores.settingsStore.settings.themeMode == AppThemeMode.light.code,
      );
      await tester.pumpAndSettle();
      expect(surfaceColors(), contains(AppTokens.colorDesktopCanvas));
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('login keeps field validation out of the form banner', (
    tester,
  ) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    await _pumpLogin(
      tester,
      stores,
      controlServer: 'https://control.example.com',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-identifier')),
      'demo@example.com',
    );
    await tester.enterText(find.byKey(const ValueKey('login-password')), '123');
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    final strings = AppStrings.fromCode('en');
    expect(find.text(strings.loginErrorPasswordTooShort), findsOneWidget);
    expect(find.byKey(const Key('login-error-banner')), findsNothing);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('login-password')))
          .decoration
          ?.errorText,
      strings.loginErrorPasswordTooShort,
    );
    expect(tester.takeException(), isNull);
  });

  for (final (name, error, bodyOf) in [
    (
      'form rejection (account exists)',
      const ControlApiException('账号已存在'),
      (AppStrings s) => s.loginErrorAccountExistsBody,
    ),
    (
      'credential rejection',
      const ControlApiException(
        'fixture rejection',
        code: ControlApiErrorCode.authentication,
      ),
      (AppStrings s) => s.loginErrorAuthenticationBody,
    ),
  ]) {
    testWidgets('login shows one inline live-region banner for $name', (
      tester,
    ) async {
      final stores = (await tester.runAsync(_makeStores))!;
      addTearDown(stores.dispose);
      final api = _FakeControlApi(error: error);
      await _pumpLogin(
        tester,
        stores,
        controlApi: api,
        controlServer: 'https://control.example.com',
        platform: TargetPlatform.macOS,
      );
      await tester.enterText(
        find.byKey(const ValueKey('login-identifier')),
        'demo@example.com',
      );
      await tester.enterText(
        find.byKey(const ValueKey('login-password')),
        'secret123',
      );
      await tester.tap(find.text('Sign in'));
      await _waitFor(tester, () => api.authenticateCalls == 1);
      await tester.pumpAndSettle();
      final banner = find.byKey(const Key('login-error-banner'));
      expect(banner, findsOneWidget);
      final strings = AppStrings.fromCode('en');
      expect(find.text(bodyOf(strings)), findsOneWidget);
      expect(
        tester
            .getSemantics(banner)
            .getSemanticsData()
            .flagsCollection
            .isLiveRegion,
        isTrue,
      );
      for (final key in ['login-identifier', 'login-password']) {
        expect(
          tester
              .widget<TextField>(find.byKey(ValueKey(key)))
              .decoration
              ?.errorText,
          isNull,
          reason: '$key must not repeat the banner error',
        );
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('login shows one global live-region banner for network failure', (
    tester,
  ) async {
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    final api = _FakeControlApi(
      error: const ControlApiException('无法连接控制服务器：无法连接'),
    );
    await _pumpLogin(
      tester,
      stores,
      controlApi: api,
      controlServer: 'https://control.example.com',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-identifier')),
      'demo@example.com',
    );
    await tester.enterText(
      find.byKey(const ValueKey('login-password')),
      'secret123',
    );
    final signIn = find.text('Sign in');
    await tester.ensureVisible(signIn);
    await tester.pumpAndSettle();
    await tester.tap(signIn);
    await _waitFor(tester, () => api.authenticateCalls == 1);
    await tester.pumpAndSettle();
    final strings = AppStrings.fromCode('en');
    final banner = find.byKey(const Key('login-error-banner'));
    expect(banner, findsOneWidget);
    expect(find.text(strings.loginErrorNetworkBody), findsOneWidget);
    expect(
      tester
          .getSemantics(banner)
          .getSemanticsData()
          .flagsCollection
          .isLiveRegion,
      isTrue,
    );
    expect(
      tester.getTopLeft(banner).dy,
      greaterThan(tester.getBottomLeft(signIn).dy),
      reason: 'global failures stay below the form actions',
    );
    expect(tester.takeException(), isNull);
  });

  test(
    'login error kinds keep TLS, offline, timeout and permission distinct',
    () {
      expect(
        loginErrorKindOf(
          const ControlApiException(
            '控制服务器 TLS 握手失败：https://secret.example.test',
            code: ControlApiErrorCode.networkTls,
          ),
        ),
        LoginErrorKind.tls,
      );
      expect(
        loginErrorKindOf(
          const ControlApiException(
            '无法连接控制服务器：https://secret.example.test',
            code: ControlApiErrorCode.networkUnreachable,
          ),
        ),
        LoginErrorKind.network,
      );
      expect(
        loginErrorKindOf(
          const ControlApiException(
            '连接控制服务器超时：https://secret.example.test',
            code: ControlApiErrorCode.networkTimeout,
          ),
        ),
        LoginErrorKind.timeout,
      );
      expect(
        loginErrorKindOf(
          const ControlApiException(
            '当前账号没有权限执行该操作',
            code: ControlApiErrorCode.permissionDenied,
          ),
        ),
        LoginErrorKind.permissionDenied,
      );
      expect(
        loginErrorKindOf(
          const ControlApiException(
            '邮箱或密码错误',
            code: ControlApiErrorCode.authentication,
          ),
        ),
        LoginErrorKind.authentication,
      );
      expect(loginErrorScopeOf(LoginErrorKind.tls), LoginErrorScope.global);
      expect(
        loginErrorScopeOf(LoginErrorKind.permissionDenied),
        LoginErrorScope.global,
      );
      expect(
        loginErrorScopeOf(LoginErrorKind.authentication),
        LoginErrorScope.form,
      );
    },
  );

  for (final code in ['en', 'zh-Hans']) {
    testWidgets(
      'TLS failure shows safe actionable localized copy without host or bypass ($code)',
      (tester) async {
        final stores = (await tester.runAsync(_makeStores))!;
        addTearDown(stores.dispose);
        final api = _FakeControlApi(
          error: const ControlApiException(
            '控制服务器 TLS 握手失败：https://secret.example.test',
            code: ControlApiErrorCode.networkTls,
          ),
        );
        await _pumpLogin(
          tester,
          stores,
          controlApi: api,
          controlServer: 'https://secret.example.test',
          languageCode: code,
        );
        await tester.enterText(
          find.byKey(const ValueKey('login-identifier')),
          'demo@example.com',
        );
        await tester.enterText(
          find.byKey(const ValueKey('login-password')),
          'secret123',
        );
        final signIn = find.text(code == 'en' ? 'Sign in' : '登录');
        await tester.ensureVisible(signIn);
        await tester.pumpAndSettle();
        await tester.tap(signIn);
        await _waitFor(tester, () => api.authenticateCalls == 1);
        await tester.pumpAndSettle();
        final strings = AppStrings.fromCode(code);
        final banner = find.byKey(const Key('login-error-banner'));
        expect(banner, findsOneWidget);
        expect(find.text(strings.loginErrorTlsTitle), findsOneWidget);
        expect(find.text(strings.loginErrorTlsBody), findsOneWidget);
        expect(
          find.descendant(
            of: banner,
            matching: find.textContaining('secret.example.test'),
          ),
          findsNothing,
          reason: 'TLS guidance must not expose the control-server host',
        );
        expect(find.textContaining('TLS 握手失败'), findsNothing);
        for (final bypass in [
          'Trust certificate',
          'Continue anyway',
          '信任证书',
          '忽略证书',
          '继续访问',
        ]) {
          expect(find.text(bypass), findsNothing);
        }
        expect(
          tester
              .getSemantics(banner)
              .getSemanticsData()
              .flagsCollection
              .isLiveRegion,
          isTrue,
        );
        await tester.ensureVisible(signIn);
        await tester.pumpAndSettle();
        await tester.tap(signIn);
        await _waitFor(tester, () => api.authenticateCalls == 2);
        await tester.pumpAndSettle();
        expect(find.text(strings.loginErrorTlsTitle), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('permission denied is not shown as wrong credentials ($code)', (
      tester,
    ) async {
      final stores = (await tester.runAsync(_makeStores))!;
      addTearDown(stores.dispose);
      final api = _FakeControlApi(
        error: const ControlApiException(
          '当前账号没有权限执行该操作',
          code: ControlApiErrorCode.permissionDenied,
        ),
      );
      await _pumpLogin(
        tester,
        stores,
        controlApi: api,
        controlServer: 'https://control.example.com',
        languageCode: code,
      );
      await tester.enterText(
        find.byKey(const ValueKey('login-identifier')),
        'demo@example.com',
      );
      await tester.enterText(
        find.byKey(const ValueKey('login-password')),
        'secret123',
      );
      final signIn = find.text(code == 'en' ? 'Sign in' : '登录');
      await tester.ensureVisible(signIn);
      await tester.pumpAndSettle();
      await tester.tap(signIn);
      await _waitFor(tester, () => api.authenticateCalls == 1);
      await tester.pumpAndSettle();
      final strings = AppStrings.fromCode(code);
      final banner = find.byKey(const Key('login-error-banner'));
      expect(banner, findsOneWidget);
      expect(find.text(strings.runtimeControlPermissionDenied), findsOneWidget);
      expect(find.text(strings.loginErrorAuthenticationBody), findsNothing);
      final password = tester.widget<TextField>(
        find.byKey(const ValueKey('login-password')),
      );
      expect(password.decoration?.errorText, isNull);
      expect(password.focusNode!.hasFocus, isFalse);
      expect(
        tester
            .getSemantics(banner)
            .getSemanticsData()
            .flagsCollection
            .isLiveRegion,
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'small 200% login shows distinct safe errors without host or overflow',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final stores = (await tester.runAsync(_makeStores))!;
      addTearDown(stores.dispose);
      final cases = [
        (
          'en',
          const ControlApiException(
            '无法连接控制服务器：https://secret.example.test',
            code: ControlApiErrorCode.networkUnreachable,
          ),
          (AppStrings s) => s.loginErrorNetworkBody,
        ),
        (
          'zh-Hans',
          const ControlApiException(
            '连接控制服务器超时：https://secret.example.test',
            code: ControlApiErrorCode.networkTimeout,
          ),
          (AppStrings s) => s.loginErrorTimeoutBody,
        ),
        (
          'en',
          const ControlApiException(
            '控制服务器 TLS 握手失败：https://secret.example.test',
            code: ControlApiErrorCode.networkTls,
          ),
          (AppStrings s) => s.loginErrorTlsBody,
        ),
        (
          'zh-Hans',
          const ControlApiException(
            '当前账号没有权限执行该操作',
            code: ControlApiErrorCode.permissionDenied,
          ),
          (AppStrings s) => s.runtimeControlPermissionDenied,
        ),
      ];
      for (final (code, error, bodyOf) in cases) {
        await tester.pumpWidget(const SizedBox.shrink());
        final api = _FakeControlApi(error: error);
        await _pumpLogin(
          tester,
          stores,
          controlApi: api,
          controlServer: 'https://secret.example.test',
          languageCode: code,
          textScale: 2,
        );
        await tester.enterText(
          find.byKey(const ValueKey('login-identifier')),
          'demo@example.com',
        );
        await tester.enterText(
          find.byKey(const ValueKey('login-password')),
          'secret123',
        );
        final signIn = find.text(code == 'en' ? 'Sign in' : '登录');
        await tester.ensureVisible(signIn);
        await tester.pumpAndSettle();
        await tester.tap(signIn);
        await _waitFor(tester, () => api.authenticateCalls == 1);
        await tester.pumpAndSettle();
        final strings = AppStrings.fromCode(code);
        expect(find.text(bodyOf(strings)), findsOneWidget);
        final banner = find.byKey(const Key('login-error-banner'));
        expect(
          find.descendant(
            of: banner,
            matching: find.textContaining('secret.example.test'),
          ),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'login retries, switches URL and ignores late success from a replaced URL',
    (tester) async {
      final stores = (await tester.runAsync(_makeStores))!;
      addTearDown(stores.dispose);
      final scripted = _ScriptedControlApi([
        (server) async => throw const ControlApiException(
          '控制服务器 TLS 握手失败：https://secret.example.test',
          code: ControlApiErrorCode.networkTls,
        ),
        (server) async => throw const ControlApiException(
          '当前账号没有权限执行该操作',
          code: ControlApiErrorCode.permissionDenied,
        ),
        (server) async =>
            AuthSession(token: 'fresh-token', controlServer: server),
      ]);
      var authenticated = 0;
      await _pumpLogin(
        tester,
        stores,
        controlApi: scripted,
        controlServer: 'https://control.example.com',
        onAuthenticated: () => authenticated++,
      );
      await tester.enterText(
        find.byKey(const ValueKey('login-identifier')),
        'demo@example.com',
      );
      await tester.enterText(
        find.byKey(const ValueKey('login-password')),
        'secret123',
      );
      final signIn = find.text('Sign in');
      await tester.ensureVisible(signIn);
      await tester.pumpAndSettle();
      await tester.tap(signIn);
      await _waitFor(tester, () => scripted.calls == 1);
      await tester.pumpAndSettle();
      expect(
        find.text(AppStrings.fromCode('en').loginErrorTlsBody),
        findsOneWidget,
      );
      await tester.ensureVisible(find.byKey(const ValueKey('login-server')));
      await tester.enterText(
        find.byKey(const ValueKey('login-server')),
        'https://new.example.test',
      );
      await tester.ensureVisible(signIn);
      await tester.pumpAndSettle();
      await tester.tap(signIn);
      await _waitFor(tester, () => scripted.calls == 2);
      await tester.pumpAndSettle();
      expect(scripted.servers, [
        'https://control.example.com',
        'https://new.example.test',
      ]);
      expect(
        find.text(AppStrings.fromCode('en').runtimeControlPermissionDenied),
        findsOneWidget,
      );
      expect(find.textContaining('secret.example.test'), findsNothing);
      await tester.ensureVisible(signIn);
      await tester.pumpAndSettle();
      await tester.tap(signIn);
      await _waitFor(tester, () => scripted.calls == 3);
      await _waitFor(tester, () => authenticated == 1);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(authenticated, 1);
      expect(stores.settingsStore.settings.authToken, 'fresh-token');
      expect(
        stores.settingsStore.settings.controlServer,
        'https://new.example.test',
      );
      expect(find.byKey(const Key('login-error-banner')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'late success from a replaced URL does not authenticate new scope',
    (tester) async {
      final stores = (await tester.runAsync(_makeStores))!;
      addTearDown(stores.dispose);
      final api = _FakeControlApi(completer: Completer<AuthSession>());
      var authenticated = 0;
      await _pumpLogin(
        tester,
        stores,
        controlApi: api,
        controlServer: 'https://control.example.com',
        onAuthenticated: () => authenticated++,
      );
      await tester.enterText(
        find.byKey(const ValueKey('login-identifier')),
        'demo@example.com',
      );
      await tester.enterText(
        find.byKey(const ValueKey('login-password')),
        'secret123',
      );
      await tester.ensureVisible(find.text('Sign in'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign in'));
      await tester.pump();
      await tester.runAsync(
        () => stores.settingsStore.updateSettings(
          stores.settingsStore.settings.copyWith(
            controlServer: 'https://next.example.com',
          ),
        ),
      );
      api.completer!.complete(
        const AuthSession(
          token: 'stale-token',
          controlServer: 'https://control.example.com',
        ),
      );
      await tester.pumpAndSettle();
      expect(authenticated, 0);
      expect(stores.settingsStore.settings.authToken, isEmpty);
      expect(
        stores.settingsStore.settings.controlServer,
        'https://next.example.com',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'late login success after same-account room switch does not authenticate or start work',
    (tester) async {
      final stores = (await tester.runAsync(_makeStores))!;
      addTearDown(stores.dispose);
      final api = _FakeControlApi(completer: Completer<AuthSession>());
      var authenticated = 0;
      await _pumpLogin(
        tester,
        stores,
        controlApi: api,
        controlServer: 'https://control.example.com',
        onAuthenticated: () => authenticated++,
      );
      await tester.runAsync(
        () => stores.settingsStore.updateSettings(
          stores.settingsStore.settings.copyWith(deviceName: 'Test device'),
        ),
      );
      await tester.enterText(
        find.byKey(const ValueKey('login-identifier')),
        'demo@example.com',
      );
      await tester.enterText(
        find.byKey(const ValueKey('login-password')),
        'secret123',
      );
      await tester.ensureVisible(find.text('Sign in'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign in'));
      await tester.pump();
      const nextRoom = 'room-00000000000000000000000000000009';
      await tester.runAsync(
        () => stores.settingsStore.updateSettings(
          stores.settingsStore.settings.copyWith(networkId: nextRoom),
        ),
      );
      api.completer!.complete(
        const AuthSession(
          token: 'stale-room-token',
          controlServer: 'https://control.example.com',
        ),
      );
      await tester.pumpAndSettle();
      expect(authenticated, 0);
      expect(stores.settingsStore.settings.authToken, isEmpty);
      expect(stores.settingsStore.settings.networkId, nextRoom);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('Windows login drag surface is 48px and clears caption buttons', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(700, 520);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final stores = (await tester.runAsync(_makeStores))!;
    addTearDown(stores.dispose);
    await _pumpLogin(
      tester,
      stores,
      capabilities: PlatformCapabilities.fromPlatform('windows'),
      platform: TargetPlatform.windows,
    );
    await tester.pumpAndSettle();
    final drag = find.byKey(const Key('desktop-windows-drag-login'));
    expect(drag, findsOneWidget);
    final rect = tester.getRect(drag);
    expect(rect.top, 0);
    expect(rect.height, AppTokens.desktopToolbarHeight);
    expect(rect.right, closeTo(700 - WindowsWindowControls.width, 1));
    final server = find.byKey(const ValueKey('login-server'));
    expect(tester.getRect(server).top, greaterThan(rect.bottom));
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'UI21 login mobile keyboard credential error keeps focus and retries once',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final stores = (await tester.runAsync(_makeStores))!;
      addTearDown(stores.dispose);
      final api = _FakeControlApi(
        error: const ControlApiException(
          'fixture rejection',
          code: ControlApiErrorCode.authentication,
        ),
      );
      await _pumpLogin(
        tester,
        stores,
        controlApi: api,
        controlServer: 'https://control.example.com',
        platform: TargetPlatform.android,
        textScale: 2,
      );
      final identifier = find.byKey(const ValueKey('login-identifier'));
      final passwordFinder = find.byKey(const ValueKey('login-password'));
      await tester.enterText(identifier, 'demo@example.com');
      await tester.enterText(passwordFinder, 'wrong-pass');
      final password = tester.widget<TextField>(passwordFinder);
      password.focusNode!.requestFocus();
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _waitFor(tester, () => api.authenticateCalls == 1);
      await tester.pumpAndSettle();
      expect(find.text('Incorrect email or password.'), findsOneWidget);
      expect(
        password.focusNode!.hasFocus,
        isTrue,
        reason: 'mobile error must keep keyboard focus for retry',
      );
      expect(
        password.controller!.selection,
        const TextSelection(baseOffset: 0, extentOffset: 10),
      );
      await tester.enterText(passwordFinder, 'new-password');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _waitFor(tester, () => api.authenticateCalls == 2);
      await tester.pumpAndSettle();
      expect(api.authenticateCalls, 2);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'UI21 login language AppSelect threshold both sides and 5 languages 200% narrow',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final stores = (await tester.runAsync(_makeStores))!;
      addTearDown(stores.dispose);
      Future<void> pumpAt(double scale, String language) => _pumpLogin(
        tester,
        stores,
        controlServer: 'https://control.example.com',
        languageCode: language,
        textScale: scale,
        platform: TargetPlatform.macOS,
      );
      final languageSelect = find.byKey(
        const ValueKey('login-language-select'),
      );
      Finder selectedLabel() =>
          find.descendant(of: languageSelect, matching: find.byType(Text));
      await pumpAt(1.38, 'en');
      expect(tester.widget<Text>(selectedLabel()).maxLines, 1);
      await pumpAt(1.39, 'en');
      expect(tester.widget<Text>(selectedLabel()).maxLines, 3);
      expect(tester.takeException(), isNull);
      for (final code in ['en', 'zh-Hans', 'zh-Hant', 'ja', 'ko']) {
        await pumpAt(2, code);
        expect(
          languageSelect,
          findsOneWidget,
          reason: 'language select ($code)',
        );
        final semantics = tester
            .getSemantics(languageSelect)
            .getSemanticsData();
        final strings = AppStrings.fromCode(code);
        expect(semantics.label, strings.language, reason: 'label ($code)');
        expect(
          semantics.value,
          strings.languageLabel(code),
          reason: 'value ($code)',
        );
        expect(semantics.hasAction(SemanticsAction.tap), isTrue);
        final signIn = find.text(strings.signIn);
        await tester.ensureVisible(signIn);
        await tester.pumpAndSettle();
        expect(
          tester.getRect(signIn).right,
          lessThanOrEqualTo(390.5),
          reason: 'sign in reachable ($code)',
        );
        expect(tester.takeException(), isNull, reason: 'overflow ($code)');
      }
    },
  );
  testWidgets(
    'UI21 login network error retries from keyboard and Tab/Shift-Tab stays in page',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final stores = (await tester.runAsync(_makeStores))!;
      addTearDown(stores.dispose);
      final api = _FakeControlApi(
        error: const ControlApiException('无法连接控制服务器：无法连接'),
      );
      await _pumpLogin(
        tester,
        stores,
        controlApi: api,
        controlServer: 'https://control.example.com',
        platform: TargetPlatform.android,
        textScale: 2,
      );
      final serverKey = find.byKey(const ValueKey('login-server'));
      final identifierKey = find.byKey(const ValueKey('login-identifier'));
      final passwordKey = find.byKey(const ValueKey('login-password'));
      final signInButton = find.ancestor(
        of: find.text('Sign in'),
        matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
      );
      final modeToggle = find.ancestor(
        of: find.text('No account yet? Create one'),
        matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
      );
      final languageSelect = find.byKey(
        const ValueKey('login-language-select'),
      );
      final themeToggle = find.byKey(const ValueKey('login-theme-toggle'));
      final showPassword = find.byTooltip('Show password');
      final known = <String, Finder>{
        'server': serverKey,
        'identifier': identifierKey,
        'password': passwordKey,
        'signIn': signInButton,
        'modeToggle': modeToggle,
        'language': languageSelect,
        'theme': themeToggle,
        'showPassword': showPassword,
      };
      String focusedName() {
        for (final entry in known.entries) {
          if (entry.value.evaluate().isEmpty) continue;
          if (_loginFocusWithin(tester, entry.value)) return entry.key;
        }
        final context = FocusManager.instance.primaryFocus?.context;
        if (context == null) return 'null';
        return 'other:${context.widget.runtimeType}';
      }

      final seen = <String>[];
      for (var i = 0; i < 18; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        seen.add(focusedName());
        expect(
          _loginFocusWithin(tester, find.byType(LoginPage)),
          isTrue,
          reason: 'Tab escaped login page at step $i',
        );
      }
      expect(seen, contains('server'));
      expect(seen, contains('identifier'));
      expect(seen, contains('password'));
      expect(seen, contains('signIn'));
      expect(seen, contains('language'));
      expect(seen, contains('theme'));
      expect(_loginFocusWithin(tester, find.byType(LoginPage)), isTrue);
      for (var i = 0; i < 18; i++) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();
        expect(
          _loginFocusWithin(tester, find.byType(LoginPage)),
          isTrue,
          reason: 'Shift-Tab escaped login page at step $i',
        );
      }

      await tester.enterText(identifierKey, 'demo@example.com');
      await tester.enterText(passwordKey, 'secret123');
      final passwordField = tester.widget<TextField>(passwordKey);
      passwordField.focusNode!.requestFocus();
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _waitFor(tester, () => api.authenticateCalls == 1);
      await tester.pumpAndSettle();
      expect(find.text('Cannot reach control server'), findsOneWidget);
      expect(
        passwordField.focusNode!.hasFocus,
        isTrue,
        reason: 'network error must restore keyboard focus for retry',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _waitFor(tester, () => api.authenticateCalls == 2);
      await tester.pumpAndSettle();
      expect(api.authenticateCalls, 2);
      expect(tester.takeException(), isNull);
    },
  );
}

Future<void> _pumpLogin(
  WidgetTester tester,
  _Stores stores, {
  PlatformCapabilities? capabilities,
  ControlApi? controlApi,
  String? controlServer,
  String languageCode = 'en',
  VoidCallback? onAuthenticated,
  VoidCallback? onCancel,
  bool isReauthentication = false,
  double textScale = 1,
  bool disableAnimations = false,
  TargetPlatform? platform,
}) async {
  if (controlServer != null) {
    await tester.runAsync(
      () => stores.settingsStore.updateSettings(
        stores.settingsStore.settings.copyWith(controlServer: controlServer),
      ),
    );
  }
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          disableAnimations: disableAnimations,
        ),
        child: child!,
      ),
      theme: AppTheme.lightTheme.copyWith(platform: platform),
      darkTheme: AppTheme.darkTheme,
      themeMode: ThemeMode.light,
      home: AppStringsScope(
        strings: AppStrings.fromCode(languageCode),
        child: LoginPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          capabilities: capabilities,
          controlApi: controlApi,
          onAuthenticated: onAuthenticated ?? () {},
          onCancel: onCancel,
          isReauthentication: isReauthentication,
        ),
      ),
    ),
  );
}

Future<void> _enterInvalidServerAndSubmit(
  WidgetTester tester,
  String server,
) async {
  final serverField = find.byKey(const ValueKey('login-server'));
  await tester.ensureVisible(serverField);
  await tester.pump();
  await tester.enterText(serverField, server);
  await tester.enterText(
    find.byKey(const ValueKey('login-identifier')),
    'a@example.com',
  );
  await tester.enterText(
    find.byKey(const ValueKey('login-password')),
    'secret123',
  );
  final signIn = find.text('Sign in');
  await tester.ensureVisible(signIn);
  await tester.pumpAndSettle();
  await tester.tap(signIn);
  await tester.pumpAndSettle();
}

Future<void> _waitFor(WidgetTester tester, bool Function() condition) async {
  for (var i = 0; i < 100; i++) {
    if (condition()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  fail('Condition not met after polling.');
}

typedef _AuthAttempt = Future<AuthSession> Function(String controlServer);

class _ScriptedControlApi extends ControlApi {
  _ScriptedControlApi(this.attempts);

  final List<_AuthAttempt> attempts;
  int calls = 0;
  final List<String> servers = [];

  @override
  Future<AuthSession> authenticate({
    required AuthMode mode,
    required String controlServer,
    required String email,
    required String password,
  }) {
    calls += 1;
    servers.add(controlServer);
    return attempts[calls - 1](controlServer);
  }
}

class _FakeControlApi extends ControlApi {
  _FakeControlApi({this.session, this.error, this.completer});

  final AuthSession? session;
  final Object? error;
  final Completer<AuthSession>? completer;

  int authenticateCalls = 0;
  AuthMode? lastMode;
  String? lastControlServer;
  String? lastEmail;
  String? lastPassword;

  @override
  Future<AuthSession> authenticate({
    required AuthMode mode,
    required String controlServer,
    required String email,
    required String password,
  }) async {
    authenticateCalls += 1;
    lastMode = mode;
    lastControlServer = controlServer;
    lastEmail = email;
    lastPassword = password;
    if (completer != null) return completer!.future;
    if (error != null) throw error!;
    return session ?? AuthSession(token: 'token', controlServer: controlServer);
  }
}

class _ThrowingTokenRepository implements SecureTokenRepository {
  @override
  Future<String?> read() async => null;

  @override
  Future<void> write(String token) async {
    if (token.trim().isNotEmpty) {
      throw const SecureTokenStorageException('token write failed');
    }
  }

  @override
  Future<void> clear() async {}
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

Future<_Stores> _makeStores() async {
  final tempDir = await Directory.systemTemp.createTemp('p2wlan_login_test_');
  final settingsStore = SettingsStore(
    settingsFile: File('${tempDir.path}/settings.json'),
    tokenRepository: InMemorySecureTokenRepository(),
  );
  await settingsStore.load();
  final api = _OfflineDiagnosticsApi();
  final statusStore = StatusStore(
    settingsStore: settingsStore,
    diagnosticsApi: api,
    daemonController: _FakeDaemonController(api),
  );
  return _Stores(tempDir, settingsStore, statusStore);
}

class _Stores {
  const _Stores(this.tempDir, this.settingsStore, this.statusStore);

  final Directory tempDir;
  final SettingsStore settingsStore;
  final StatusStore statusStore;

  void dispose() {
    statusStore.dispose();
    settingsStore.dispose();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  }
}

class _OfflineDiagnosticsApi implements DiagnosticsApi {
  @override
  void cancelSpeedTest() {}

  @override
  DiagnosticsApiException? healthFailureFor(String diagnosticsUrl) => null;

  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async => false;

  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) {
    throw const DiagnosticsApiException('offline');
  }

  @override
  Future<bool> requestShutdown(String diagnosticsUrl) async => false;

  @override
  Future<SpeedTestResult> runSpeedTest(
    String diagnosticsUrl, {
    required String peerVirtualIp,
    Duration duration = const Duration(seconds: 10),
  }) {
    throw const DiagnosticsApiException('offline');
  }

  @override
  Future<EventsResponse> fetchEvents(
    String diagnosticsUrl, {
    int since = 0,
    int? processId,
    Duration timeout = const Duration(seconds: 30),
  }) => throw const DiagnosticsApiException('offline');

  @override
  Future<PeersPageResponse> fetchPeers(
    String diagnosticsUrl, {
    String? cursor,
    int limit = 100,
  }) => throw const DiagnosticsApiException('offline');

  @override
  Future<String> fetchLogTail(
    String diagnosticsUrl, {
    int lines = 120,
    int maxBytes = 262144,
  }) => throw const DiagnosticsApiException('offline');

  @override
  Future<RoutesResponse> verifyRoutes(String diagnosticsUrl) =>
      throw const DiagnosticsApiException('offline');

  @override
  Future<RouteRepairResponse> repairRoutes(String diagnosticsUrl) =>
      throw const DiagnosticsApiException('offline');

  @override
  void close() {}
}

bool _loginFocusWithin(WidgetTester tester, Finder scope) {
  final focusContext = FocusManager.instance.primaryFocus?.context;
  if (focusContext == null) return false;
  final scopeElement = tester.element(scope);
  if (identical(focusContext, scopeElement)) return true;
  var found = false;
  focusContext.visitAncestorElements((element) {
    if (identical(element, scopeElement)) {
      found = true;
      return false;
    }
    return true;
  });
  return found;
}
