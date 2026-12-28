import 'package:flutter/material.dart';

import '../../app/app_strings.dart';
import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';
import '../../core/models/diagnostics_models.dart' show AppLanguage;
import '../../core/update/update_models.dart';

/// A modal summary for an available update. It only presents fields that the
/// release feed actually returned; there is no synthesized release-note body.
Future<void> showUpdatePromptDialog(
  BuildContext context, {
  required UpdateCheckResult result,
  required VoidCallback onOpen,
}) {
  return showDialog<void>(
    context: context,
    barrierColor: Theme.of(context).dialogTheme.barrierColor,
    builder: (dialogContext) => UpdatePromptDialog(
      result: result,
      onOpen: () {
        Navigator.of(dialogContext).pop();
        onOpen();
      },
    ),
  );
}

class UpdatePromptDialog extends StatelessWidget {
  const UpdatePromptDialog({
    super.key,
    required this.result,
    required this.onOpen,
  });

  final UpdateCheckResult result;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final colors = P2WlanColors.of(context);
    final theme = Theme.of(context);
    final update = result.update;
    if (!result.hasUpdate || update == null) return const SizedBox.shrink();
    final copy = _UpdatePromptCopy(strings.appLanguage);
    final name = update.name?.trim() ?? '';
    final subtitle = name.isEmpty
        ? 'P2WLAN ${update.version.appVersion}'
        : 'P2WLAN ${update.version.appVersion} · $name';
    final published = update.publishedAt?.toLocal();
    final publishedText = published == null
        ? null
        : '${published.year.toString().padLeft(4, '0')}-'
              '${published.month.toString().padLeft(2, '0')}-'
              '${published.day.toString().padLeft(2, '0')} '
              '${published.hour.toString().padLeft(2, '0')}:'
              '${published.minute.toString().padLeft(2, '0')}';
    final primary = theme.colorScheme.primary;
    final dark = theme.brightness == Brightness.dark;
    return PopScope(
      child: AlertDialog(
        backgroundColor: colors.surfaceElevated,
        surfaceTintColor: Colors.transparent,
        elevation: 20,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        titlePadding: const EdgeInsets.fromLTRB(24, 18, 12, 2),
        contentPadding: const EdgeInsets.fromLTRB(24, 8, 24, 2),
        actionsPadding: const EdgeInsets.fromLTRB(24, 16, 24, 20),
        title: Row(
          children: [
            Expanded(
              child: Text(
                strings.updateBannerTitle,
                style: TextStyle(
                  fontSize: 19,
                  height: 1.3,
                  fontWeight: FontWeight.w600,
                  color: colors.textPrimary,
                ),
              ),
            ),
            IconButton(
              key: const Key('update-prompt-close'),
              tooltip: strings.dismissUpdate,
              onPressed: () => Navigator.of(context).pop(),
              constraints: const BoxConstraints.tightFor(width: 32, height: 32),
              padding: EdgeInsets.zero,
              icon: Icon(
                Icons.close_rounded,
                size: 18,
                color: colors.textMuted,
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 386,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  subtitle,
                  key: const Key('update-prompt-subtitle'),
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: colors.textSecondary,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  strings.updateBannerBody(
                    result.currentAppVersion,
                    update.version.tag,
                  ),
                  key: const Key('update-prompt-versions'),
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.7,
                    color: colors.textPrimary,
                  ),
                ),
                if (publishedText != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    '${copy.publishedLabel}: $publishedText',
                    key: const Key('update-prompt-published'),
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.5,
                      color: colors.textSecondary,
                      fontFeatures: AppTokens.tabularFontFeatures,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                SelectableText(
                  update.releaseUrl.toString(),
                  key: const Key('update-prompt-release-url'),
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.45,
                    color: colors.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    key: const Key('update-prompt-release-link'),
                    onPressed: onOpen,
                    iconAlignment: IconAlignment.end,
                    icon: const Icon(Icons.chevron_right_rounded, size: 16),
                    label: Text(copy.fullReleaseNotes),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            key: const Key('update-prompt-dismiss'),
            onPressed: () => Navigator.of(context).pop(),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 35),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              foregroundColor: colors.textSecondary,
            ),
            child: Text(strings.dismissUpdate),
          ),
          FilledButton(
            key: const Key('update-prompt-open'),
            onPressed: onOpen,
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 35),
              padding: const EdgeInsets.symmetric(horizontal: 18),
              backgroundColor: dark ? const Color(0xFF2FAF96) : primary,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(9),
              ),
            ),
            child: Text(copy.viewUpdate),
          ),
        ],
      ),
    );
  }
}

class _UpdatePromptCopy {
  const _UpdatePromptCopy(this.language);
  final AppLanguage language;

  String get publishedLabel => switch (language) {
    AppLanguage.english => 'Published',
    AppLanguage.simplifiedChinese => '发布时间',
    AppLanguage.traditionalChinese => '發布時間',
    AppLanguage.japanese => '公開日時',
    AppLanguage.korean => '게시 시간',
  };

  String get fullReleaseNotes => switch (language) {
    AppLanguage.english => 'View full release notes',
    AppLanguage.simplifiedChinese => '查看完整说明',
    AppLanguage.traditionalChinese => '查看完整說明',
    AppLanguage.japanese => 'リリースノート全体を見る',
    AppLanguage.korean => '전체 릴리스 노트 보기',
  };

  String get viewUpdate => switch (language) {
    AppLanguage.english => 'View update',
    AppLanguage.simplifiedChinese => '查看更新',
    AppLanguage.traditionalChinese => '查看更新',
    AppLanguage.japanese => '更新を表示',
    AppLanguage.korean => '업데이트 보기',
  };
}
