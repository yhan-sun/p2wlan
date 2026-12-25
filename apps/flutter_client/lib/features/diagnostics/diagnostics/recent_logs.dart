part of '../diagnostics_page.dart';

class _RecentLogsPanel extends StatefulWidget {
  const _RecentLogsPanel({this.logPreviewLoader, this.openLogs});

  /// Test seam: replaces the bounded log-tail loader. When null the real
  /// loader runs. Either way the panel redacts content before display.
  final Future<DiagnosticsLogPreview> Function()? logPreviewLoader;

  /// Test seam: replaces the "open logs directory" action.
  final Future<void> Function()? openLogs;

  @override
  State<_RecentLogsPanel> createState() => _RecentLogsPanelState();
}

class _RecentLogsPanelState extends State<_RecentLogsPanel> {
  late Future<DiagnosticsLogPreview> _previewFuture;
  DiagnosticsLogPreview? _previousPreview;
  final _searchController = TextEditingController();
  var _level = LogLevelFilter.information;
  var _collapseRepeats = true;
  var _search = '';

  @override
  void initState() {
    super.initState();
    // Lazy mount: this panel is only constructed once the advanced section is
    // expanded, so the log tail read starts here, never while collapsed.
    _previewFuture = _readPreview();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<DiagnosticsLogPreview> _readPreview() async {
    final preview = await (widget.logPreviewLoader ?? _loadLogPreview)();
    if (mounted && preview.error == null) _previousPreview = preview;
    return preview;
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<DiagnosticsLogPreview>(
    future: _previewFuture,
    builder: (context, snapshot) {
      final strings = AppStringsScope.of(context);
      final loading = snapshot.connectionState != ConnectionState.done;
      final failure =
          !loading && (snapshot.hasError || snapshot.data?.error != null);
      final previous = _previousPreview;
      final preview = loading || failure
          ? previous ?? snapshot.data
          : snapshot.data;
      return AppPanel(
        title: strings.recentDaemonLogs,
        trailing: Wrap(
          spacing: AppTokens.space8,
          runSpacing: AppTokens.space8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (loading || failure)
              Semantics(
                liveRegion: true,
                child: Text(
                  loading ? strings.refreshing : strings.cannotReadLogs,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            OutlinedButton.icon(
              onPressed: _openLogs,
              icon: const Icon(Icons.folder_open_outlined, size: 16),
              label: Text(strings.openLogs),
            ),
            OutlinedButton.icon(
              onPressed: loading ? null : _refresh,
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: Text(strings.refresh),
            ),
          ],
        ),
        child: _buildPreview(
          context,
          preview,
          loading: loading,
          stale: previous != null && (loading || failure),
        ),
      );
    },
  );

  Widget _buildPreview(
    BuildContext context,
    DiagnosticsLogPreview? preview, {
    required bool loading,
    required bool stale,
  }) {
    final strings = AppStringsScope.of(context);
    if (preview == null) {
      return loading
          ? const SizedBox(height: 56)
          : _LogMessage(message: strings.cannotReadLogs);
    }
    if (preview.error case final error?) {
      return _LogMessage(message: redactSensitive(error), muted: true);
    }
    if (preview.content.isEmpty) {
      return _LogMessage(
        message: strings.diagnosticsLogFileMissing(preview.path),
      );
    }
    final safeContent = presentDaemonLogs(
      redactSensitive(preview.content),
      filter: _level,
      search: _search,
      collapseRepeats: _collapseRepeats,
      strings: strings,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              [
                strings.diagnosticsLogTailShown(preview.shownLineCount),
                if (stale) strings.stale,
              ].join(' · '),
              style: TextStyle(
                fontSize: 12,
                color: themeTextSecondary(context),
                fontFeatures: AppTokens.tabularFontFeatures,
              ),
            ),
            OutlinedButton.icon(
              onPressed: () => _copyLogs(safeContent),
              icon: const Icon(Icons.copy_all_outlined, size: 15),
              label: Text(strings.copy),
            ),
          ],
        ),
        const SizedBox(height: AppTokens.space10),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            DropdownButton<LogLevelFilter>(
              key: const Key('daemon-log-level-filter'),
              value: _level,
              dropdownColor: P2WlanColors.of(context).surfaceElevated,
              borderRadius: BorderRadius.circular(AppTokens.radiusSm),
              items: [
                DropdownMenuItem(
                  value: LogLevelFilter.information,
                  child: Text(strings.diagnosticsLogInfoAndAbove),
                ),
                DropdownMenuItem(
                  value: LogLevelFilter.warnings,
                  child: Text(strings.diagnosticsLogWarningsAndErrors),
                ),
                DropdownMenuItem(
                  value: LogLevelFilter.all,
                  child: Text(strings.diagnosticsLogAllLevels),
                ),
              ],
              onChanged: (value) {
                if (value != null) setState(() => _level = value);
              },
            ),
            FilterChip(
              label: Text(strings.diagnosticsLogCollapseRepeats),
              selected: _collapseRepeats,
              onSelected: (value) => setState(() => _collapseRepeats = value),
            ),
          ],
        ),
        const SizedBox(height: AppTokens.space10),
        TextField(
          key: const Key('daemon-log-search'),
          controller: _searchController,
          decoration: InputDecoration(
            isDense: true,
            prefixIcon: const Icon(Icons.search, size: 18),
            hintText: strings.diagnosticsLogFilterHint,
            suffixIcon: _search.isEmpty
                ? null
                : IconButton(
                    tooltip: strings.clearSearch,
                    icon: const Icon(Icons.close_rounded, size: 17),
                    onPressed: () {
                      _searchController.clear();
                      setState(() => _search = '');
                    },
                  ),
          ),
          onChanged: (value) => setState(() => _search = value),
        ),
        const SizedBox(height: AppTokens.space8),
        Text(
          strings.diagnosticsLogTimeZoneNote,
          style: TextStyle(fontSize: 11, color: themeTextSecondary(context)),
        ),
        const SizedBox(height: AppTokens.space10),
        Container(
          width: double.infinity,
          constraints: const BoxConstraints(maxHeight: 280),
          padding: const EdgeInsets.all(AppTokens.space12),
          decoration: BoxDecoration(
            color: AppTokens.colorConsoleBg,
            borderRadius: BorderRadius.circular(AppTokens.radiusSm),
            border: Border.all(color: AppTokens.colorConsoleBorder),
          ),
          child: SingleChildScrollView(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Text(
                safeContent.isEmpty
                    ? strings.diagnosticsLogNoMatches
                    : safeContent,
                style: const TextStyle(
                  color: AppTokens.colorConsoleText,
                  fontFamily: 'monospace',
                  fontSize: 12,
                  height: 1.35,
                  fontFeatures: AppTokens.tabularFontFeatures,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: AppTokens.space8),
        Text(
          preview.path,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 11, color: themeTextSecondary(context)),
        ),
      ],
    );
  }

  void _refresh() {
    setState(() {
      _previewFuture = _readPreview();
    });
  }

  Future<void> _openLogs() async {
    final strings = AppStringsScope.of(context);
    final scope = AppNoticeScope.ownerOf(context);
    try {
      await (widget.openLogs ?? _openLogsDefault)();
    } catch (_) {
      if (!mounted) return;
      showAppNotice(
        context,
        scope: scope,
        content: Text(
          '${strings.cannotOpenLogsTitle}\n${strings.cannotOpenLogsDetail}',
        ),
      );
      return;
    }
    if (!mounted) return;
    showAppNotice(context, scope: scope, content: Text(strings.logsOpened));
  }

  Future<void> _copyLogs(String content) async {
    final strings = AppStringsScope.of(context);
    final scope = AppNoticeScope.ownerOf(context);
    await Clipboard.setData(ClipboardData(text: content));
    if (!mounted) return;
    showAppNotice(
      context,
      scope: scope,
      content: Text(strings.logExcerptCopied),
    );
  }
}

class _LogMessage extends StatelessWidget {
  const _LogMessage({required this.message, this.muted = false});

  final String message;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    return Text(
      message,
      style: TextStyle(
        fontSize: 13,
        height: 1.4,
        color: muted ? themeTextMuted(context) : themeTextSecondary(context),
      ),
    );
  }
}

Color themeTextSecondary(BuildContext context) {
  return P2WlanColors.of(context).textSecondary;
}

Color themeTextMuted(BuildContext context) {
  return P2WlanColors.of(context).textMuted;
}
