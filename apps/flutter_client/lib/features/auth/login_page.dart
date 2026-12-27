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
  final _formContentKey = GlobalKey();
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

  Widget _formSize({required BuildContext context, required Widget child}) {
    // A zero-duration RenderAnimatedSize can request layout during layout.
    // Keep the same autofill/focus subtree when the accessibility setting flips.
    final content = KeyedSubtree(key: _formContentKey, child: child);
    final duration = AppMotion.durationOf(context);
    if (duration == Duration.zero) return content;
    return AnimatedSize(
      duration: duration,
      curve: AppMotion.curve,
      alignment: Alignment.topCenter,
      child: content,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scopedStrings = AppStringsScope.of(context);
    final effectiveLanguageCode =
        widget.languageCode ??
        _localLanguageCode ??
        scopedStrings.appLanguage.code;
    final strings = AppStrings.fromCode(effectiveLanguageCode);

    Widget buildBody(BuildContext themedContext) {
      final theme = Theme.of(themedContext);
      final colors = P2WlanColors.of(themedContext);
      final isDark = theme.brightness == Brightness.dark;
      final desktop = AppTokens.isDesktopPlatform(theme.platform);
      final desktopCopy = _capabilities.canActAsLocalVpnNode;
      final size = MediaQuery.sizeOf(themedContext);
      final compactWidth = size.width < 600;
      final narrowWidth = size.width < 400;
      final serverErrorText = switch (_serverError) {
        _ServerFieldError.required => strings.loginServerRequiredTitle,
        _ServerFieldError.invalid => strings.loginErrorInvalidServerTitle,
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
      final cardHeight = (size.height - 48).clamp(520.0, 684.0).toDouble();
      final compactLargeText =
          compactWidth && MediaQuery.textScalerOf(themedContext).scale(14) > 18;
      final formInset = wideLogin
          ? 0.0
          : compactLargeText
          ? 0.0
          : (compactWidth ? 16.0 : 20.0);

      final headerBar = _LoginHeaderBar(
        desktop: desktop,
        isDark: isDark,
        submitting: _submitting,
        strings: strings,
        showBrand: !wideLogin,
        onSelectLanguage: _selectLanguage,
        onToggleTheme: () => unawaited(_toggleTheme(isDark)),
      );

      final formBody = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (wideLogin) const SizedBox(height: 76),
          if (wideLogin) ...[
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                _loginPanelHeadline(strings.appLanguage),
                key: const Key('login-wide-title'),
                style: TextStyle(
                  fontSize: 26,
                  height: 1.22,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -.5,
                  color: theme.colorScheme.onSurface,
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
          if (widget.isReauthentication) ...[
            Text(strings.signInAgain, style: theme.textTheme.headlineSmall),
            const SizedBox(height: AppTokens.space8),
          ],
          // Keep the server instructions and form in the first viewport
          // instead of repeating setup copy at large text sizes.
          if (widget.isReauthentication ||
              !compactWidth ||
              MediaQuery.textScalerOf(themedContext).scale(14) <= 18)
            AppEntrance(
              identity: (
                widget.isReauthentication,
                desktopCopy,
                strings.appLanguage.code,
              ),
              travel: 0,
              child: Text(
                widget.isReauthentication
                    ? strings.reauthSubtitle
                    : desktopCopy
                    ? strings.loginSubtitleDesktop
                    : strings.loginSubtitleMobile,
                key: ValueKey(
                  'subtitle-${widget.isReauthentication}-${strings.appLanguage.code}',
                ),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.textSecondary,
                ),
              ),
            ),
          SizedBox(
            height: narrowWidth
                ? AppTokens.space8
                : wideLogin
                ? 18
                : AppTokens.space20,
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              color: wideLogin
                  ? Colors.transparent
                  : Ui29BVisual.panelSurface(themedContext),
              borderRadius: BorderRadius.circular(wideLogin ? 0 : 20),
              border: wideLogin
                  ? null
                  : Border.all(color: Ui29BVisual.panelBorder(themedContext)),
              boxShadow: wideLogin
                  ? null
                  : [
                      BoxShadow(
                        color: Ui29BVisual.isDark(themedContext)
                            ? const Color(0x22000000)
                            : const Color(0x0C16325C),
                        blurRadius: 18,
                      ),
                    ],
            ),
            child: Padding(
              padding: EdgeInsets.all(formInset),
              child: _formSize(
                context: themedContext,
                child: AutofillGroup(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        key: const ValueKey('login-server'),
                        controller: _controlServerController,
                        style: TextStyle(
                          fontSize: 14,
                          height: 1.4,
                          color: theme.colorScheme.onSurface,
                        ),
                        focusNode: _serverFocus,
                        onChanged: (_) => _clearErrors(server: true),
                        onSubmitted: (_) => _identifierFocus.requestFocus(),
                        decoration: InputDecoration(
                          labelText: strings.loginServerAddress,
                          helperText: serverErrorText == null
                              ? strings.loginServerRequiredHelper
                              : null,
                          helperMaxLines: 12,
                          errorText: serverErrorText,
                          errorMaxLines: 10,
                          isDense: wideLogin ? false : null,
                          contentPadding: wideLogin
                              ? const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 14,
                                )
                              : null,
                          constraints: wideLogin
                              ? const BoxConstraints(minHeight: 54)
                              : null,
                        ),
                        autocorrect: false,
                        enableSuggestions: false,
                        keyboardType: TextInputType.url,
                        textInputAction: TextInputAction.next,
                        enabled: !_submitting,
                      ),
                      if (_serverError != null) ...[
                        const SizedBox(height: AppTokens.space6),
                        Text(
                          _serverError == _ServerFieldError.invalid
                              ? strings.loginErrorInvalidServerBody
                              : strings.loginServerRequiredHelper,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.error,
                          ),
                        ),
                      ],
                      SizedBox(height: wideLogin ? 18 : AppTokens.space12),
                      TextField(
                        key: const ValueKey('login-identifier'),
                        controller: _emailController,
                        style: TextStyle(
                          fontSize: 14,
                          height: 1.4,
                          color: theme.colorScheme.onSurface,
                        ),
                        focusNode: _identifierFocus,
                        enabled: !_submitting,
                        onChanged: (_) => _clearErrors(identifier: true),
                        decoration: InputDecoration(
                          labelText: _register
                              ? strings.email
                              : strings.loginIdentifier,
                          errorText: identifierErrorText,
                          errorMaxLines: 10,
                          isDense: wideLogin ? false : null,
                          contentPadding: wideLogin
                              ? const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 14,
                                )
                              : null,
                          constraints: wideLogin
                              ? const BoxConstraints(minHeight: 54)
                              : null,
                        ),
                        autocorrect: false,
                        enableSuggestions: false,
                        keyboardType: _register
                            ? TextInputType.emailAddress
                            : TextInputType.text,
                        autofillHints: const [AutofillHints.email],
                        textInputAction: TextInputAction.next,
                        onSubmitted: (_) => _passwordFocus.requestFocus(),
                      ),
                      SizedBox(height: wideLogin ? 18 : AppTokens.space12),
                      TextField(
                        key: const ValueKey('login-password'),
                        controller: _passwordController,
                        style: TextStyle(
                          fontSize: 14,
                          height: 1.4,
                          color: theme.colorScheme.onSurface,
                        ),
                        focusNode: _passwordFocus,
                        enabled: !_submitting,
                        onChanged: (_) => _clearErrors(password: true),
                        decoration: InputDecoration(
                          labelText: strings.password,
                          errorText: passwordErrorText,
                          errorMaxLines: 10,
                          isDense: wideLogin ? false : null,
                          contentPadding: wideLogin
                              ? const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 14,
                                )
                              : null,
                          constraints: wideLogin
                              ? const BoxConstraints(minHeight: 54)
                              : null,
                          suffixIcon: IconButton(
                            tooltip: _showPassword
                                ? strings.hidePassword
                                : strings.showPassword,
                            onPressed: _submitting
                                ? null
                                : () => setState(
                                    () => _showPassword = !_showPassword,
                                  ),
                            icon: Icon(
                              _showPassword
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                            ),
                          ),
                        ),
                        autocorrect: false,
                        enableSuggestions: false,
                        obscureText: !_showPassword,
                        autofillHints: [
                          _register
                              ? AutofillHints.newPassword
                              : AutofillHints.password,
                        ],
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => _submitting ? null : _submit(),
                      ),
                      if (formFailure) ...[
                        const SizedBox(height: AppTokens.space8),
                        Semantics(
                          key: _submissionErrorKey,
                          liveRegion: true,
                          child: _LoginErrorBanner(error: activeBanner!),
                        ),
                      ],
                      SizedBox(height: wideLogin ? 22 : AppTokens.space16),
                      Ui29BGradientAction(
                        enabled: !_submitting,
                        radius: 14,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight: desktop
                                ? wideLogin
                                      ? 48
                                      : AppTokens.desktopControlHeight
                                : AppTokens.minTouchTarget,
                          ),
                          child: FilledButton.icon(
                            onPressed: _submitting ? null : _submit,
                            style: FilledButton.styleFrom(
                              backgroundColor: Colors.transparent,
                              disabledBackgroundColor: Colors.transparent,
                              foregroundColor: Ui29BVisual.isDark(themedContext)
                                  ? Ui29BVisual.darkActionForeground
                                  : Colors.white,
                              disabledForegroundColor:
                                  Ui29BVisual.isDark(themedContext)
                                  ? const Color(0x99061C1A)
                                  : const Color(0xCCFFFFFF),
                              elevation: 0,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 18,
                                vertical: 10,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            icon:
                                _submitting &&
                                    !MediaQuery.disableAnimationsOf(
                                      themedContext,
                                    )
                                ? const SizedBox.square(
                                    dimension: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : Icon(
                                    _register
                                        ? Icons.person_add_outlined
                                        : Icons.login_rounded,
                                  ),
                            label: AppEntrance(
                              identity: (
                                _submitting,
                                _register,
                                strings.appLanguage.code,
                              ),
                              travel: 0,
                              child: Text(
                                _submitting
                                    ? (_register
                                          ? strings.creatingAccount
                                          : strings.signingIn)
                                    : (_register
                                          ? strings.createAccount
                                          : strings.signIn),
                                key: ValueKey(
                                  'submit-$_submitting-$_register-${strings.appLanguage.code}',
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (!widget.isReauthentication)
                        TextButton(
                          onPressed: _submitting ? null : _toggleMode,
                          child: AppEntrance(
                            identity: (_register, strings.appLanguage.code),
                            travel: 0,
                            child: Text(
                              _register
                                  ? strings.alreadyHaveAccount
                                  : strings.noAccountYet,
                              key: ValueKey(
                                'mode-toggle-$_register-${strings.appLanguage.code}',
                              ),
                            ),
                          ),
                        ),
                      if (widget.onCancel != null)
                        TextButton(
                          key: const ValueKey('login-cancel'),
                          onPressed: _submitting ? null : widget.onCancel,
                          child: Text(strings.cancel),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: AppTokens.space12),
          ConstrainedBox(
            key: formFailure ? null : _submissionErrorKey,
            constraints: const BoxConstraints(minHeight: 64),
            child: AppEntrance(
              identity: (activeBanner?.title, activeBanner?.body, formFailure),
              travel: 0,
              child: activeBanner == null || formFailure
                  ? const SizedBox.shrink()
                  : Semantics(
                      liveRegion: true,
                      child: _LoginErrorBanner(error: activeBanner),
                    ),
            ),
          ),
        ],
      );

      final contentColumn = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          headerBar,
          if (!wideLogin &&
              compactWidth &&
              size.height >= 700 &&
              MediaQuery.textScalerOf(context).scale(15.5) <= 22) ...[
            const SizedBox(height: 14),
            _LoginCompactRibbon(strings: strings),
            const SizedBox(height: 16),
          ] else
            SizedBox(
              height: narrowWidth ? AppTokens.space16 : AppTokens.space20,
            ),
          if (!wideLogin) formBody,
        ],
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
                Ui29BBackdrop(
                  child: SafeArea(
                    minimum: EdgeInsets.only(top: safeTop),
                    child: Center(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 32,
                          vertical: 24,
                        ),
                        child: _WideLoginFrame(
                          height: cardHeight,
                          brandPanel: _LoginBrandPanel(strings: strings),
                          controlsPanel: headerBar,
                          formPanel: formBody,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      }
      return PopScope(
        canPop: !_submitting,
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: Stack(
            children: [
              ?windowsDrag,
              Ui29BBackdrop(
                showRibbon: !compactWidth,
                child: SafeArea(
                  minimum: EdgeInsets.only(top: safeTop),
                  child: Center(
                    child: SingleChildScrollView(
                      padding: EdgeInsets.fromLTRB(
                        compactWidth ? AppTokens.space20 : AppTokens.space28,
                        narrowWidth ? AppTokens.space16 : AppTokens.space24,
                        compactWidth ? AppTokens.space20 : AppTokens.space28,
                        narrowWidth ? AppTokens.space20 : AppTokens.space28,
                      ),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 420),
                        child: contentColumn,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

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

class _LoginHeaderBar extends StatelessWidget {
  const _LoginHeaderBar({
    required this.desktop,
    required this.isDark,
    required this.submitting,
    required this.strings,
    required this.showBrand,
    required this.onSelectLanguage,
    required this.onToggleTheme,
  });

  final bool desktop;
  final bool showBrand;
  final bool isDark;
  final bool submitting;
  final AppStrings strings;
  final ValueChanged<String> onSelectLanguage;
  final VoidCallback onToggleTheme;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final controlHeight = desktop
        ? AppTokens.desktopControlHeight
        : AppTokens.minTouchTarget;
    final controlRadius = desktop ? AppTokens.radiusSm : AppTokens.radiusMd;
    return LayoutBuilder(
      builder: (context, constraints) {
        final textScale = MediaQuery.textScalerOf(context).scale(13) / 13;
        final selectWidth = (132 * textScale).clamp(
          120.0,
          (constraints.maxWidth - controlHeight - AppTokens.space8).clamp(
            120.0,
            188.0,
          ),
        );
        final brand = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const P2WlanBrandMark(size: 30),
            const SizedBox(width: AppTokens.space8),
            Flexible(
              child: Text(
                p2wlanAppName,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.3,
                  color: theme.colorScheme.onSurface,
                ),
              ),
            ),
          ],
        );
        final controls = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppSelect<String>(
              key: const ValueKey('login-language-select'),
              width: selectWidth,
              leadingIcon: Icons.language_rounded,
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
            const SizedBox(width: AppTokens.space8),
            Tooltip(
              message: strings.themeSwitchTooltip,
              child: SizedBox(
                width: controlHeight,
                height: controlHeight,
                child: OutlinedButton(
                  key: const ValueKey('login-theme-toggle'),
                  onPressed: submitting ? null : onToggleTheme,
                  style: OutlinedButton.styleFrom(
                    padding: EdgeInsets.zero,
                    backgroundColor: colors.surfaceElevated,
                    foregroundColor: colors.textSecondary,
                    side: BorderSide(color: colors.border),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(controlRadius),
                    ),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: AnimatedSwitcher(
                    duration: AppMotion.feedbackDurationOf(context),
                    switchInCurve: AppMotion.revealCurve,
                    switchOutCurve: AppMotion.collapseCurve,
                    layoutBuilder: AppMotion.iconLayout,
                    transitionBuilder: AppMotion.iconTransition,
                    child: Icon(
                      isDark
                          ? Icons.light_mode_outlined
                          : Icons.dark_mode_outlined,
                      key: ValueKey(isDark),
                      size: 18,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
        if (!showBrand) {
          return SizedBox(
            width: double.infinity,
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: controls,
            ),
          );
        }
        return SizedBox(
          width: double.infinity,
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: AppTokens.space12,
            runSpacing: AppTokens.space10,
            children: [brand, controls],
          ),
        );
      },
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
        Icon(Icons.error_outline_rounded, size: 18, color: text),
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

class _WideLoginFrame extends StatelessWidget {
  const _WideLoginFrame({
    required this.height,
    required this.brandPanel,
    required this.controlsPanel,
    required this.formPanel,
  });

  final double height;
  final Widget brandPanel;
  final Widget controlsPanel;
  final Widget formPanel;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(26);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 1060),
      child: SizedBox(
        height: height,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(color: Ui29BVisual.panelBorder(context)),
            boxShadow: Ui29BVisual.panelShadow(context),
          ),
          child: ClipRRect(
            borderRadius: radius,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(flex: 48, child: brandPanel),
                Expanded(
                  flex: 52,
                  child: ColoredBox(
                    key: const Key('login-wide-form-panel'),
                    color: Ui29BVisual.panelSurface(context),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Language/theme stay pinned at the top-right; the
                        // title-through-registration block is centered in the
                        // remaining space and scrolls when short/large/keyboard.
                        Padding(
                          padding: const EdgeInsets.fromLTRB(34, 18, 26, 0),
                          child: Align(
                            alignment: AlignmentDirectional.centerEnd,
                            child: controlsPanel,
                          ),
                        ),
                        Expanded(
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              final minHeight = (constraints.maxHeight - 32)
                                  .clamp(0.0, double.infinity);
                              return SingleChildScrollView(
                                key: const Key('login-wide-scroll'),
                                padding: const EdgeInsets.fromLTRB(
                                  34,
                                  8,
                                  34,
                                  24,
                                ),
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    minHeight: minHeight,
                                  ),
                                  child: Center(
                                    child: ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        maxWidth: 430,
                                      ),
                                      child: formPanel,
                                    ),
                                  ),
                                ),
                              );
                            },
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
      ),
    );
  }
}

class _LoginBrandPanel extends StatelessWidget {
  const _LoginBrandPanel({required this.strings});

  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: _brandFaceTheme(context),
      child: Stack(
        key: const Key('login-wide-brand-panel'),
        fit: StackFit.expand,
        children: [
          const DecoratedBox(
            decoration: BoxDecoration(gradient: Ui29BVisual.heroGradient),
          ),
          Positioned(
            left: -80,
            top: -70,
            child: IgnorePointer(
              child: Container(
                width: 280,
                height: 280,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      Ui29BVisual.ribbonTeal.withValues(alpha: .16),
                      Ui29BVisual.ribbonTeal.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            right: -60,
            bottom: -90,
            child: IgnorePointer(
              child: Container(
                width: 300,
                height: 300,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      Ui29BVisual.ribbonViolet.withValues(alpha: .19),
                      Ui29BVisual.ribbonViolet.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(34, 32, 34, 32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const P2WlanBrandMark(size: 34),
                    const SizedBox(width: 10),
                    Text(
                      p2wlanAppName,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 22,
                        height: 1.1,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -.5,
                      ),
                    ),
                  ],
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        // Fit the shared 450x205 canvas without cropping its
                        // internal node/halo margins on either side.
                        final byHeight = constraints.maxHeight * (450 / 205);
                        final width = constraints.maxWidth < byHeight
                            ? constraints.maxWidth
                            : byHeight;
                        final height = width * (205 / 450);
                        return Center(
                          child: Ui29BBrandReveal(
                            key: const Key('login-wide-brand-ring'),
                            width: width,
                            height: height,
                          ),
                        );
                      },
                    ),
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _loginTagline(strings.appLanguage),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 26,
                        height: 1.24,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -.5,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      _loginBrandBody(strings.appLanguage),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: const Color(0xFFEAF4FF).withValues(alpha: .78),
                        fontSize: 13.5,
                        height: 1.6,
                      ),
                    ),
                  ],
                ),
              ],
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
    return Container(
      key: const Key('login-compact-ribbon'),
      height: 112,
      decoration: BoxDecoration(
        gradient: Ui29BVisual.heroGradient,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0x1FFFFFFF)),
        boxShadow: [
          BoxShadow(
            color: Ui29BVisual.accent(context).withValues(alpha: .14),
            blurRadius: 18,
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 14, 12),
          child: Row(
            children: [
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    _loginCompactTagline(strings.appLanguage),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15.5,
                      height: 1.35,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -.2,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Theme(
                data: _brandFaceTheme(context),
                child: const SizedBox(
                  key: Key('login-compact-ring'),
                  width: 150,
                  height: 150 * (205 / 450),
                  child: Center(
                    child: P2WlanDoubleRing(
                      width: 150,
                      height: 150 * (205 / 450),
                      state: P2WlanDoubleRingState.connected,
                      progress: 1,
                      showNodes: true,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

ThemeData _brandFaceTheme(BuildContext context) {
  final theme = Theme.of(context);
  return theme.copyWith(
    brightness: Brightness.dark,
    colorScheme: theme.colorScheme.copyWith(brightness: Brightness.dark),
  );
}

String _loginTagline(AppLanguage language) => switch (language) {
  AppLanguage.simplifiedChinese => '让远方的设备，近在手边。',
  AppLanguage.traditionalChinese => '讓遠方的裝置，近在手邊。',
  AppLanguage.english => 'Keep distant devices close at hand.',
  AppLanguage.japanese => '離れたデバイスを、すぐ手の届く場所へ。',
  AppLanguage.korean => '멀리 있는 기기를 가까이에서.',
};

String _loginCompactTagline(AppLanguage language) => switch (language) {
  AppLanguage.simplifiedChinese => '让远方的设备，\n近在手边。',
  AppLanguage.traditionalChinese => '讓遠方的裝置，\n近在手邊。',
  AppLanguage.english => 'Keep distant devices\nclose at hand.',
  AppLanguage.japanese => '離れたデバイスを、\nすぐ手の届く場所へ。',
  AppLanguage.korean => '멀리 있는 기기를\n가까이에서.',
};

String _loginPanelHeadline(AppLanguage language) => switch (language) {
  AppLanguage.simplifiedChinese => '登录 P2WLAN',
  AppLanguage.traditionalChinese => '登入 P2WLAN',
  AppLanguage.english => 'Sign in to P2WLAN',
  AppLanguage.japanese => 'P2WLAN にサインイン',
  AppLanguage.korean => 'P2WLAN 로그인',
};

String _loginBrandBody(AppLanguage language) => switch (language) {
  AppLanguage.simplifiedChinese => '用一个虚拟局域网连接电脑、手机和存储设备。',
  AppLanguage.traditionalChinese => '用一個虛擬區域網路連接電腦、手機與儲存裝置。',
  AppLanguage.english =>
    'Connect computers, phones and home storage on one virtual LAN.',
  AppLanguage.japanese => '仮想 LAN でパソコン、スマートフォン、家庭内ストレージをつなぎます。',
  AppLanguage.korean => '하나의 가상 LAN으로 컴퓨터, 휴대폰, 홈 스토리지를 연결합니다.',
};
