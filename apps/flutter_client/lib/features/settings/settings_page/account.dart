part of '../settings_page.dart';

/// Account & Network: credential state (never the token itself), control
/// server, network id, virtual IP, and Sign out as a bottom danger action.
class _AccountSection extends StatelessWidget {
  const _AccountSection({
    required this.state,
    required this.strings,
    required this.credentialState,
  });

  final _SettingsPageState state;
  final AppStrings strings;
  final String credentialState;

  Future<void> _confirmSignOut(BuildContext context) async {
    final owner = state.widget.statusStore;
    final revision = owner.sessionRevision;
    final confirmed = await showDialog<bool>(
      context: context,
      animationStyle: AppMotion.dialogStyleOf(context),
      builder: (dialogContext) => AnimatedBuilder(
        animation: state.widget.settingsStore,
        builder: (context, _) {
          final dialogStrings = AppStrings.fromCode(
            state.widget.settingsStore.settings.languageCode,
          );
          return AlertDialog(
            title: Text(dialogStrings.signOut),
            content: Text(dialogStrings.signOutImpact),
            actions: [
              TextButton(
                autofocus: true,
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text(dialogStrings.cancel),
              ),
              FilledButton(
                key: const Key('settings-confirm-sign-out'),
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error,
                  foregroundColor: Theme.of(context).colorScheme.onError,
                ),
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(dialogStrings.signOut),
              ),
            ],
          );
        },
      ),
    );
    if (confirmed == true &&
        context.mounted &&
        state.mounted &&
        !state._saving &&
        identical(state.widget.statusStore, owner) &&
        owner.sessionRevision == revision) {
      state.widget.onLogout?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final saving = state._saving;
    final desktop = _usesDesktopSettings(context);
    final gap = SizedBox(height: desktop ? 8 : 16);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SettingsGroup(
          title: strings.settingsAccountCurrentLabel,
          headingAction: state.widget.onLogout == null
              ? null
              : TextButton(
                  key: const Key('settings-sign-out'),
                  onPressed: saving ? null : () => _confirmSignOut(context),
                  style: TextButton.styleFrom(
                    foregroundColor: theme.colorScheme.error,
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: Text(strings.signOut),
                ),
          children: [
            if (state.widget.settingsStore.settings.authToken.trim().isNotEmpty)
              UsernameSettings(
                key: ValueKey((
                  state.widget.settingsStore.settings.controlServer,
                  state.widget.settingsStore.settings.authToken,
                )),
                server: state.widget.settingsStore.settings.controlServer,
                token: state.widget.settingsStore.settings.authToken,
                email: state.widget.settingsStore.settings.accountEmail,
                username: state.widget.settingsStore.settings.accountUsername,
                onProfileLoaded: state._rememberAccountProfile,
                controller: state._usernameController,
                controlApi: state._controlApi,
              )
            else if (state.widget.settingsStore.settings.accountEmail
                    .trim()
                    .isNotEmpty ||
                state.widget.settingsStore.settings.accountUsername
                    .trim()
                    .isNotEmpty)
              _CachedAccountIdentity(
                email: state.widget.settingsStore.settings.accountEmail,
                username: state.widget.settingsStore.settings.accountUsername,
                strings: strings,
              ),
            if (state.widget.onReauthenticate != null) ...[
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: const ValueKey('settings-reauthenticate'),
                    onPressed: saving ? null : state.widget.onReauthenticate,
                    icon: const Icon(Icons.login_rounded, size: 16),
                    label: Text(strings.signInAgain),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                  ),
                ),
              ),
            ],
            _PreferenceRow(
              label: strings.credentialSectionTitle,
              subtitle: credentialState,
              value: state._showTokenField
                  ? strings.hideCredential
                  : strings.changeCredential,
              onTap: saving
                  ? null
                  : () => state._updateState(
                      () => state._showTokenField = !state._showTokenField,
                    ),
            ),
            if (state._showTokenField) ...[
              const SizedBox(height: AppTokens.space4),
              _SettingsField(
                controller: state._authTokenController,
                label: strings.authToken,
                helper: strings.credentialChangeHelper,
                obscureText: true,
                textInputAction: TextInputAction.next,
              ),
              gap,
            ],
          ],
        ),
        _SettingsGroup(
          title: strings.settingsConnectionSectionLabel,
          children: [
            _SettingsField(
              controller: state._controlServerController,
              focusNode: state._focusFor(state._controlServerController),
              errorText: state._fieldErrorText(
                state._controlServerController,
                strings,
              ),
              onChanged: (_) =>
                  state._clearFieldError(state._controlServerController),
              label: strings.controlServer,
              helper: strings.controlServerHelper,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.next,
            ),
            gap,
            _SettingsField(
              controller: state._networkIdController,
              focusNode: state._focusFor(state._networkIdController),
              errorText: state._fieldErrorText(
                state._networkIdController,
                strings,
              ),
              onChanged: (_) =>
                  state._clearFieldError(state._networkIdController),
              label: strings.networkId,
              helper: strings.networkIdHelper,
              textInputAction: TextInputAction.next,
            ),
            gap,
            _SettingsField(
              controller: state._virtualIpController,
              focusNode: state._focusFor(state._virtualIpController),
              errorText: state._fieldErrorText(
                state._virtualIpController,
                strings,
              ),
              onChanged: (_) =>
                  state._clearFieldError(state._virtualIpController),
              label: strings.requestedVirtualIp,
              helper: strings.requestedVirtualIpHelperSettings,
              textInputAction: TextInputAction.done,
              onSubmitted: saving
                  ? null
                  : (_) => state._saveCategory(SettingsCategory.accountNetwork),
            ),
          ],
        ),
      ],
    );
  }
}

class _CachedAccountIdentity extends StatelessWidget {
  const _CachedAccountIdentity({
    required this.email,
    required this.username,
    required this.strings,
  });

  final String email;
  final String username;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            username.trim().isEmpty
                ? strings.settingsUsernameNotSet
                : username.trim(),
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: colors.textPrimary,
            ),
          ),
          if (email.trim().isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              email.trim(),
              style: TextStyle(fontSize: 13, color: colors.textSecondary),
            ),
          ],
          const SizedBox(height: 6),
          Text(
            strings.settingsAccountCached,
            style: TextStyle(fontSize: 12, color: colors.textMuted),
          ),
        ],
      ),
    );
  }
}
