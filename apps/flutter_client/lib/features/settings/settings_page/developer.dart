part of '../settings_page.dart';

class _DeveloperSection extends StatelessWidget {
  const _DeveloperSection({
    required this.state,
    required this.strings,
    required this.about,
  });
  final _SettingsPageState state;
  final AppStrings strings;
  final bool about;

  @override
  Widget build(BuildContext context) {
    final desktop = _usesDesktopSettings(context);
    final showAbout = !desktop || about;
    final status = state.widget.statusStore;
    final daemon = status.daemonController;
    final clientBuild = daemon.clientBuildInfo;
    final daemonBuild = daemon.lastDaemonBuildInfo;
    final canControl = state._capabilities.canControlLocalDaemon;
    final preparation = ClientUpdatePreparationScope.maybeOf(context);
    final updateResult = state._updateCheckResult ?? preparation?.offer;
    final nativeBuildInfo = state._nativeBuildInfo;
    final vpnEngineStatus = state._vpnEngineStatus;
    final details = <(String, String)>[
      (strings.clientBuildIdentity, clientBuild.appVersion),
      (strings.buildCommitLabel, clientBuild.gitCommit),
      (strings.buildIdLabel, clientBuild.buildId),
      (strings.buildDirtyLabel, clientBuild.dirtyLabel),
      (strings.buildDiffHashLabel, clientBuild.diffHash),
      (strings.buildProfileLabel, clientBuild.profile),
      if (canControl && daemonBuild != null) ...[
        (strings.daemonBuildIdentity, daemonBuild.appVersion),
        (strings.buildCommitLabel, daemonBuild.gitCommit),
        (strings.buildIdLabel, daemonBuild.buildId),
        (strings.buildDirtyLabel, daemonBuild.dirtyLabel),
        (strings.buildDiffHashLabel, daemonBuild.diffHash),
        (strings.buildProfileLabel, daemonBuild.profile),
      ],
    ];
    final copyDetails = <(String, String)>[
      ...details,
      if (nativeBuildInfo != null) ...[
        (strings.nativeEngineVersionLabel, nativeBuildInfo.engineVersion),
        (strings.nativeTargetLabel, nativeBuildInfo.target),
        (strings.nativeArchLabel, nativeBuildInfo.arch),
        (strings.nativeAbiVersionLabel, nativeBuildInfo.abiVersion.toString()),
      ],
      if (vpnEngineStatus != null) ...[
        (
          strings.vpnEngineStatusLabel,
          strings.vpnEngineStatusValue(vpnEngineStatus.status),
        ),
        (strings.vpnEngineRevisionLabel, vpnEngineStatus.revision.toString()),
        if (vpnEngineStatus.identity != null)
          (
            strings.vpnEngineGenerationLabel,
            vpnEngineStatus.identity!.generation.toString(),
          ),
        (
          strings.vpnEngineUpdatedAtLabel,
          vpnEngineStatus.updatedAt.toIso8601String(),
        ),
        if (vpnEngineStatus.code != null)
          (strings.vpnEngineCodeLabel, vpnEngineStatus.code!),
      ],
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!about && state.widget.onOpenTroubleshooting != null)
          _SettingsGroup(
            title: strings.troubleshooting,
            children: [
              _PreferenceRow(
                label: strings.diagnosticsOverview,
                subtitle: strings.diagnosticsSubtitle,
                onTap: ModalRoute.of(context) is _SettingsCategoryRoute
                    ? () => Navigator.pop(context, true)
                    : state.widget.onOpenTroubleshooting,
                showDivider: false,
              ),
            ],
          ),
        if (showAbout)
          _SettingsGroup(
            title: strings.settingsAboutGroup,
            children: [
              _PreferenceRow(
                label: strings.settingsAppVersion,
                value: state._clientVersionLabel(strings),
              ),
              _PreferenceRow(
                label: strings.checkForUpdates,
                subtitle: _updateStatus(state, strings, preparation?.offer),
                trailing: OutlinedButton.icon(
                  key: const Key('settings-check-for-updates'),
                  onPressed: state._checkingForUpdates
                      ? null
                      : state._checkForUpdates,
                  icon: state._checkingForUpdates
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded, size: 16),
                  label: Text(
                    state._checkingForUpdates
                        ? strings.checkingForUpdates
                        : strings.checkForUpdates,
                  ),
                ),
              ),
              if (updateResult?.currentVersion != null)
                _SettingsValue(
                  label: strings.currentVersionLabel,
                  value: updateResult!.currentAppVersion,
                ),
              if (updateResult?.update != null)
                _SettingsValue(
                  label: strings.latestVersionLabel,
                  value: updateResult!.update!.version.tag,
                ),
              if (updateResult?.hasUpdate == true &&
                  state._capabilities.canOpenExternalUrls)
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.icon(
                    key: const Key('settings-view-update'),
                    onPressed: () => state._openUpdateRelease(updateResult!),
                    icon: const Icon(Icons.open_in_new_rounded, size: 16),
                    label: Text(strings.viewNewVersion),
                  ),
                ),
              if (desktop &&
                  state._capabilities.canOpenExternalUrls &&
                  preparation?.available == true)
                _UpdatePackageActions(
                  key: ValueKey(updateResult?.update?.version.tag),
                  release: updateResult?.hasUpdate == true
                      ? updateResult
                      : null,
                  preparation: preparation!,
                  store: state.widget.settingsStore,
                ),
              if (updateResult?.status == UpdateCheckStatus.networkError ||
                  updateResult?.status == UpdateCheckStatus.invalidRelease)
                _SettingsErrorNotice(
                  message: _updateErrorText(updateResult!, strings),
                ),
              if (canControl)
                _PreferenceRow(
                  label: strings.localService,
                  value: status.daemonReachable
                      ? strings.daemonRunning
                      : strings.daemonStopped,
                  showDivider: false,
                ),
            ],
          ),
        if (!about && canControl)
          _SettingsGroup(
            title: strings.diagnosticsEndpoint,
            children: [
              if (status.daemonReachable) ...[
                Text(
                  strings.settingsDiagnosticsStoppedHint,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
              ],
              _SettingsField(
                controller: state._diagnosticsUrlController,
                label: strings.diagnosticsUrl,
                hintText: defaultDiagnosticsUrl,
                helper: strings.diagnosticsUrlHelper,
                errorText: state._diagnosticsError?.message(strings),
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.done,
                onSubmitted: state._saving
                    ? null
                    : (_) => state._saveCategory(SettingsCategory.developer),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: status.refreshActivityVisible
                        ? null
                        : status.refresh,
                    icon: const Icon(Icons.refresh, size: 16),
                    label: Text(strings.refreshNow),
                  ),
                  TextButton.icon(
                    onPressed: state._saving
                        ? null
                        : state._resetDiagnosticsUrl,
                    icon: const Icon(Icons.restore, size: 16),
                    label: Text(strings.restoreDefaultUrl),
                  ),
                ],
              ),
            ],
          ),
        if (!about && canControl)
          _SettingsGroup(
            title: strings.settingsLogsGroup,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  key: const Key('settings-upload-current-session-logs'),
                  onPressed: state._saving || state._uploadingLogs
                      ? null
                      : state._uploadCurrentSessionLogs,
                  icon: state._uploadingLogs
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.upload_file_outlined, size: 16),
                  label: Text(
                    state._uploadingLogs
                        ? strings.uploadingLogs
                        : strings.uploadCurrentSessionLogs,
                  ),
                ),
              ),
              if (state._logUploadError case final error?)
                _SettingsErrorNotice(
                  message: localizeLogUploadError(strings, error),
                ),
              _SettingsValue(
                label: strings.clientLogFileLabel,
                value: daemon.clientLogPath,
              ),
              _SettingsValue(
                label: strings.daemonLogFileLabel,
                value: daemon.daemonLogPath,
              ),
              _SettingsValue(
                label: strings.localSettingsFileLabel,
                value: state.widget.settingsStore.configPath ?? '—',
              ),
            ],
          ),
        if (desktop && about)
          _SettingsOverviewFooter(version: state._clientVersionLabel(strings)),
        if (showAbout)
          _SettingsSurface(
            padding: EdgeInsets.zero,
            child: ExpansionTile(
              key: const PageStorageKey('settings-build-details'),
              expansionAnimationStyle: AppMotion.expansionStyleOf(context),
              title: Text(strings.settingsBuildDetails),
              subtitle: Text(strings.settingsBuildDetailsHint),
              tilePadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 8,
              ),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              shape: const Border(),
              collapsedShape: const Border(),
              children: [
                if (state._capabilities.canReadNativeBuildInfo) ...[
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      key: const Key('settings-read-vpn-engine-status'),
                      onPressed: state._vpnEngineStatusLoading
                          ? null
                          : () => state._queryVpnEngineStatus(),
                      icon: state._vpnEngineStatusLoading
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.vpn_key_outlined, size: 18),
                      label: Text(
                        state._vpnEngineStatusLoading
                            ? strings.settingsVpnEngineStatusLoading
                            : strings.settingsVpnEngineStatus,
                      ),
                    ),
                  ),
                  if (state._vpnEngineStatusError != null)
                    _SettingsErrorNotice(
                      message: strings.vpnEngineStatusFailed(
                        state._vpnEngineStatusError!,
                      ),
                    ),
                  if (vpnEngineStatus != null) ...[
                    _SettingsValue(
                      label: strings.vpnEngineStatusLabel,
                      value: strings.vpnEngineStatusValue(
                        vpnEngineStatus.status,
                      ),
                    ),
                    _SettingsValue(
                      label: strings.vpnEngineRevisionLabel,
                      value: vpnEngineStatus.revision.toString(),
                    ),
                    if (vpnEngineStatus.identity != null)
                      _SettingsValue(
                        label: strings.vpnEngineGenerationLabel,
                        value: vpnEngineStatus.identity!.generation.toString(),
                      ),
                    _SettingsValue(
                      label: strings.vpnEngineUpdatedAtLabel,
                      value: vpnEngineStatus.updatedAt.toIso8601String(),
                    ),
                    if (vpnEngineStatus.code != null)
                      _SettingsValue(
                        label: strings.vpnEngineCodeLabel,
                        value: vpnEngineStatus.code!,
                      ),
                  ],
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      key: const Key('settings-read-native-build-info'),
                      onPressed: state._nativeBuildInfoLoading
                          ? null
                          : () => state._queryNativeBuildInfo(),
                      icon: state._nativeBuildInfoLoading
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.memory_outlined, size: 18),
                      label: Text(
                        state._nativeBuildInfoLoading
                            ? strings.settingsNativeBuildInfoLoading
                            : strings.settingsNativeBuildInfo,
                      ),
                    ),
                  ),
                  if (state._nativeBuildInfoError != null)
                    _SettingsErrorNotice(
                      message: strings.nativeBuildInfoFailed(
                        state._nativeBuildInfoError!,
                      ),
                    ),
                  if (nativeBuildInfo != null) ...[
                    _SettingsValue(
                      label: strings.nativeEngineVersionLabel,
                      value: nativeBuildInfo.engineVersion,
                    ),
                    _SettingsValue(
                      label: strings.nativeTargetLabel,
                      value: nativeBuildInfo.target,
                    ),
                    _SettingsValue(
                      label: strings.nativeArchLabel,
                      value: nativeBuildInfo.arch,
                    ),
                    _SettingsValue(
                      label: strings.nativeAbiVersionLabel,
                      value: nativeBuildInfo.abiVersion.toString(),
                    ),
                  ],
                ],
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: const Key('settings-copy-build-details'),
                    onPressed: () async {
                      final scope = AppNoticeScope.ownerOf(context);
                      await Clipboard.setData(
                        ClipboardData(
                          text: copyDetails
                              .map((row) => '${row.$1}: ${row.$2}')
                              .join('\n'),
                        ),
                      );
                      if (context.mounted) {
                        showAppNotice(
                          context,
                          scope: scope,
                          content: Text(strings.copied),
                        );
                      }
                    },
                    icon: const Icon(Icons.copy_outlined, size: 18),
                    label: Text(strings.settingsCopyDetails),
                  ),
                ),
                for (final row in details)
                  _SettingsValue(label: row.$1, value: row.$2),
              ],
            ),
          ),
        if (state.widget.settingsStore.lastError != null) ...[
          const SizedBox(height: 16),
          _SettingsErrorNotice(
            message: strings.localizeRuntimeError(
              state.widget.settingsStore.lastError!,
            ),
          ),
        ],
      ],
    );
  }

  String _updateStatus(
    _SettingsPageState state,
    AppStrings strings,
    UpdateCheckResult? offered,
  ) {
    if (state._checkingForUpdates) return strings.checkingForUpdates;
    final result = state._updateCheckResult ?? offered;
    if (result == null) return strings.updateNotChecked;
    return switch (result.status) {
      UpdateCheckStatus.upToDate => strings.updateUpToDate,
      UpdateCheckStatus.updateAvailable => strings.updateAvailableStatus(
        result.update!.version.tag,
      ),
      UpdateCheckStatus.developmentBuild => strings.updateDevelopmentBuild,
      UpdateCheckStatus.invalidRelease => strings.updateInvalidRelease,
      UpdateCheckStatus.networkError => strings.updateCheckFailed,
    };
  }

  String _updateErrorText(UpdateCheckResult result, AppStrings strings) {
    return switch (result.status) {
      UpdateCheckStatus.invalidRelease => strings.updateInvalidRelease,
      UpdateCheckStatus.networkError => strings.updateCheckFailed,
      _ => strings.updateCheckFailed,
    };
  }
}
