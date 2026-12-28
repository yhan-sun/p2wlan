part of 'rooms_page.dart';

/// Empty, loading and recovery states share the same reading order. The
/// message stays in the content flow, not inside a modal or a second card.
class _RoomPrompt extends StatelessWidget {
  const _RoomPrompt({
    super.key,
    required this.title,
    required this.actions,
    this.message,
    this.icon,
    this.warning = false,
  });
  final String title;
  final String? message;
  final Widget actions;
  final IconData? icon;
  final bool warning;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final colors = P2WlanColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTokens.space12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            liveRegion: warning,
            header: true,
            child: Row(
              children: [
                if (icon != null) ...[
                  Icon(
                    icon,
                    size: AppTokens.iconMd,
                    color: warning ? colors.warningText : colors.textSecondary,
                  ),
                  const SizedBox(width: AppTokens.space8),
                ],
                Expanded(child: Text(title, style: theme.titleMedium)),
              ],
            ),
          ),
          if (message case final body?) ...[
            const SizedBox(height: AppTokens.space6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Text(
                body,
                style: theme.bodyMedium?.copyWith(color: colors.textSecondary),
              ),
            ),
          ],
          const SizedBox(height: AppTokens.space12),
          actions,
        ],
      ),
    );
  }
}

class _DesktopRoomRow extends StatelessWidget {
  const _DesktopRoomRow({
    required this.name,
    required this.meta,
    required this.status,
    required this.glyph,
    this.latencyText,
    required this.copyLabel,
    required this.onCopy,
    required this.notes,
    this.lockedLabel,
    this.action,
  });

  final String name;
  final String meta;
  final Widget status;
  final String glyph;
  final String? latencyText;
  final String copyLabel;
  final VoidCallback? onCopy;
  final List<String> notes;
  final String? lockedLabel;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final identity = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Flexible(
              child: Tooltip(
                message: name,
                excludeFromSemantics: true,
                child: Text(
                  name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: colors.textPrimary,
                  ),
                ),
              ),
            ),
            if (lockedLabel != null) ...[
              const SizedBox(width: 6),
              Tooltip(
                message: lockedLabel!,
                child: Icon(
                  Icons.lock_outline_rounded,
                  size: 14,
                  color: colors.textMuted,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 2),
        Text(
          meta,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12.5,
            height: 1.35,
            color: colors.textSecondary,
          ),
        ),
        if (latencyText != null) ...[
          const SizedBox(height: 2),
          Text(
            latencyText!,
            style: TextStyle(
              fontSize: 12,
              color: colors.textSecondary,
              fontFeatures: AppTokens.tabularFontFeatures,
            ),
          ),
        ],
      ],
    );
    final glyphBox = Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: colors.surfaceMuted,
        borderRadius: BorderRadius.circular(10),
      ),
      alignment: Alignment.center,
      child: DesktopIcon(glyph, size: 19, color: colors.textSecondary),
    );
    final copyButton = IconButton(
      onPressed: onCopy,
      tooltip: copyLabel,
      constraints: const BoxConstraints.tightFor(width: 32, height: 32),
      padding: EdgeInsets.zero,
      icon: const DesktopIcon('copy', size: 14),
      color: colors.textMuted,
    );
    final disclosure = DesktopIcon(
      'chevron-right',
      size: 16,
      color: colors.textMuted,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final stacked =
                  constraints.maxWidth < 640 ||
                  MediaQuery.textScalerOf(context).scale(14) > 18;
              if (stacked) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        glyphBox,
                        const SizedBox(width: 12),
                        Expanded(child: identity),
                        copyButton,
                        disclosure,
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      alignment: WrapAlignment.end,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 10,
                      runSpacing: 6,
                      children: [
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: (constraints.maxWidth - 12).clamp(
                              120.0,
                              240.0,
                            ),
                          ),
                          child: status,
                        ),
                        ?action,
                      ],
                    ),
                  ],
                );
              }
              return Row(
                children: [
                  glyphBox,
                  const SizedBox(width: 12),
                  Expanded(child: identity),
                  copyButton,
                  const SizedBox(width: 8),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 160),
                    child: status,
                  ),
                  if (action != null) ...[
                    const SizedBox(width: 12),
                    SizedBox(width: 88, child: action!),
                  ],
                  const SizedBox(width: 6),
                  disclosure,
                ],
              );
            },
          ),
          if (notes.isNotEmpty) ...[
            const SizedBox(height: 6),
            for (final note in notes)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  note,
                  style: TextStyle(fontSize: 12, color: colors.warningText),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
