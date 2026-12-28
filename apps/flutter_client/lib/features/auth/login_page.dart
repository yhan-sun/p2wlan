import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import '../../app/app_constants.dart';
import '../../app/app_strings.dart';
import '../../app/app_theme.dart';
import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';
import '../../core/api/control_api.dart';
import '../../core/capabilities/platform_capabilities.dart';
import '../../core/models/diagnostics_models.dart';
import '../../core/state/settings_store.dart';
import '../../core/state/status_store.dart';
import '../../shared/widgets/app_motion.dart';
import '../../shared/widgets/app_select.dart';
import '../../shared/widgets/desktop_icon.dart';
import '../../shared/widgets/windows_window_controls.dart';
import '../../shared/layout/ui29_b_visual.dart';
import '../../shared/widgets/p2wlan_brand.dart';
import 'login_errors.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({
    super.key,
    required this.settingsStore,
    required this.statusStore,
    required this.onAuthenticated,
    this.capabilities,
    this.controlApi,
    this.onCancel,
    this.isReauthentication = false,
    this.languageCode,
    this.onLanguageChanged,
    this.themeMode,
    this.onThemeModeChanged,
  });

  final SettingsStore settingsStore;
  final StatusStore statusStore;
  final VoidCallback onAuthenticated;
  final VoidCallback? onCancel;
  final bool isReauthentication;
  final String? languageCode;
  final Future<void> Function(String languageCode)? onLanguageChanged;
  final AppThemeMode? themeMode;
  final Future<void> Function(AppThemeMode themeMode)? onThemeModeChanged;

  /// Platform capability override, primarily for tests. Defaults to the
  /// current platform when omitted.
  final PlatformCapabilities? capabilities;

  /// Auth client override, primarily for tests. When injected, this page does
  /// not take ownership and will not close it.
  final ControlApi? controlApi;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  late final TextEditingController _controlServerController;
  late final TextEditingController _emailController;
  late final TextEditingController _passwordController;
  late final ControlApi _controlApi;
  late final bool _ownsControlApi;
  late final PlatformCapabilities _capabilities;

  bool get _usesWindowsWindowControls =>
      !kIsWeb &&
      (_capabilities.platform ?? Platform.operatingSystem) == 'windows';

  var _register = false;
  var _submitting = false;
  var _showPassword = false;
  final _serverFocus = FocusNode();
  final _identifierFocus = FocusNode();
  final _passwordFocus = FocusNode();
  final _submissionErrorKey = GlobalKey();
  _ServerFieldError? _serverError;
  var _identifierError = false;
  var _passwordError = false;
  _SubmissionFailure? _submissionError;
  String? _localLanguageCode;
  AppThemeMode? _localThemeMode;

  @override
  void initState() {
    super.initState();
    _capabilities = widget.capabilities ?? PlatformCapabilities.current();
    _ownsControlApi = widget.controlApi == null;
    _controlApi = widget.controlApi ?? ControlApi();
    final settings = widget.settingsStore.settings;
    _controlServerController = TextEditingController(
      text: settings.controlServer,
    );
    _emailController = TextEditingController(
      text: settings.accountUsername.trim().isNotEmpty
          ? settings.accountUsername.trim()
          : settings.accountEmail.trim(),
    );
    _passwordController = TextEditingController();
  }

  @override
  void dispose() {
    if (_ownsControlApi) {
      _controlApi.close();
    }
    _controlServerController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _serverFocus.dispose();
    _identifierFocus.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  Future<void> _selectLanguage(String code) async {
    setState(() => _localLanguageCode = code);
    if (widget.onLanguageChanged != null) {
      await widget.onLanguageChanged!(code);
      return;
    }
    try {
      await widget.settingsStore.updateLanguageCode(code);
    } catch (_) {
      // Keep active UI switch even if pre-auth disk persistence is unavailable.
    }
  }

  Future<void> _toggleTheme(bool isDark) async {
    final nextMode = isDark ? AppThemeMode.light : AppThemeMode.dark;
    if (widget.onThemeModeChanged != null) {
      await widget.onThemeModeChanged!(nextMode);
      return;
    }
    setState(() => _localThemeMode = nextMode);
    try {
      await widget.settingsStore.updateThemeMode(nextMode.code);
    } catch (_) {
      // Keep active UI switch even if pre-auth disk persistence is unavailable.
    }
  }

  @override
  Widget build(BuildContext context) {
    final scopedStrings = AppStringsScope.of(context);
    final effectiveLanguageCode =
        widget.languageCode ??
        _localLanguageCode ??
        scopedStrings.appLanguage.code;
    final strings = AppStrings.fromCode(effectiveLanguageCode);

    Widget buildBodyForSize(BuildContext themedContext, Size size) {
      final theme = Theme.of(themedContext);
      final colors = P2WlanColors.of(themedContext);
      final isDark = theme.brightness == Brightness.dark;
      final desktop = AppTokens.isDesktopPlatform(theme.platform);
      final desktopCopy = _capabilities.canActAsLocalVpnNode;
      final compactWidth = size.width < 600;
      final narrowWidth = size.width < 400;
      final serverErrorTitle = switch (_serverError) {
        _ServerFieldError.required => strings.loginServerRequiredTitle,
        _ServerFieldError.invalid => strings.loginErrorInvalidServerTitle,
        null => null,
      };
      final serverErrorBody = switch (_serverError) {
        _ServerFieldError.required => strings.loginServerRequiredHelper,
        _ServerFieldError.invalid =>
          strings.loginErrorInvalidServerBody ==
                  strings.loginErrorInvalidServerTitle
              ? null
              : strings.loginErrorInvalidServerBody,
        null => null,
      };
      final identifierErrorText = _identifierError
          ? strings.loginErrorEmailRequired
          : null;
      final passwordErrorText = _passwordError
          ? strings.loginErrorPasswordTooShort
          : null;
      final activeBanner = _submissionError?.resolve(strings);
      final formFailure = _submissionError?.isFormFailure == true;
      final wideLogin = desktop && size.width >= 900;
      final compactDesktop = size.width >= 600;
      final compactForm = !wideLogin;
      final largeText = MediaQuery.textScalerOf(themedContext).scale(14) > 18;

      final labelStyle = TextStyle(
        fontSize: 13,
        height: 1.45,
        fontWeight: FontWeight.w500,
        color: colors.textPrimary,
      );
      final inputStyle = TextStyle(
        fontSize: 14,
        height: 1.4,
        color: colors.textPrimary,
      );
      final errorStyle = TextStyle(
        fontSize: 12,
        height: 1.45,
        fontWeight: FontWeight.w400,
        color: colors.dangerText,
      );

      Widget fieldBlock({
        required String label,
        required Widget field,
        String? errorTitle,
        String? errorBody,
      }) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label, style: labelStyle),
          const SizedBox(height: 6),
          field,
          if (errorTitle != null) ...[
            const SizedBox(height: 6),
            Text(errorTitle, style: errorStyle),
          ],
          if (errorBody != null) ...[
            const SizedBox(height: 2),
            Text(errorBody, style: errorStyle),
          ],
        ],
      );

      final serverField = TextField(
        key: const ValueKey('login-server'),
        controller: _controlServerController,
        style: inputStyle,
        focusNode: _serverFocus,
        onChanged: (_) => _clearErrors(server: true),
        onSubmitted: (_) => _identifierFocus.requestFocus(),
        decoration: InputDecoration(
          hintText: 'https://control.example.com',
          errorText: serverErrorTitle,
          errorMaxLines: 10,
          helperText:
              _serverError == null &&
                  !compactWidth &&
                  !largeText &&
                  widget.settingsStore.settings.controlServer.trim().isEmpty
              ? strings.loginServerRequiredHelper
              : null,
          helperMaxLines: 12,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 13,
            vertical: 11,
          ),
          constraints: BoxConstraints(
            minHeight: desktop
                ? AppTokens.designLoginInputHeight
                : AppTokens.minTouchTarget,
          ),
        ),
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: TextInputType.url,
        textInputAction: TextInputAction.next,
        enabled: !_submitting,
      );

      final identifierField = TextField(
        key: const ValueKey('login-identifier'),
        controller: _emailController,
        style: inputStyle,
        focusNode: _identifierFocus,
        enabled: !_submitting,
        onChanged: (_) => _clearErrors(identifier: true),
        decoration: InputDecoration(
          hintText: 'demo@example.com',
          errorText: identifierErrorText,
          errorMaxLines: 10,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 13,
            vertical: 11,
          ),
          constraints: BoxConstraints(
            minHeight: desktop
                ? AppTokens.designLoginInputHeight
                : AppTokens.minTouchTarget,
          ),
        ),
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: _register
            ? TextInputType.emailAddress
            : TextInputType.text,
        autofillHints: const [AutofillHints.email],
        textInputAction: TextInputAction.next,
        onSubmitted: (_) => _passwordFocus.requestFocus(),
      );

      final passwordField = TextField(
        key: const ValueKey('login-password'),
        controller: _passwordController,
        style: inputStyle,
        focusNode: _passwordFocus,
        enabled: !_submitting,
        onChanged: (_) => _clearErrors(password: true),
        decoration: InputDecoration(
          errorText: passwordErrorText,
          errorMaxLines: 10,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 13,
            vertical: 11,
          ),
          constraints: BoxConstraints(
            minHeight: desktop
                ? AppTokens.designLoginInputHeight
                : AppTokens.minTouchTarget,
          ),
          suffixIcon: IconButton(
            tooltip: _showPassword
                ? strings.hidePassword
                : strings.showPassword,
            onPressed: _submitting
                ? null
                : () => setState(() => _showPassword = !_showPassword),
            icon: Icon(
              _showPassword
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined,
              size: 18,
            ),
          ),
          suffixIconConstraints: BoxConstraints(
            minWidth: desktop ? 39 : AppTokens.minTouchTarget,
            minHeight: desktop ? 39 : AppTokens.minTouchTarget,
          ),
        ),
        autocorrect: false,
        enableSuggestions: false,
        obscureText: !_showPassword,
        autofillHints: [
          _register ? AutofillHints.newPassword : AutofillHints.password,
        ],
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _submitting ? null : _submit(),
      );

      final formColumn = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              widget.isReauthentication
                  ? strings.signInAgain
                  : _register
                  ? _registerHeadline(strings.appLanguage)
                  : _loginPanelHeadline(strings.appLanguage),
              key: const Key('login-wide-title'),
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 24,
                height: 1.2,
                fontWeight: FontWeight.w600,
                letterSpacing: -.65,
              ),
            ),
          ),
          SizedBox(height: compactForm ? 8 : 11),
          if (widget.isReauthentication ||
              !compactWidth ||
              MediaQuery.textScalerOf(themedContext).scale(14) <= 18)
            AppEntrance(
              identity: (
                widget.isReauthentication,
                _register,
                desktopCopy,
                strings.appLanguage.code,
              ),
              travel: 0,
              child: Text(
                widget.isReauthentication
                    ? strings.reauthSubtitle
                    : _register
                    ? _registerSubtitle(strings.appLanguage)
                    : desktopCopy
                    ? strings.loginSubtitleDesktop
                    : strings.loginSubtitleMobile,
                key: ValueKey(
                  'subtitle-${widget.isReauthentication}-${strings.appLanguage.code}',
                ),
                style: TextStyle(
                  fontSize: 13,
                  height: 1.75,
                  color: colors.textMuted,
                ),
              ),
            ),
          SizedBox(height: compactForm ? 10 : 16),
          fieldBlock(
            label: strings.loginServerAddress,
            field: serverField,
            errorBody: serverErrorBody,
          ),
          SizedBox(
            height: compactWidth
                ? 14
                : compactForm
                ? 12
                : 16,
          ),
          fieldBlock(
            label: _register ? strings.email : strings.loginIdentifier,
            field: identifierField,
          ),
          SizedBox(
            height: compactWidth
                ? 14
                : compactForm
                ? 12
                : 16,
          ),
          fieldBlock(label: strings.password, field: passwordField),
          if (formFailure) ...[
            const SizedBox(height: 10),
            Semantics(
              key: _submissionErrorKey,
              liveRegion: true,
              child: _LoginErrorBanner(error: activeBanner!),
            ),
          ],
          SizedBox(height: compactForm ? 18 : 24),
          Ui29BGradientAction(
            enabled: !_submitting,
            radius: AppTokens.designButtonRadius,
            child: FilledButton(
              key: const Key('login-submit'),
              onPressed: _submitting ? null : _submit,
              style: FilledButton.styleFrom(
                backgroundColor: P2WlanColors.actionFor(themedContext),
                disabledBackgroundColor: colors.border,
                foregroundColor: Colors.white,
                disabledForegroundColor: colors.textMuted,
                elevation: 0,
                minimumSize: Size(
                  0,
                  desktop
                      ? AppTokens.designLoginButtonHeight
                      : AppTokens.minTouchTarget,
                ),
                padding: const EdgeInsets.symmetric(horizontal: 18),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(
                    AppTokens.designButtonRadius,
                  ),
                ),
              ),
              child: AppEntrance(
                identity: (_submitting, _register, strings.appLanguage.code),
                travel: 0,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (_submitting &&
                        !MediaQuery.disableAnimationsOf(themedContext)) ...[
                      const SizedBox.square(
                        dimension: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Flexible(
                      child: Text(
                        _submitting
                            ? (_register
                                  ? strings.creatingAccount
                                  : strings.signingIn)
                            : (_register
                                  ? strings.createAccount
                                  : strings.signIn),
                        textAlign: TextAlign.center,
                        key: ValueKey(
                          'submit-$_submitting-$_register-${strings.appLanguage.code}',
                        ),
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          height: 1.2,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          SizedBox(height: compactForm ? 12 : 19),
          if (!widget.isReauthentication)
            Center(
              child: TextButton(
                key: const Key('login-mode-toggle'),
                onPressed: _submitting ? null : _toggleMode,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  minimumSize: Size(0, desktop ? 24 : AppTokens.minTouchTarget),
                  tapTargetSize: desktop
                      ? MaterialTapTargetSize.shrinkWrap
                      : MaterialTapTargetSize.padded,
                  textStyle: theme.textTheme.labelMedium?.copyWith(
                    fontSize: 13,
                    height: 1.3,
                    fontWeight: FontWeight.w400,
                  ),
                ),
                child: AppEntrance(
                  identity: (_register, strings.appLanguage.code),
                  travel: 0,
                  child: _LoginModeLabel(
                    text: _register
                        ? strings.alreadyHaveAccount
                        : strings.noAccountYet,
                    mutedColor: colors.textMuted,
                    linkColor: colors.focus,
                    key: ValueKey(
                      'mode-toggle-$_register-${strings.appLanguage.code}',
                    ),
                  ),
                ),
              ),
            ),
          if (widget.onCancel != null)
            Center(
              child: TextButton(
                key: const ValueKey('login-cancel'),
                onPressed: _submitting ? null : widget.onCancel,
                child: Text(strings.cancel),
              ),
            ),
          if (!formFailure && activeBanner != null) ...[
            const SizedBox(height: 12),
            ConstrainedBox(
              key: _submissionErrorKey,
              constraints: const BoxConstraints(minHeight: 24),
              child: Semantics(
                liveRegion: true,
                child: _LoginErrorBanner(error: activeBanner),
              ),
            ),
          ],
        ],
      );

      final controlsBar = _LoginControlsBar(
        desktop: desktop,
        isDark: isDark,
        submitting: _submitting,
        strings: strings,
        onSelectLanguage: _selectLanguage,
        onToggleTheme: () => unawaited(_toggleTheme(isDark)),
      );

      final windowsDrag = _usesWindowsWindowControls
          ? const Positioned(
              top: 0,
              left: 0,
              right: WindowsWindowControls.width,
              height: AppTokens.desktopToolbarHeight,
              child: DragToMoveArea(
                key: Key('desktop-windows-drag-login'),
                child: SizedBox.expand(),
              ),
            )
          : null;
      final safeTop = _usesWindowsWindowControls
          ? AppTokens.desktopToolbarHeight
          : 0.0;

      if (wideLogin) {
        return PopScope(
          canPop: !_submitting,
          child: Scaffold(
            backgroundColor: Colors.transparent,
            body: Stack(
              children: [
                ?windowsDrag,
                Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      flex: 45,
                      child: _LoginSplash(
                        strings: strings,
                        wide: true,
                        ringKey: const Key('login-wide-brand-ring'),
                      ),
                    ),
                    Expanded(
                      flex: 55,
                      child: ColoredBox(
                        key: const Key('login-wide-form-panel'),
                        color: Ui29BVisual.workspaceSurface(themedContext),
                        child: Stack(
                          children: [
                            Positioned.fill(
                              child: LayoutBuilder(
                                builder: (context, constraints) {
                                  final comfortable =
                                      !largeText &&
                                      constraints.maxHeight >= 620;
                                  final topPad = comfortable ? 24.0 : 72.0;
                                  return SingleChildScrollView(
                                    key: const Key('login-wide-scroll'),
                                    padding: EdgeInsets.fromLTRB(
                                      24,
                                      topPad,
                                      24,
                                      24,
                                    ),
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(
                                        minHeight:
                                            (constraints.maxHeight -
                                                    topPad -
                                                    24)
                                                .clamp(0.0, double.infinity),
                                      ),
                                      child: Center(
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            maxWidth:
                                                AppTokens.designLoginFormWidth,
                                          ),
                                          child: formColumn,
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                            // Controls paint and hit-test above the scroll
                            // viewport so wide-window clicks reach them.
                            Positioned(top: 23, right: 30, child: controlsBar),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      }

      final horizontal = narrowWidth ? 20.0 : 24.0;
      if (compactDesktop) {
        return PopScope(
          canPop: !_submitting,
          child: Scaffold(
            backgroundColor: Colors.transparent,
            body: Stack(
              children: [
                ?windowsDrag,
                ColoredBox(
                  color: Ui29BVisual.workspaceSurface(themedContext),
                  child: SafeArea(
                    minimum: EdgeInsets.only(top: safeTop),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
                          child: Row(
                            children: [
                              Expanded(
                                child: _LoginBrandLockup(strings: strings),
                              ),
                              controlsBar,
                            ],
                          ),
                        ),
                        Expanded(
                          child: SingleChildScrollView(
                            key: const Key('login-compact-scroll'),
                            padding: EdgeInsets.fromLTRB(
                              horizontal,
                              6,
                              horizontal,
                              8,
                            ),
                            child: Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 420,
                                ),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    if (!widget.isReauthentication &&
                                        size.height >= 650) ...[
                                      _LoginCompactRibbon(strings: strings),
                                      const SizedBox(height: 8),
                                    ],
                                    formColumn,
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      }

      final compactHeader = size.height < 720 || largeText;
      return PopScope(
        canPop: !_submitting,
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: Stack(
            children: [
              ?windowsDrag,
              ColoredBox(
                color: Ui29BVisual.workspaceSurface(themedContext),
                child: SafeArea(
                  minimum: EdgeInsets.only(top: safeTop),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _LoginMobileHeader(
                        strings: strings,
                        controls: controlsBar,
                      ),
                      Expanded(
                        child: SingleChildScrollView(
                          key: const Key('login-compact-scroll'),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (!compactHeader)
                                _LoginMobileHero(strings: strings),
                              Padding(
                                padding: EdgeInsets.fromLTRB(
                                  horizontal,
                                  narrowWidth ? 16 : 24,
                                  horizontal,
                                  narrowWidth ? 20 : 28,
                                ),
                                child: Center(
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 420,
                                    ),
                                    child: formColumn,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    Widget buildBody(BuildContext themedContext) => LayoutBuilder(
      builder: (context, constraints) => buildBodyForSize(
        themedContext,
        Size(constraints.maxWidth, constraints.maxHeight),
      ),
    );

    Widget content = Builder(builder: buildBody);
    if (_localThemeMode != null && widget.onThemeModeChanged == null) {
      final targetTheme = switch (_localThemeMode!) {
        AppThemeMode.light => AppTheme.lightTheme,
        AppThemeMode.dark => AppTheme.darkTheme,
        AppThemeMode.system =>
          MediaQuery.platformBrightnessOf(context) == Brightness.dark
              ? AppTheme.darkTheme
              : AppTheme.lightTheme,
      };
      content = AnimatedTheme(
        data: targetTheme,
        duration: AppMotion.navigationDurationOf(context),
        curve: AppMotion.curve,
        child: content,
      );
    }
    return AppStringsScope(strings: strings, child: content);
  }

  void _clearErrors({
    bool server = false,
    bool identifier = false,
    bool password = false,
  }) {
    setState(() {
      if (server) _serverError = null;
      if (identifier) _identifierError = false;
      if (password) _passwordError = false;
      _submissionError = null;
    });
  }

  void _toggleMode() {
    _passwordController.clear();
    setState(() {
      _register = !_register;
      _showPassword = false;
      _serverError = null;
      _identifierError = false;
      _passwordError = false;
      _submissionError = null;
    });
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final email = _emailController.text.trim();
    final password = _passwordController.text;
    _ServerFieldError? serverError;
    if (_controlServerController.text.trim().isEmpty) {
      serverError = _ServerFieldError.required;
    } else {
      try {
        normalizeControlServer(_controlServerController.text);
      } on FormatException {
        serverError = _ServerFieldError.invalid;
      }
    }
    setState(() {
      _serverError = serverError;
      _identifierError = email.isEmpty;
      _passwordError = password.length < 6;
      _submissionError = null;
    });
    final invalidFocus = serverError != null
        ? _serverFocus
        : _identifierError
        ? _identifierFocus
        : _passwordError
        ? _passwordFocus
        : null;
    if (invalidFocus != null) {
      invalidFocus.requestFocus();
      return;
    }
    final statusStore = widget.statusStore;
    final settingsStore = widget.settingsStore;
    final sessionRevision = statusStore.sessionRevision;
    final startingSettings = settingsStore.settings;
    bool sessionIsCurrent() =>
        mounted &&
        identical(statusStore, widget.statusStore) &&
        identical(settingsStore, widget.settingsStore) &&
        statusStore.sessionRevision == sessionRevision &&
        settingsStore.settings.authToken == startingSettings.authToken &&
        settingsStore.settings.controlServer ==
            startingSettings.controlServer &&
        settingsStore.settings.networkId == startingSettings.networkId;
    final focusBeforeSubmit = FocusManager.instance.primaryFocus;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _submitting = true);
    var acceptedAuthResponse = false;
    try {
      final session = await _controlApi.authenticate(
        mode: _register ? AuthMode.register : AuthMode.login,
        controlServer: _controlServerController.text,
        email: email,
        password: password,
      );
      if (!sessionIsCurrent()) return;
      acceptedAuthResponse = true;
      final settings = widget.settingsStore.settings;
      final accountEmail = session.user?['email']?.toString().trim();
      final accountUsername = session.user?['username']?.toString().trim();
      final sameKnownAccount =
          session.controlServer == settings.controlServer &&
          (email.toLowerCase() == settings.accountEmail.toLowerCase() ||
              email == settings.accountUsername);
      final fallbackUsername = email.contains('@')
          ? (sameKnownAccount ? settings.accountUsername : '')
          : email;
      final deviceName = settings.deviceName.trim().isEmpty
          ? await resolveDefaultDeviceName()
          : settings.deviceName.trim();
      if (!sessionIsCurrent()) return;
      await widget.settingsStore.updateSettings(
        settings.copyWith(
          controlServer: session.controlServer,
          authToken: session.token,
          accountEmail: accountEmail == null || accountEmail.isEmpty
              ? (email.contains('@') ? email.trim().toLowerCase() : '')
              : accountEmail.toLowerCase(),
          accountUsername: accountUsername ?? fallbackUsername,
          deviceName: deviceName,
        ),
      );
      bool authenticatedSessionIsCurrent() =>
          mounted &&
          widget.settingsStore.settings.authToken == session.token &&
          widget.settingsStore.settings.controlServer ==
              session.controlServer &&
          widget.settingsStore.settings.networkId == startingSettings.networkId;
      if (!authenticatedSessionIsCurrent()) return;
      await widget.statusStore.refresh();
      if (authenticatedSessionIsCurrent()) widget.onAuthenticated();
    } on RegistrationPending catch (pending) {
      if (!sessionIsCurrent()) return;
      _passwordController.clear();
      setState(() {
        _register = false;
        _submitting = false;
      });
      await _showPendingRegistration(pending);
    } catch (error) {
      if (mounted && (acceptedAuthResponse || sessionIsCurrent())) {
        _presentError(
          error is AccountSessionChangeException
              ? const _SubmissionFailure.banner(_LoginBannerKind.networkBusy)
              : error is SettingsCredentialRestoreException
              ? const _SubmissionFailure.banner(
                  _LoginBannerKind.credentialRestoreFailed,
                )
              : _SubmissionFailure.error(error),
          restoreFocus: focusBeforeSubmit,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  Future<void> _showPendingRegistration(RegistrationPending pending) {
    final strings = AppStringsScope.of(context);
    return showDialog<void>(
      context: context,
      animationStyle: AppMotion.dialogStyleOf(context),
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: Text(strings.registrationPendingTitle),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(strings.registrationPendingHint),
            const SizedBox(height: 16),
            SelectableText(pending.applicationId),
            const SizedBox(height: 8),
            SelectableText(pending.approvalCode),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(strings.registrationPendingDone),
          ),
        ],
      ),
    );
  }

  bool _isWithinLogin(BuildContext focusContext) {
    if (focusContext.widget is LoginPage) return true;
    var found = false;
    focusContext.visitAncestorElements((element) {
      if (element.widget is LoginPage) {
        found = true;
        return false;
      }
      return true;
    });
    return found;
  }

  void _presentError(_SubmissionFailure failure, {FocusNode? restoreFocus}) {
    if (!mounted) return;
    setState(() {
      _submissionError = failure;
      if (failure.isCredentialFailure) _showPassword = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _submissionErrorKey.currentContext;
      if (!mounted ||
          _submissionError != failure ||
          target == null ||
          ModalRoute.of(context)?.isCurrent == false) {
        return;
      }
      if (FocusScope.of(context).focusedChild == null) {
        if (failure.isCredentialFailure) {
          _passwordController.selection = TextSelection(
            baseOffset: 0,
            extentOffset: _passwordController.text.length,
          );
          _passwordFocus.requestFocus();
        } else if (failure.restoresKeyboardFocus &&
            restoreFocus != null &&
            restoreFocus.context != null &&
            restoreFocus.canRequestFocus &&
            _isWithinLogin(restoreFocus.context!)) {
          restoreFocus.requestFocus();
        }
      }
      Scrollable.ensureVisible(
        target,
        alignment: 1,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : AppTokens.durationMedium,
      );
    });
  }
}

class _LoginControlsBar extends StatelessWidget {
  const _LoginControlsBar({
    required this.desktop,
    required this.isDark,
    required this.submitting,
    required this.strings,
    required this.onSelectLanguage,
    required this.onToggleTheme,
  });

  final bool desktop;
  final bool isDark;
  final bool submitting;
  final AppStrings strings;
  final ValueChanged<String> onSelectLanguage;
  final VoidCallback onToggleTheme;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final controlHeight = desktop
        ? AppTokens.designControlHeight
        : AppTokens.minTouchTarget;
    final width = MediaQuery.sizeOf(context).width;
    final selectWidth = width < 380 ? 120.0 : 142.0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Tooltip(
          message: strings.themeSwitchTooltip,
          child: SizedBox(
            width: controlHeight,
            height: controlHeight,
            child: IconButton(
              key: const ValueKey('login-theme-toggle'),
              onPressed: submitting ? null : onToggleTheme,
              style: IconButton.styleFrom(
                padding: EdgeInsets.zero,
                foregroundColor: colors.textSecondary,
                backgroundColor: Colors.transparent,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(
                    desktop ? AppTokens.designButtonRadius : AppTokens.radiusMd,
                  ),
                ),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              icon: AnimatedSwitcher(
                duration: AppMotion.feedbackDurationOf(context),
                switchInCurve: AppMotion.revealCurve,
                switchOutCurve: AppMotion.collapseCurve,
                layoutBuilder: AppMotion.iconLayout,
                transitionBuilder: AppMotion.iconTransition,
                child: Icon(
                  isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
                  key: ValueKey(isDark),
                  size: 18,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        AppSelect<String>(
          key: const ValueKey('login-language-select'),
          width: selectWidth,
          tooltip: strings.languageSelectorTooltip,
          menuTitle: strings.language,
          value: strings.appLanguage.code,
          options: [
            for (final language in AppLanguage.values)
              AppSelectOption(
                value: language.code,
                label: strings.languageLabel(language.code),
              ),
          ],
          onChanged: submitting ? null : onSelectLanguage,
        ),
      ],
    );
  }
}

class _LoginBrandLockup extends StatelessWidget {
  const _LoginBrandLockup({required this.strings});

  final AppStrings strings;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      const P2WlanBrandMark(size: 29),
      const SizedBox(width: 10),
      Flexible(
        child: Text(
          p2wlanAppName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 19,
            height: 1,
            fontWeight: FontWeight.w700,
            letterSpacing: -.65,
            color: P2WlanColors.of(context).textPrimary,
          ),
        ),
      ),
    ],
  );
}

class _LoginSplash extends StatelessWidget {
  const _LoginSplash({
    required this.strings,
    required this.wide,
    required this.ringKey,
  });

  final AppStrings strings;
  final bool wide;
  final Key ringKey;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fade = dark ? AppTokens.designFadeDark : AppTokens.designFadeLight;
    final side = dark ? AppTokens.designSideDark : AppTokens.designSideLight;
    final ringWidth = wide ? 240.0 : 190.0;
    final taglineSize = wide ? 24.0 : 21.0;
    return DecoratedBox(
      key: const Key('login-wide-brand-panel'),
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: const Alignment(-0.2, -0.24),
          radius: 1.05,
          colors: [fade, side],
          stops: const [0, .78],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            top: 53,
            left: 30,
            child: _LoginBrandLockup(strings: strings),
          ),
          Positioned.fill(
            child: LayoutBuilder(
              builder: (context, constraints) {
                return SingleChildScrollView(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: constraints.maxHeight,
                    ),
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Ui29BBrandReveal(
                              key: ringKey,
                              width: ringWidth,
                              height: ringWidth * (100 / 220),
                              showNodes: false,
                            ),
                            const SizedBox(height: 32),
                            Text(
                              _loginTagline(strings.appLanguage),
                              maxLines: 3,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: colors.textPrimary,
                                fontSize: taglineSize,
                                height: 1.2,
                                fontWeight: FontWeight.w600,
                                letterSpacing: -.65,
                              ),
                            ),
                            const SizedBox(height: 11),
                            Text(
                              _loginBrandBody(strings.appLanguage),
                              maxLines: 4,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: colors.textMuted,
                                fontSize: 13,
                                height: 1.75,
                              ),
                            ),
                            const SizedBox(height: 16),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _LoginCompactRibbon extends StatelessWidget {
  const _LoginCompactRibbon({required this.strings});

  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fade = dark ? AppTokens.designFadeDark : AppTokens.designFadeLight;
    final side = dark ? AppTokens.designSideDark : AppTokens.designSideLight;
    return Container(
      key: const Key('login-compact-ribbon'),
      constraints: const BoxConstraints(minHeight: 72),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [fade, side],
        ),
        borderRadius: BorderRadius.circular(AppTokens.designPanelRadius),
      ),
      padding: const EdgeInsets.fromLTRB(20, 4, 12, 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _loginTagline(strings.appLanguage),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 16,
                    height: 1.3,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -.2,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  _loginBrandBody(strings.appLanguage),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textMuted,
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          const SizedBox(
            key: Key('login-compact-ring'),
            width: 126,
            height: 126 * (100 / 220),
            child: Center(
              child: Ui29BBrandReveal(
                width: 126,
                height: 126 * (100 / 220),
                showNodes: false,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LoginMobileHeader extends StatelessWidget {
  const _LoginMobileHeader({required this.strings, required this.controls});

  final AppStrings strings;
  final Widget controls;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fade = dark ? AppTokens.designFadeDark : AppTokens.designFadeLight;
    final side = dark ? AppTokens.designSideDark : AppTokens.designSideLight;
    return Container(
      key: const Key('login-mobile-topbar'),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [fade, side],
        ),
      ),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        runSpacing: 10,
        spacing: 12,
        children: [
          _LoginBrandLockup(strings: strings),
          controls,
        ],
      ),
    );
  }
}

class _LoginMobileHero extends StatelessWidget {
  const _LoginMobileHero({required this.strings});

  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fade = dark ? AppTokens.designFadeDark : AppTokens.designFadeLight;
    final side = dark ? AppTokens.designSideDark : AppTokens.designSideLight;
    return Container(
      key: const Key('login-compact-ribbon'),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [fade, side],
        ),
      ),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Ui29BBrandReveal(
              key: const Key('login-compact-ring'),
              width: 190,
              height: 190 * (100 / 220),
              showNodes: false,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            _loginTagline(strings.appLanguage),
            maxLines: 3,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 20,
              height: 1.25,
              fontWeight: FontWeight.w600,
              letterSpacing: -.4,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _loginBrandBody(strings.appLanguage),
            maxLines: 3,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: colors.textMuted,
              fontSize: 13,
              height: 1.6,
            ),
          ),
        ],
      ),
    );
  }
}

class _LoginModeLabel extends StatelessWidget {
  const _LoginModeLabel({
    super.key,
    required this.text,
    required this.mutedColor,
    required this.linkColor,
  });

  final String text;
  final Color mutedColor;
  final Color linkColor;

  @override
  Widget build(BuildContext context) {
    final index = text.contains('？') ? text.indexOf('？') : text.indexOf('?');
    if (index < 0 || index == text.length - 1) {
      return Text(
        text,
        style: TextStyle(color: linkColor, fontWeight: FontWeight.w500),
      );
    }
    final cut = index + 1;
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: text.substring(0, cut),
            style: TextStyle(color: mutedColor, fontWeight: FontWeight.w400),
          ),
          TextSpan(
            text: text.substring(cut),
            style: TextStyle(color: linkColor, fontWeight: FontWeight.w500),
          ),
        ],
      ),
    );
  }
}

enum _ServerFieldError { required, invalid }

enum _LoginBannerKind { networkBusy, credentialRestoreFailed }

class _SubmissionFailure {
  const _SubmissionFailure.banner(this.kind) : error = null;
  const _SubmissionFailure.error(this.error) : kind = null;

  final _LoginBannerKind? kind;
  final Object? error;

  bool get isCredentialFailure =>
      kind == null && loginErrorKindOf(error!) == LoginErrorKind.authentication;

  bool get restoresKeyboardFocus =>
      kind == null &&
      switch (loginErrorKindOf(error!)) {
        LoginErrorKind.authentication ||
        LoginErrorKind.network ||
        LoginErrorKind.timeout => true,
        _ => false,
      };

  bool get isFormFailure =>
      kind == null &&
      loginErrorScopeOf(loginErrorKindOf(error!)) == LoginErrorScope.form;

  _LoginError resolve(AppStrings strings) {
    return switch (kind) {
      _LoginBannerKind.networkBusy => _LoginError(
        title: strings.loginFailedTitle,
        body: strings.loginNetworkBusy,
      ),
      _LoginBannerKind.credentialRestoreFailed => _LoginError(
        title: strings.loginFailedTitle,
        body: strings.credentialSaveRestoreFailed,
      ),
      null => _errorTextFor(strings, error!),
    };
  }
}

_LoginError _errorTextFor(AppStrings strings, Object error) {
  switch (loginErrorKindOf(error)) {
    case LoginErrorKind.validation:
      return _LoginError(
        title: strings.loginFailedTitle,
        body: error is LoginValidationException
            ? strings.localizeRuntimeError(error.message)
            : strings.loginErrorEmailRequired,
      );
    case LoginErrorKind.authentication:
      return _LoginError(
        title: strings.loginFailedTitle,
        body: strings.loginErrorAuthenticationBody,
      );
    case LoginErrorKind.accountExists:
      return _LoginError(
        title: strings.loginFailedTitle,
        body: strings.loginErrorAccountExistsBody,
      );
    case LoginErrorKind.network:
      return _LoginError(
        title: strings.loginErrorNetworkTitle,
        body: strings.loginErrorNetworkBody,
      );
    case LoginErrorKind.tls:
      return _LoginError(
        title: strings.loginErrorTlsTitle,
        body: strings.loginErrorTlsBody,
      );
    case LoginErrorKind.permissionDenied:
      return _LoginError(
        title: strings.loginFailedTitle,
        body: strings.runtimeControlPermissionDenied,
      );
    case LoginErrorKind.timeout:
      return _LoginError(
        title: strings.loginErrorNetworkTitle,
        body: strings.loginErrorTimeoutBody,
      );
    case LoginErrorKind.server:
      return _LoginError(
        title: strings.loginFailedTitle,
        body: strings.loginErrorServerBody,
      );
    case LoginErrorKind.rateLimited:
      return _LoginError(
        title: strings.loginFailedTitle,
        body: strings.loginErrorRateLimitedBody,
      );
    case LoginErrorKind.registrationFailed:
      return _LoginError(
        title: strings.loginFailedTitle,
        body: strings.loginErrorRegistrationFailedBody,
      );
    case LoginErrorKind.unknown:
      return _LoginError(title: strings.loginErrorUnknownTitle);
  }
}

class _LoginError {
  const _LoginError({required this.title, this.body});

  final String title;
  final String? body;
}

class _LoginErrorBanner extends StatelessWidget {
  const _LoginErrorBanner({required this.error});

  final _LoginError error;

  @override
  Widget build(BuildContext context) {
    final c = P2WlanColors.of(context);
    final text = c.dangerText;
    return Row(
      key: const Key('login-error-banner'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DesktopIcon('status-alert', size: 18, color: text),
        const SizedBox(width: AppTokens.space8),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                error.title,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.35,
                  fontWeight: FontWeight.w600,
                  color: text,
                ),
              ),
              if (error.body != null) ...[
                const SizedBox(height: 2),
                Text(
                  error.body!,
                  style: TextStyle(fontSize: 12, height: 1.35, color: text),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

String _loginTagline(AppLanguage language) => switch (language) {
  AppLanguage.simplifiedChinese => '让远方的设备，近在手边。',
  AppLanguage.traditionalChinese => '讓遠方的裝置，近在手邊。',
  AppLanguage.english => 'Keep distant devices close at hand.',
  AppLanguage.japanese => '離れたデバイスを、すぐ手の届く場所へ。',
  AppLanguage.korean => '멀리 있는 기기를 가까이에서.',
};

String _loginPanelHeadline(AppLanguage language) => switch (language) {
  AppLanguage.simplifiedChinese => '登录 P2WLAN',
  AppLanguage.traditionalChinese => '登入 P2WLAN',
  AppLanguage.english => 'Sign in to P2WLAN',
  AppLanguage.japanese => 'P2WLAN にサインイン',
  AppLanguage.korean => 'P2WLAN 로그인',
};

String _registerHeadline(AppLanguage language) => switch (language) {
  AppLanguage.simplifiedChinese => '创建账户',
  AppLanguage.traditionalChinese => '建立帳戶',
  AppLanguage.english => 'Create an account',
  AppLanguage.japanese => 'アカウントを作成',
  AppLanguage.korean => '계정 만들기',
};

String _registerSubtitle(AppLanguage language) => switch (language) {
  AppLanguage.simplifiedChinese => '使用邮箱注册到指定的控制服务器。',
  AppLanguage.traditionalChinese => '使用電子郵件註冊到指定的控制伺服器。',
  AppLanguage.english => 'Register with email on the specified control server.',
  AppLanguage.japanese => '指定のコントロールサーバーにメールアドレスで登録します。',
  AppLanguage.korean => '지정된 컨트롤 서버에 이메일로 등록합니다.',
};

String _loginBrandBody(AppLanguage language) => switch (language) {
  AppLanguage.simplifiedChinese => '连接你的电脑、手机和家庭服务器。',
  AppLanguage.traditionalChinese => '連接你的電腦、手機和家庭伺服器。',
  AppLanguage.english => 'Connect your computers, phone and home servers.',
  AppLanguage.japanese => 'パソコン、スマートフォン、自宅サーバーをつなぎます。',
  AppLanguage.korean => '컴퓨터, 휴대폰, 홈 서버를 연결하세요.',
};
