part of '../settings_page.dart';

extension _SettingsPageActions on _SettingsPageState {
  Future<void> _queryVpnEngineStatus() async {
    if (_vpnEngineStatusLoading) return;
    _updateState(() {
      _vpnEngineStatusLoading = true;
      _vpnEngineStatus = null;
      _vpnEngineStatusError = null;
    });
    try {
      final status = await queryVpnEngineStatus();
      if (!mounted) return;
      _updateState(() => _vpnEngineStatus = status);
    } on VpnEngineStatusException catch (error) {
      if (!mounted) return;
      _updateState(() => _vpnEngineStatusError = error.code);
    } catch (_) {
      if (!mounted) return;
      _updateState(
        () => _vpnEngineStatusError = 'VPN_ENGINE_STATUS_QUERY_FAILED',
      );
    } finally {
      if (mounted) _updateState(() => _vpnEngineStatusLoading = false);
    }
  }

  Future<void> _queryNativeBuildInfo() async {
    if (_nativeBuildInfoLoading) return;
    _updateState(() {
      _nativeBuildInfoLoading = true;
      _nativeBuildInfo = null;
      _nativeBuildInfoError = null;
    });
    try {
      final info = await queryNativeBuildInfo();
      if (!mounted) return;
      _updateState(() => _nativeBuildInfo = info);
    } on NativeBuildInfoException catch (error) {
      if (!mounted) return;
      _updateState(() => _nativeBuildInfoError = error.code);
    } catch (_) {
      if (!mounted) return;
      _updateState(() => _nativeBuildInfoError = 'NATIVE_QUERY_FAILED');
    } finally {
      if (mounted) _updateState(() => _nativeBuildInfoLoading = false);
    }
  }

  /// Whether the given category currently has edits that differ from the
  /// persisted values. Language / theme are immediate-save and never count as
  /// dirty. Values are normalized (trimmed, int MTU, normalized pool/behavior)
  /// so a pure-space or equivalent normalized value never shows Save forever.
  bool _categoryDirty(SettingsCategory category) {
    final settings = widget.settingsStore.settings;
    switch (category) {
      case SettingsCategory.appearance:
      case SettingsCategory.about:
        return false;
      case SettingsCategory.general:
        return _deviceNameController.text.trim() !=
                settings.deviceName.trim() ||
            (_capabilities.canUseSystemTray &&
                normalizeCloseBehavior(_closeBehavior) !=
                    normalizeCloseBehavior(settings.closeBehavior));
      case SettingsCategory.accountNetwork:
        // A non-empty token draft counts; an empty token field means "keep the
        // stored credential" and is not a change.
        return _authTokenController.text.trim().isNotEmpty ||
            _controlServerController.text.trim() !=
                settings.controlServer.trim() ||
            _networkIdController.text.trim() != settings.networkId.trim() ||
            _virtualIpController.text.trim() != settings.virtualIp.trim();
      case SettingsCategory.advancedNetwork:
        final mtuText = _mtuController.text.trim();
        return _overlayCidrController.text.trim() !=
                settings.overlayCidr.trim() ||
            _tunInterfaceController.text.trim() !=
                settings.effectiveTunInterface.trim() ||
            int.tryParse(mtuText) != settings.mtu ||
            _udpBindController.text.trim() != settings.udpBind.trim() ||
            _udpAdvertiseController.text.trim() !=
                settings.udpAdvertise.trim() ||
            normalizeSocketPool(_socketPool) !=
                normalizeSocketPool(settings.socketPool) ||
            _relayServersController.text.trim() !=
                settings.relayServers.trim() ||
            (_capabilities.canConfigureTransportOverrides &&
                _desktopTransportOverrides !=
                    settings.desktopTransportOverrides);
      case SettingsCategory.developer:
        final draft = _normalizedUrl(_diagnosticsUrlController.text);
        final saved = _normalizedUrl(settings.diagnosticsUrl);
        return draft != saved;
    }
  }

  /// Normalized diagnostics URL, or null when the draft is invalid (an invalid
  /// draft is treated as dirty rather than crashing the dirty check).
  String? _normalizedUrl(String raw) {
    try {
      return normalizeDiagnosticsUrl(raw);
    } catch (_) {
      return null;
    }
  }

  void _reloadDraftsFromSettings() {
    final settings = widget.settingsStore.settings;
    _reloadingDrafts = true;
    try {
      _diagnosticsUrlController.text = settings.diagnosticsUrl;
      _controlServerController.text = settings.controlServer;
      _authTokenController.clear();
      _networkIdController.text = settings.networkId;
      _virtualIpController.text = settings.virtualIp;
      _deviceNameController.text = settings.deviceName;
      _overlayCidrController.text = settings.overlayCidr;
      _tunInterfaceController.text = settings.effectiveTunInterface;
      _mtuController.text = settings.mtu.toString();
      _udpBindController.text = settings.udpBind;
      _udpAdvertiseController.text = settings.udpAdvertise;
      _relayServersController.text = settings.relayServers;
      _socketPool = normalizeSocketPool(settings.socketPool);
      _desktopTransportOverrides = settings.desktopTransportOverrides;
      _closeBehavior = normalizeCloseBehavior(settings.closeBehavior);
    } finally {
      _reloadingDrafts = false;
    }
    _showTokenField = false;
    _diagnosticsError = null;
    _formError = null;
    _formErrorCategory = null;
    _logUploadError = null;
    _fieldErrors.clear();
  }

  /// Saves only the selected category's drafts on top of the currently
  /// persisted values. Other categories' drafts stay untouched in their
  /// controllers, so a General save can never be blocked by a pending
  /// Diagnostics URL edit or clobber another category's in-progress changes.
  Future<void> _saveCategory(SettingsCategory category) async {
    if (_saving) return;
    final settingsStore = widget.settingsStore;
    final statusStore = widget.statusStore;
    final current = settingsStore.settings;
    final strings = AppStrings.fromCode(current.languageCode);
    if (!_validateCategory(category)) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final saveRun = ++_saveRun;
    final sessionRevision = statusStore.sessionRevision;
    final daemonWasRunning = statusStore.daemonReachable;
    final processId = statusStore.snapshot?.processId;
    final runtimeIncarnation = statusStore.snapshot?.runtimeIncarnation;
    bool sameUiOwner() =>
        mounted &&
        identical(widget.settingsStore, settingsStore) &&
        identical(widget.statusStore, statusStore) &&
        saveRun == _saveRun;
    bool sameErrorOwner() {
      if (!sameUiOwner()) return false;
      final live = settingsStore.settings;
      if (normalizeControlServer(live.controlServer) !=
              normalizeControlServer(current.controlServer) ||
          normalizeDiagnosticsUrl(live.diagnosticsUrl) !=
              normalizeDiagnosticsUrl(current.diagnosticsUrl) ||
          (live.networkId.trim().isEmpty
                  ? defaultNetworkId
                  : live.networkId.trim()) !=
              (current.networkId.trim().isEmpty
                  ? defaultNetworkId
                  : current.networkId.trim()) ||
          live.authToken != current.authToken) {
        return false;
      }
      if (processId != null || runtimeIncarnation != null) {
        if ((
              statusStore.snapshot?.processId,
              statusStore.snapshot?.runtimeIncarnation,
            ) !=
            (processId, runtimeIncarnation)) {
          return false;
        }
      }
      return true;
    }

    _updateState(() {
      _saving = true;
      _savingCategory = category;
      // Only clear errors belonging to the category being saved. Other
      // categories' errors stay visible so the user can navigate back and
      // see what went wrong.
      if (category == SettingsCategory.developer) {
        _diagnosticsError = null;
      }
      if (_formErrorCategory == category) {
        _formError = null;
        _formErrorCategory = null;
      }
    });
    try {
      var diagnosticsUrl = current.diagnosticsUrl;
      var controlServer = current.controlServer;
      var authToken = current.authToken;
      var networkId = current.networkId;
      var virtualIp = current.virtualIp;
      var deviceName = current.deviceName;
      var overlayCidr = current.overlayCidr;
      var tunInterface = current.tunInterface;
      var mtu = current.mtu;
      var udpBind = current.udpBind;
      var udpAdvertise = current.udpAdvertise;
      var socketPool = current.socketPool;
      var relayServers = current.relayServers;
      var closeBehavior = current.closeBehavior;

      switch (category) {
        case SettingsCategory.appearance:
        case SettingsCategory.about:
          return;
        case SettingsCategory.general:
          deviceName = _deviceNameController.text;
          if (_capabilities.canUseSystemTray) closeBehavior = _closeBehavior;
        case SettingsCategory.accountNetwork:
          controlServer = _controlServerController.text;
          authToken = _authTokenController.text;
          networkId = _networkIdController.text;
          virtualIp = _virtualIpController.text;
        case SettingsCategory.advancedNetwork:
          // Preserve the secure credential when saving network settings.
          authToken = '';
          overlayCidr = _overlayCidrController.text;
          tunInterface = _tunInterfaceController.text;
          // _validateCategory already rejected invalid text; never replace an
          // invalid draft with the default and report a successful save.
          final parsedMtu = int.tryParse(_mtuController.text.trim());
          if (parsedMtu == null) {
            throw const FormatException(
              'MTU must be an integer between 576 and 65535',
            );
          }
          mtu = parsedMtu;
          udpBind = _udpBindController.text;
          udpAdvertise = _udpAdvertiseController.text;
          socketPool = _socketPool;
          relayServers = _relayServersController.text;
        case SettingsCategory.developer:
          diagnosticsUrl = _diagnosticsUrlController.text;
      }

      // The running-daemon guard stays: changing the Diagnostics URL while the
      // daemon is running must be blocked with a clear, human-readable message.
      if (daemonWasRunning &&
          category == SettingsCategory.developer &&
          normalizeDiagnosticsUrl(diagnosticsUrl) !=
              normalizeDiagnosticsUrl(current.diagnosticsUrl)) {
        throw const FormatException(
          'Stop P2WLAN before changing the Diagnostics URL.',
        );
      }

      final normalizedControl = normalizeControlServer(controlServer);
      final normalizedDiagnostics = normalizeDiagnosticsUrl(diagnosticsUrl);
      final normalizedNetworkId = networkId.trim().isEmpty
          ? defaultNetworkId
          : networkId.trim();
      final intendedToken = authToken.trim().isNotEmpty
          ? authToken.trim()
          : current.authToken;
      final ownerTransition =
          normalizedControl != normalizeControlServer(current.controlServer) ||
          normalizedDiagnostics !=
              normalizeDiagnosticsUrl(current.diagnosticsUrl) ||
          intendedToken != current.authToken;
      _activeSaveTargetAccountSession = accountSessionKey(
        current.copyWith(
          controlServer: normalizedControl,
          authToken: intendedToken,
        ),
      );
      _activeSaveRun = saveRun;

      bool sameDataOwner() {
        if (!sameUiOwner()) return false;
        final live = settingsStore.settings;
        if (normalizeControlServer(live.controlServer) != normalizedControl ||
            normalizeDiagnosticsUrl(live.diagnosticsUrl) !=
                normalizedDiagnostics ||
            (live.networkId.trim().isEmpty
                    ? defaultNetworkId
                    : live.networkId.trim()) !=
                normalizedNetworkId ||
            live.authToken != intendedToken) {
          return false;
        }
        if (!ownerTransition) {
          if (statusStore.sessionRevision != sessionRevision) return false;
          if (processId != null || runtimeIncarnation != null) {
            if ((
                  statusStore.snapshot?.processId,
                  statusStore.snapshot?.runtimeIncarnation,
                ) !=
                (processId, runtimeIncarnation)) {
              return false;
            }
          }
        }
        return true;
      }

      await settingsStore.updateConnectionSettings(
        diagnosticsUrl: diagnosticsUrl,
        controlServer: controlServer,
        authToken: authToken,
        networkId: networkId,
        virtualIp: virtualIp,
        deviceName: deviceName,
        overlayCidr: overlayCidr,
        tunInterface: tunInterface,
        mtu: mtu,
        udpBind: udpBind,
        udpAdvertise: udpAdvertise,
        socketPool: socketPool,
        relayServers: relayServers,
        desktopTransportOverrides:
            category == SettingsCategory.advancedNetwork &&
                _capabilities.canConfigureTransportOverrides
            ? _desktopTransportOverrides
            : null,
        closeBehavior: closeBehavior,
      );
      if (!sameDataOwner()) return;
      await statusStore.refresh();
      if (!sameDataOwner()) return;
      if (sameUiOwner()) {
        _updateState(() {
          // Clear this category's errors on successful save.
          if (category == SettingsCategory.developer) {
            _diagnosticsError = null;
          }
          if (_formErrorCategory == category) {
            _formError = null;
            _formErrorCategory = null;
          }
        });
        _resetCategory(category, afterSave: true);
        _showSnackBar(
          statusStore.primaryConfigurationPending
              ? strings.settingsSavedRestartRequired
              : strings.diagnosticsUrlSaved,
        );
      }
    } on FormatException catch (error) {
      if (!sameErrorOwner()) return;
      final message = error.message;
      _updateState(() {
        if (message.startsWith('Diagnostics URL')) {
          _diagnosticsError = _SettingsDiagnosticsError(message);
        } else {
          _formError = _SettingsFormError.validation(message);
          _formErrorCategory = category;
        }
      });
    } on SettingsCredentialRestoreException {
      if (!sameErrorOwner()) return;
      _updateState(() {
        _formError = const _SettingsCredentialRestoreFormError();
        _formErrorCategory = category;
      });
    } catch (error) {
      if (!sameErrorOwner()) return;
      _updateState(() {
        _formError = const _SettingsSaveFormError();
        _formErrorCategory = category;
      });
    } finally {
      if (mounted && saveRun == _saveRun) {
        if (_activeSaveRun == saveRun) {
          _activeSaveTargetAccountSession = null;
          _activeSaveRun = null;
        }
        _updateState(() {
          _saving = false;
          _savingCategory = null;
        });
        _notifyDirty();
      }
    }
  }

  Future<void> _restartDaemonToApply() async {
    final statusStore = widget.statusStore;
    final settingsStore = widget.settingsStore;
    if (_saving || statusStore.daemonBusy) return;
    final strings = AppStrings.fromCode(settingsStore.settings.languageCode);
    final sessionRevision = statusStore.sessionRevision;
    final diagnosticsUrl = settingsStore.settings.diagnosticsUrl;
    final networkId = settingsStore.settings.networkId;
    final restartRun = ++_saveRun;
    _activeSaveTargetAccountSession = null;
    _activeSaveRun = null;
    bool acceptsOwner() =>
        identical(widget.statusStore, statusStore) &&
        identical(widget.settingsStore, settingsStore) &&
        restartRun == _saveRun &&
        sessionRevision == statusStore.sessionRevision &&
        diagnosticsUrl == settingsStore.settings.diagnosticsUrl &&
        networkId == settingsStore.settings.networkId;
    bool ownsUi() =>
        mounted &&
        identical(widget.statusStore, statusStore) &&
        identical(widget.settingsStore, settingsStore);
    bool acceptsUi() => ownsUi() && acceptsOwner();
    final retryStart =
        _currentRestartPhase == LocalConnectionRestartPhase.startFailed;
    var phase = retryStart
        ? LocalConnectionRestartPhase.starting
        : LocalConnectionRestartPhase.stopping;
    void showPhase(LocalConnectionRestartPhase next) {
      phase = next;
      if (acceptsUi()) _updateState(() => _restartPhase = next);
    }

    _updateState(() {
      _saving = true;
      _restartOwner = (sessionRevision, diagnosticsUrl, networkId);
      _restartPhase = phase;
    });
    try {
      if (!retryStart) {
        final stopped = await statusStore.stopPrimaryDaemon();
        if (!acceptsOwner()) return;
        if (!stopped.ok) {
          showPhase(LocalConnectionRestartPhase.stopFailed);
          return;
        }
        showPhase(LocalConnectionRestartPhase.starting);
      }
      // Leaving Settings removes its feedback surface, not the already
      // authorized stop/start operation. Continue only on the captured owner;
      // StatusStore also rejects a disposed owner or a concurrent command.
      if (!acceptsOwner()) return;
      final started = await statusStore.startDaemon();
      if (!acceptsUi()) return;
      if (!started.ok) {
        showPhase(LocalConnectionRestartPhase.startFailed);
        return;
      }
      showPhase(LocalConnectionRestartPhase.complete);
      _showSnackBar(
        statusStore.primaryConfigurationPending
            ? strings.settingsSavedRestartRequired
            : strings.settingsApplied,
      );
    } catch (_) {
      if (acceptsUi()) {
        showPhase(
          phase == LocalConnectionRestartPhase.stopping
              ? LocalConnectionRestartPhase.stopFailed
              : LocalConnectionRestartPhase.startFailed,
        );
      }
    } finally {
      if (ownsUi() && restartRun == _saveRun) {
        _updateState(() => _saving = false);
      }
    }
  }

  Future<void> _resetDiagnosticsUrl() async {
    _diagnosticsUrlController.text = defaultDiagnosticsUrl;
    await _saveCategory(SettingsCategory.developer);
  }

  Future<void> _checkForUpdates() async {
    if (_checkingForUpdates) return;
    _updateState(() {
      _checkingForUpdates = true;
      _updateCheckResult = null;
    });
    try {
      final result = await _updateService.check();
      if (mounted) _updateState(() => _updateCheckResult = result);
    } catch (_) {
      if (mounted) {
        _updateState(
          () => _updateCheckResult = UpdateCheckResult(
            status: UpdateCheckStatus.networkError,
            currentAppVersion: ClientBuildInfo.current.appVersion,
            error: const UpdateCheckError(
              UpdateCheckErrorCode.transport,
              'The release request failed.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) _updateState(() => _checkingForUpdates = false);
    }
  }

  Future<void> _openUpdateRelease(UpdateCheckResult result) async {
    final update = result.update;
    if (update == null) return;
    _setBusySource('open-update', true);
    try {
      final accountSession = accountSessionKey(widget.settingsStore.settings);
      final noticeScope = AppNoticeScope.ownerOf(context);
      final openResult = await _updateService.openReleaseOnce(update);
      if (openResult != UpdateReleaseOpenResult.failed) return;
      if (!mounted ||
          accountSessionKey(widget.settingsStore.settings) != accountSession) {
        return;
      }
      final strings = AppStrings.fromCode(
        widget.settingsStore.settings.languageCode,
      );
      showAppNotice(
        context,
        scope: noticeScope,
        content: Text(strings.updateOpenFailed),
      );
    } finally {
      _setBusySource('open-update', false);
    }
  }

  Future<void> _uploadCurrentSessionLogs() async {
    if (_uploadingLogs) return;
    final strings = AppStrings.fromCode(
      widget.settingsStore.settings.languageCode,
    );
    final settings = widget.settingsStore.settings;
    final authToken = settings.authToken.trim();
    if (authToken.isEmpty || isAuthTokenExpired(authToken)) {
      _showSnackBar(strings.logsUploadRequiresLogin);
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      animationStyle: AppMotion.dialogStyleOf(context),
      builder: (dialogContext) => AnimatedBuilder(
        animation: widget.settingsStore,
        builder: (context, _) {
          final dialogStrings = AppStrings.fromCode(
            widget.settingsStore.settings.languageCode,
          );
          return AlertDialog(
            title: Text(dialogStrings.uploadLogsTitle),
            content: Text(dialogStrings.uploadLogsBody),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(dialogStrings.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: Text(dialogStrings.uploadLogsConfirm),
              ),
            ],
          );
        },
      ),
    );
    if (confirmed != true || !mounted) return;

    _updateState(() {
      _uploadingLogs = true;
      _logUploadError = null;
    });
    final uploadSessionRevision = widget.statusStore.sessionRevision;
    bool uploadOwnerCurrent() =>
        mounted &&
        uploadSessionRevision == widget.statusStore.sessionRevision &&
        widget.settingsStore.settings.authToken == settings.authToken &&
        widget.settingsStore.settings.controlServer == settings.controlServer &&
        widget.settingsStore.settings.networkId == settings.networkId;
    try {
      final parallel = widget.statusStore.parallelRooms;
      final activeRoomProfileIds = parallel.supportLogProfileCandidates;
      final observedBuild =
          widget.statusStore.daemonController.lastDaemonBuildInfo;
      final dynamicSummaries = parallel.exportStatusSummaries(
        supportSafe: true,
      );
      final mainStatusSummary = await captureMainSupportStatus(
        diagnosticsUrl: settings.diagnosticsUrl,
        cachedSnapshot: widget.statusStore.snapshot?.raw,
        cachedAt: widget.statusStore.lastSuccessfulStatusAt,
        observedDaemonBuild: observedBuild == null
            ? null
            : {
                'app_version': observedBuild.appVersion,
                'daemon_version': observedBuild.daemonVersion,
                'git_commit': observedBuild.gitCommit,
                'build_id': observedBuild.buildId,
              },
      );
      if (!uploadOwnerCurrent()) return;
      final bundle =
          await (widget.sessionLogBundleLoader?.call() ??
              CurrentSessionLogBundle.collectCurrentStartup(
                activeRoomProfileIds: activeRoomProfileIds,
                dynamicSummaries: dynamicSummaries,
              ));
      if (!uploadOwnerCurrent()) return;
      final result = await _controlApi.uploadSupportLogs(
        controlServer: settings.controlServer,
        authToken: authToken,
        deviceName: settings.deviceName,
        clientBuild: ClientBuildInfo.current,
        daemonBuild: widget.statusStore.daemonController.lastDaemonBuildInfo,
        files: bundle.files,
        mainStatusSummary: mainStatusSummary,
        omittedRoomProfileIds: bundle.omittedRoomProfileIds,
      );
      if (uploadOwnerCurrent()) {
        final successStrings = AppStrings.fromCode(
          widget.settingsStore.settings.languageCode,
        );
        _showSnackBar(
          successStrings.logsUploadedWithInstances(
            result.uploadId,
            result.instances,
          ),
        );
      }
    } catch (error) {
      if (uploadOwnerCurrent()) {
        final currentStrings = AppStrings.fromCode(
          widget.settingsStore.settings.languageCode,
        );
        _updateState(() => _logUploadError = error);
        _showSnackBar(currentStrings.logsUploadFailed);
      }
    } finally {
      if (mounted) _updateState(() => _uploadingLogs = false);
    }
  }

  Future<void> _saveLanguage(String languageCode) async {
    await _saveImmediate(
      'language',
      () => widget.settingsStore.updateLanguageCode(languageCode),
    );
  }

  Future<void> _saveThemeMode(String themeMode) async {
    await _saveImmediate(
      'theme',
      () => widget.settingsStore.updateThemeMode(themeMode),
    );
  }

  Future<void> _saveImmediate(
    String preference,
    Future<void> Function() save,
  ) async {
    if (_saving) return;
    final saveRun = ++_saveRun;
    final accountSession = accountSessionKey(widget.settingsStore.settings);
    bool current() =>
        mounted &&
        saveRun == _saveRun &&
        accountSessionKey(widget.settingsStore.settings) == accountSession;
    _updateState(() {
      _saving = true;
      _immediateSaved = null;
      _failedPreference = null;
    });
    try {
      await save();
      if (!current()) return;
      _updateState(() => _immediateSaved = preference);
    } catch (_) {
      if (!current()) return;
      _updateState(() {
        _failedPreference = (preference, save);
      });
    } finally {
      if (current()) _updateState(() => _saving = false);
    }
  }

  bool _draftNeedsRestart(SettingsCategory category) {
    if (!widget.statusStore.daemonReachable || !_categoryDirty(category)) {
      return false;
    }
    if (category == SettingsCategory.general) {
      return _deviceNameController.text.trim() !=
          widget.settingsStore.settings.deviceName.trim();
    }
    return category == SettingsCategory.accountNetwork ||
        category == SettingsCategory.advancedNetwork;
  }

  /// Discard only this category. Immediate preferences and other drafts survive.
  void _resetCategory(SettingsCategory category, {bool afterSave = false}) {
    if (_saving && !afterSave) return;
    final saved = widget.settingsStore.settings;
    switch (category) {
      case SettingsCategory.appearance:
      case SettingsCategory.about:
        return;
      case SettingsCategory.general:
        _deviceNameController.text = saved.deviceName;
        _closeBehavior = saved.closeBehavior;
      case SettingsCategory.accountNetwork:
        _authTokenController.clear();
        _controlServerController.text = saved.controlServer;
        _networkIdController.text = saved.networkId;
        _virtualIpController.text = saved.virtualIp;
      case SettingsCategory.advancedNetwork:
        _socketPool = saved.socketPool;
        _desktopTransportOverrides = saved.desktopTransportOverrides;
        _tunInterfaceController.text = saved.effectiveTunInterface;
        _mtuController.text = saved.mtu.toString();
        _overlayCidrController.text = saved.overlayCidr;
        _udpBindController.text = saved.udpBind;
        _udpAdvertiseController.text = saved.udpAdvertise;
        _relayServersController.text = saved.relayServers;
      case SettingsCategory.developer:
        _diagnosticsUrlController.text = saved.diagnosticsUrl;
        _diagnosticsError = null;
    }
    _updateState(() {
      for (final controller in _categoryControllers(category)) {
        _fieldErrors.remove(controller);
      }
      if (_formErrorCategory == category) {
        _formError = null;
        _formErrorCategory = null;
      }
    });
    _notifyDirty();
  }

  void _showSnackBar(String message) {
    if (!mounted) return;
    showAppNotice(context, content: Text(message));
  }
}
