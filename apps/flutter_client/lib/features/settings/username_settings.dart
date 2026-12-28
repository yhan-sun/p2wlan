import 'package:flutter/material.dart';

import '../../app/app_strings.dart';
import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';
import '../../core/api/control_api.dart';

enum _UsernameErrorKind { load, invalid, save }

/// Owns the username draft across category navigation. The server profile is
/// the saved baseline; the text controller remains the only editable value.
class UsernameSettingsController extends ChangeNotifier {
  UsernameSettingsController({String username = ''})
    : _savedUsername = username.trim(),
      text = TextEditingController(text: username.trim()) {
    text.addListener(notifyListeners);
  }

  final TextEditingController text;
  String _savedUsername;
  (String, String)? _account;

  bool get isDirty => text.text.trim() != _savedUsername;

  void _bindAccount(String server, String token, String username) {
    final account = (server.trim(), token);
    if (_account != null && _account != account) {
      _acceptSaved(username, preserveDraft: false);
    }
    _account = account;
  }

  void _acceptSaved(String username, {bool preserveDraft = true}) {
    final hadDraft = isDirty;
    _savedUsername = username.trim();
    if ((!preserveDraft || !hadDraft) && text.text != _savedUsername) {
      text.text = _savedUsername;
    } else {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    text.removeListener(notifyListeners);
    text.dispose();
    super.dispose();
  }
}

/// Usernames are account display names, independent of login email and devices.
class UsernameSettings extends StatefulWidget {
  const UsernameSettings({
    super.key,
    required this.server,
    required this.token,
    this.email = '',
    this.username = '',
    this.onProfileLoaded,
    this.controller,
    this.controlApi,
  });
  final String server;
  final String token;
  final String email;
  final String username;
  final ValueChanged<AccountProfile>? onProfileLoaded;
  final UsernameSettingsController? controller;
  final ControlApi? controlApi;
  @override
  State<UsernameSettings> createState() => _UsernameSettingsState();
}

class _UsernameSettingsState extends State<UsernameSettings> {
  late final ControlApi _api;
  late final bool _ownsApi;
  late UsernameSettingsController _controller;
  late bool _ownsController;
  TextEditingController get _name => _controller.text;
  bool _busy = true;
  bool _loaded = false;
  _UsernameErrorKind? _error;
  String? _saved;
  late String _email;
  var _requestRevision = 0;

  @override
  void initState() {
    super.initState();
    _ownsApi = widget.controlApi == null;
    _api = widget.controlApi ?? ControlApi();
    _attachController();
    _email = widget.email.trim();
    _loaded = _name.text.isNotEmpty;
    _load();
  }

  void _attachController() {
    _ownsController = widget.controller == null;
    _controller =
        widget.controller ??
        UsernameSettingsController(username: widget.username);
    _controller._bindAccount(widget.server, widget.token, widget.username);
  }

  @override
  void didUpdateWidget(covariant UsernameSettings oldWidget) {
    super.didUpdateWidget(oldWidget);
    final accountChanged =
        oldWidget.server != widget.server || oldWidget.token != widget.token;
    if (oldWidget.controller != widget.controller) {
      if (_ownsController) _controller.dispose();
      _attachController();
    } else {
      _controller._bindAccount(widget.server, widget.token, widget.username);
    }
    final nextEmail = widget.email.trim();
    if (accountChanged || nextEmail.isNotEmpty) _email = nextEmail;
    final nextUsername = widget.username.trim();
    if (nextUsername != oldWidget.username.trim()) {
      _controller._acceptSaved(nextUsername);
      _loaded = true;
    }
    if (accountChanged) {
      _saved = null;
      _loaded = _name.text.isNotEmpty;
      _load();
    }
  }

  Future<void> _load() async {
    final revision = ++_requestRevision;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final profile = await _api.accountProfile(
        controlServer: widget.server,
        authToken: widget.token,
      );
      if (!mounted || revision != _requestRevision) return;
      _email = profile.email.isEmpty ? _email : profile.email;
      _controller._acceptSaved(profile.username);
      _loaded = true;
      widget.onProfileLoaded?.call(profile);
    } catch (_) {
      if (mounted && revision == _requestRevision) {
        _error = _UsernameErrorKind.load;
      }
    } finally {
      if (mounted && revision == _requestRevision) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    final name = _name.text.trim();
    if (name.isEmpty ||
        name.runes.length > 32 ||
        RegExp(r'[\x00-\x1f\x7f-\x9f]').hasMatch(name)) {
      setState(() {
        _error = _UsernameErrorKind.invalid;
        _saved = null;
      });
      return;
    }
    final revision = ++_requestRevision;
    setState(() {
      _busy = true;
      _error = null;
      _saved = null;
    });
    try {
      final profile = await _api.accountProfile(
        controlServer: widget.server,
        authToken: widget.token,
        username: _name.text,
      );
      if (!mounted || revision != _requestRevision) return;
      _email = profile.email.isEmpty ? _email : profile.email;
      _controller._acceptSaved(profile.username, preserveDraft: false);
      widget.onProfileLoaded?.call(profile);
      _saved = AppStringsScope.of(context).settingsUsernameSaved;
    } catch (_) {
      if (mounted && revision == _requestRevision) {
        _error = _UsernameErrorKind.save;
      }
    } finally {
      if (mounted && revision == _requestRevision) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  void dispose() {
    if (_ownsApi) _api.close();
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final colors = P2WlanColors.of(context);
    final desktop = AppTokens.isDesktopPlatform(Theme.of(context).platform);
    final inset =
        desktop &&
            MediaQuery.sizeOf(context).width >= 520 &&
            MediaQuery.textScalerOf(context).scale(14) < 18
        ? 10.0
        : 0.0;
    final errorText = switch (_error) {
      _UsernameErrorKind.load => strings.settingsUsernameLoadError,
      _UsernameErrorKind.invalid => strings.settingsUsernameInvalidError,
      _UsernameErrorKind.save => strings.settingsUsernameSaveError,
      null => null,
    };
    return Padding(
      padding: EdgeInsets.only(bottom: 6, left: inset, right: inset),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_email.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                _email,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: colors.textSecondary),
              ),
            ),
          if (_loaded)
            TextField(
              key: const ValueKey('settings-username-field'),
              controller: _name,
              enabled: !_busy,
              maxLength: 32,
              autocorrect: false,
              enableSuggestions: false,
              style: TextStyle(
                fontSize: desktop ? 15 : 13,
                fontWeight: desktop ? FontWeight.w600 : FontWeight.normal,
                color: colors.textPrimary,
              ),
              decoration: InputDecoration(
                labelText: strings.settingsUsername,
                hintText: strings.settingsUsernameHint,
                helperText: desktop ? null : strings.settingsUsernameHelper,
                helperMaxLines: 2,
                helperStyle: TextStyle(
                  fontSize: 12,
                  color: colors.textSecondary,
                ),
                counterText: '',
                errorMaxLines: 3,
                isDense: true,
                filled: !desktop,
                fillColor: desktop ? null : colors.surfaceMuted,
                contentPadding: desktop
                    ? const EdgeInsets.symmetric(horizontal: 8, vertical: 8)
                    : const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(9),
                  borderSide: BorderSide.none,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(9),
                  borderSide: BorderSide.none,
                ),
                focusedBorder: desktop
                    ? OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(
                          color: Theme.of(context).colorScheme.primary,
                          width: 1.5,
                        ),
                      )
                    : null,
                error: errorText == null
                    ? null
                    : Semantics(liveRegion: true, child: Text(errorText)),
              ),
              onChanged: (_) => setState(() {
                _saved = null;
                _error = null;
              }),
              onSubmitted: _busy ? null : (_) => _save(),
            )
          else
            Text(
              strings.settingsUsername,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          if (_busy) ...[
            const SizedBox(height: 6),
            const LinearProgressIndicator(),
          ],
          if (errorText != null && !_loaded)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  errorText,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    fontSize: 12,
                  ),
                ),
              ),
            ),
          if (_saved != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  _saved!,
                  style: TextStyle(fontSize: 12, color: colors.successText),
                ),
              ),
            ),
          const SizedBox(height: 4),
          if (!desktop ||
              _busy ||
              _error != null ||
              _saved != null ||
              _controller.isDirty)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                key: const ValueKey('settings-username-action'),
                onPressed: _busy
                    ? null
                    : _loaded
                    ? _save
                    : _load,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.symmetric(horizontal: desktop ? 0 : 8),
                ),
                child: Text(
                  _loaded
                      ? strings.settingsSaveUsername
                      : strings.settingsReloadUsername,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
