import 'package:flutter/material.dart';

import '../../app/app_strings.dart';
import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';
import '../../shared/layout/ui29_b_visual.dart';
import '../../core/update/update_models.dart';

class UpdateBanner extends StatelessWidget {
  const UpdateBanner({
    super.key,
    required this.result,
    required this.onOpen,
    required this.onDismiss,
  });

  final UpdateCheckResult result;
  final VoidCallback onOpen;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final update = result.update;
    if (!result.hasUpdate || update == null) return const SizedBox.shrink();
    final message = Semantics(
      container: true,
      liveRegion: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 30,
            height: 30,
            margin: const EdgeInsets.only(top: 1),
            decoration: BoxDecoration(
              gradient: Ui29BVisual.actionGradient(context),
              borderRadius: BorderRadius.circular(9),
              boxShadow: [
                BoxShadow(
                  color: Ui29BVisual.accent(context).withValues(alpha: .20),
                  blurRadius: 10,
                ),
              ],
            ),
            child: Icon(
              Icons.system_update_rounded,
              size: 17,
              color: Ui29BVisual.isDark(context)
                  ? const Color(0xFF061C1A)
                  : Colors.white,
            ),
          ),
          const SizedBox(width: AppTokens.space10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  strings.updateBannerTitle,
                  style: theme.textTheme.titleSmall,
                ),
                const SizedBox(height: AppTokens.space2),
                Text(
                  strings.updateBannerBody(
                    result.currentAppVersion,
                    update.version.tag,
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.textSecondary,
                    fontFeatures: AppTokens.tabularFontFeatures,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    final accent = Ui29BVisual.accent(context);
    final open = TextButton.icon(
      key: const Key('automatic-update-open-button'),
      style: TextButton.styleFrom(
        minimumSize: const Size(0, AppTokens.minTouchTarget),
        foregroundColor: accent,
        padding: const EdgeInsets.symmetric(
          horizontal: AppTokens.space8,
          vertical: AppTokens.space6,
        ),
      ),
      onPressed: onOpen,
      icon: const Icon(Icons.arrow_forward_rounded, size: 15),
      label: Text(strings.viewNewVersion),
    );
    final dismiss = IconButton(
      key: const Key('automatic-update-dismiss-button'),
      constraints: const BoxConstraints.tightFor(
        width: AppTokens.minTouchTarget,
        height: AppTokens.minTouchTarget,
      ),
      tooltip: strings.dismissUpdate,
      onPressed: onDismiss,
      icon: const Icon(Icons.close_rounded, size: 19),
    );
    return Material(
      color: theme.colorScheme.surface,
      child: Container(
        key: const Key('automatic-update-banner'),
        width: double.infinity,
        padding: const EdgeInsetsDirectional.fromSTEB(
          AppTokens.space16,
          AppTokens.space10,
          AppTokens.space8,
          AppTokens.space10,
        ),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: AlignmentDirectional.centerStart,
            end: AlignmentDirectional.centerEnd,
            colors: [
              accent.withValues(alpha: Ui29BVisual.isDark(context) ? .17 : .12),
              theme.colorScheme.surface,
            ],
          ),
          border: Border(
            bottom: BorderSide(color: accent.withValues(alpha: .24)),
          ),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final inline =
                constraints.maxWidth >= 580 &&
                MediaQuery.textScalerOf(context).scale(14) <= 18;
            if (inline) {
              return Row(
                children: [
                  Expanded(child: message),
                  const SizedBox(width: AppTokens.space12),
                  open,
                  dismiss,
                ],
              );
            }
            // Keep dismissal reachable beside the message. The secondary
            // action gets a separate, bounded line for localized large text.
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      // A long version label at maximum text scaling may not
                      // fit above Home. Only the copy scrolls; actions stay
                      // reachable and the notification cannot take the window.
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: (MediaQuery.sizeOf(context).height * .30)
                              .clamp(72.0, 240.0)
                              .toDouble(),
                        ),
                        child: SingleChildScrollView(
                          primary: false,
                          child: message,
                        ),
                      ),
                    ),
                    dismiss,
                  ],
                ),
                Padding(
                  padding: const EdgeInsetsDirectional.only(
                    start: AppTokens.space20,
                  ),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: open,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
