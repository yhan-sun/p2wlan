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
    required this.membership,
    required this.longLabels,
    required this.code,
    required this.onCopy,
    required this.copyLabel,
    required this.owner,
    required this.members,
    required this.connection,
    required this.notes,
    this.lockedLabel,
    this.action,
    this.latency,
  });

  final String name;
  final String membership;
  final bool longLabels;
  final String code;
  final String copyLabel;
  final VoidCallback? onCopy;
  final String owner;
  final Widget members;
  final Widget connection;
  final Widget? latency;
  final List<String> notes;
  final String? lockedLabel;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final metadata = theme.textTheme.bodySmall!.copyWith(
      color: colors.textSecondary,
    );
    final identity = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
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
                  style: theme.textTheme.titleSmall,
                ),
              ),
            ),
            if (lockedLabel != null) ...[
              const SizedBox(width: AppTokens.space4),
              Tooltip(
                message: lockedLabel,
                child: Icon(
                  Icons.lock_outline_rounded,
                  color: colors.textMuted,
                  size: AppTokens.iconSm,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: AppTokens.space4),
        Wrap(
          spacing: AppTokens.space8,
          runSpacing: AppTokens.space4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(membership, style: metadata),
            Tooltip(
              message: owner,
              excludeFromSemantics: true,
              child: Text(
                owner,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: metadata,
              ),
            ),
          ],
        ),
      ],
    );
    final roomCode = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            code,
            style: metadata.copyWith(
              fontFeatures: AppTokens.tabularFontFeatures,
            ),
          ),
        ),
        IconButton(
          onPressed: onCopy,
          tooltip: copyLabel,
          constraints: const BoxConstraints.tightFor(
            width: AppTokens.desktopControlHeight,
            height: AppTokens.desktopControlHeight,
          ),
          padding: EdgeInsets.zero,
          icon: const DesktopIcon('copy', size: 14),
        ),
      ],
    );
    final disclosure = DesktopIcon(
      'chevron-right',
      size: 16,
      color: colors.textMuted,
    );
    final primary = theme.colorScheme.primary;
    final dark = theme.brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: AlignmentDirectional.topStart,
          end: AlignmentDirectional.bottomEnd,
          colors: [
            Color.alphaBlend(
              primary.withValues(alpha: dark ? 0.14 : 0.055),
              colors.surfaceElevated,
            ),
            colors.surfaceElevated,
          ],
        ),
        border: Border.all(color: colors.border),
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
        boxShadow: [
          BoxShadow(
            color: Color.fromARGB(dark ? 44 : 12, 11, 31, 36),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scale = (MediaQuery.textScalerOf(context).scale(14) / 14).clamp(
            1.0,
            double.infinity,
          );
          // Keep actions and this device's state aligned even if an owner
          // has no owner-latency reading. Long translations need more space.
          final wide =
              constraints.maxWidth >= (longLabels ? 880 : 700) * scale &&
              scale <= 1.2;
          final medium = constraints.maxWidth >= 480 * scale && scale <= 1.4;
          final buttonWidth = (longLabels ? 146 : 114) * scale.clamp(1.0, 1.4);
          final columns = [
            SizedBox(width: (longLabels ? 119 : 84) * scale, child: members),
            SizedBox(width: (longLabels ? 104 : 80) * scale, child: latency),
            if (wide)
              SizedBox(width: (longLabels ? 170 : 138) * scale, child: roomCode)
            else if (medium)
              const Spacer(),
            SizedBox(
              width: (longLabels ? 200 : 106) * scale,
              child: connection,
            ),
            if (action != null) SizedBox(width: buttonWidth, child: action),
          ];
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (wide)
                Row(
                  spacing: AppTokens.space12,
                  children: [
                    Expanded(child: identity),
                    ...columns,
                    disclosure,
                  ],
                )
              else ...[
                Row(
                  spacing: AppTokens.space8,
                  children: [
                    Expanded(child: identity),
                    if (medium) roomCode,
                    disclosure,
                  ],
                ),
                const SizedBox(height: AppTokens.space8),
                if (medium)
                  Row(
                    spacing: AppTokens.space8,
                    children: longLabels && constraints.maxWidth < 625 * scale
                        ? [
                            Expanded(flex: 10, child: members),
                            Expanded(
                              flex: 10,
                              child: latency ?? const SizedBox.shrink(),
                            ),
                            Expanded(flex: 13, child: connection),
                            if (action != null)
                              SizedBox(width: buttonWidth, child: action),
                          ]
                        : columns,
                  )
                else
                  Wrap(
                    spacing: AppTokens.space16,
                    runSpacing: AppTokens.space8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      roomCode,
                      members,
                      ?latency,
                      connection,
                      ?action,
                    ],
                  ),
              ],
              if (notes.isNotEmpty) ...[
                const SizedBox(height: AppTokens.space8),
                for (final note in notes)
                  Text(
                    note,
                    style: metadata.copyWith(color: colors.warningText),
                  ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _RoomRowMetric extends StatelessWidget {
  const _RoomRowMetric({required this.label, required this.value});

  final String label;
  final Widget value;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: Theme.of(context).textTheme.labelSmall
              ?.copyWith(color: P2WlanColors.of(context).textSecondary),
        ),
        const SizedBox(height: AppTokens.space4),
        value,
      ],
    );
  }
}
