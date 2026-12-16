import 'package:flutter/material.dart';

import '../../app/app_strings.dart';
import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';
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
          Padding(
            padding: const EdgeInsets.only(top: AppTokens.space4),
            child: Icon(
              Icons.system_update_outlined,
              size: 19,
              color: theme.colorScheme.primary,
            ),
          ),
          const SizedBox(width: AppTokens.space8),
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
    final open = TextButton(
      key: const Key('automatic-update-open-button'),
      style: TextButton.styleFrom(
        minimumSize: const Size(0, AppTokens.minTouchTarget),
        padding: const EdgeInsets.symmetric(
          horizontal: AppTokens.space8,
          vertical: AppTokens.space6,
        ),
      ),
      onPressed: onOpen,
      child: Text(strings.viewNewVersion),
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
          AppTokens.space8,
          AppTokens.space8,
          AppTokens.space8,
        ),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(color: theme.colorScheme.outlineVariant),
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
