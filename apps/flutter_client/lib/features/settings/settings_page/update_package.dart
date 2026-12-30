part of '../settings_page.dart';

/// The downloaded artifact is never executed by this interface.
class _UpdatePackageActions extends StatefulWidget {
  const _UpdatePackageActions({
    super.key,
    required this.release,
    required this.preparation,
    required this.store,
    this.onBusyChanged,
  });

  final UpdateCheckResult? release;
  final ClientUpdatePreparation preparation;
  final SettingsStore store;
  final ValueChanged<bool>? onBusyChanged;

  @override
  State<_UpdatePackageActions> createState() => _UpdatePackageActionsState();
}

class _UpdatePackageActionsState extends State<_UpdatePackageActions> {
  var _preferenceBusy = false;
  var _preferenceError = false;
  var _packageError = false;
  var _openingPackage = false;
  var _preparing = false;

  bool get _busy => _preferenceBusy || _openingPackage || _preparing;

  void _notifyBusy() => widget.onBusyChanged?.call(_busy);

  @override
  void dispose() {
    widget.onBusyChanged?.call(false);
    super.dispose();
  }

  Future<void> _setAutoDownload(bool enabled) async {
    setState(() {
      _preferenceBusy = true;
      _preferenceError = false;
    });
    _notifyBusy();
    try {
      await widget.store.updateAutoDownloadClientUpdates(enabled);
    } on Object {
      if (mounted) setState(() => _preferenceError = true);
    } finally {
      if (mounted) {
        setState(() => _preferenceBusy = false);
        _notifyBusy();
      }
    }
  }

  Future<void> _prepare(UpdateCheckResult release) async {
    if (_preparing) return;
    setState(() {
      _preparing = true;
      _packageError = false;
    });
    _notifyBusy();
    try {
      await widget.preparation.prepare(release);
    } finally {
      if (mounted) {
        setState(() => _preparing = false);
        _notifyBusy();
      }
    }
  }

  Future<void> _openDirectory(String tag) async {
    if (_openingPackage) return;
    setState(() {
      _openingPackage = true;
      _packageError = false;
    });
    _notifyBusy();
    var opened = false;
    try {
      final directory = await widget.preparation.directoryFor(tag);
      if (mounted && directory != null) {
        opened = await launchUrl(
          directory,
          mode: LaunchMode.externalApplication,
        );
      }
    } on Object {
      // Report through the local UI, never fall back to executing the package.
    }
    if (!mounted) return;
    setState(() {
      _openingPackage = false;
      if (!opened) _packageError = true;
    });
    _notifyBusy();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final locale = strings.appLanguage;
    final copy = switch (locale) {
      AppLanguage.simplifiedChinese => (
        '验证并下载',
        '正在验证或下载…',
        '打开下载目录',
        '未能准备更新。应用未安装任何文件，可稍后重试。',
        '自动下载已验证的更新',
      ),
      AppLanguage.traditionalChinese => (
        '驗證並下載',
        '正在驗證或下載…',
        '開啟下載目錄',
        '無法準備更新。應用程式未安裝任何檔案，請稍後再試。',
        '自動下載已驗證的更新',
      ),
      AppLanguage.japanese => (
        '検証してダウンロード',
        '検証またはダウンロード中…',
        'ダウンロードフォルダを開く',
        '更新を準備できませんでした。何もインストールされていません。',
        '検証済みの更新を自動ダウンロード',
      ),
      AppLanguage.korean => (
        '검증 및 다운로드',
        '검증 또는 다운로드 중…',
        '다운로드 폴더 열기',
        '업데이트를 준비하지 못했습니다. 설치된 파일은 없습니다.',
        '검증된 업데이트 자동 다운로드',
      ),
      AppLanguage.english => (
        'Verify and download',
        'Verifying or downloading…',
        'Open download folder',
        'Could not prepare the update. Nothing was installed. Try again later.',
        'Automatically download verified updates',
      ),
    };
    return AnimatedBuilder(
      animation: Listenable.merge([widget.preparation, widget.store]),
      builder: (context, _) {
        final release = widget.release;
        final tag = release?.update?.version.tag;
        final ready = tag != null && widget.preparation.packageFor(tag) != null;
        final busy = widget.preparation.busy;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _PreferenceRow(
              label: copy.$5,
              inlineControl: true,
              trailing: Switch(
                key: const ValueKey('settings-auto-download-update'),
                value: widget.store.settings.autoDownloadClientUpdates,
                onChanged: _preferenceBusy ? null : _setAutoDownload,
              ),
            ),
            if (release != null && tag != null)
              OutlinedButton.icon(
                key: const ValueKey('settings-download-update'),
                onPressed: busy || _openingPackage
                    ? null
                    : ready
                    ? () => _openDirectory(tag)
                    : () => _prepare(release),
                icon: Icon(ready ? Icons.folder_outlined : Icons.download),
                label: Text(
                  busy
                      ? copy.$2
                      : ready
                      ? copy.$3
                      : copy.$1,
                ),
              ),
            if (_preferenceError) ...[
              const SizedBox(height: 8),
              _SettingsErrorNotice(message: strings.failedToSaveLocalSettings),
            ],
            if (_packageError ||
                (tag != null && widget.preparation.failedFor(tag))) ...[
              const SizedBox(height: 8),
              _SettingsErrorNotice(message: copy.$4),
            ],
          ],
        );
      },
    );
  }
}
