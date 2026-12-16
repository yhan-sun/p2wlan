part of '../settings_page.dart';

/// Keep the same three visual choices when the window or type gets narrow.
class _DesktopThemeOptions extends StatelessWidget {
  const _DesktopThemeOptions({
    required this.strings,
    required this.selected,
    required this.onChanged,
  });

  final AppStrings strings;
  final AppThemeMode selected;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: AppTokens.space8),
        Text(strings.themeMode, style: theme.textTheme.titleSmall),
        const SizedBox(height: AppTokens.space4),
        Text(
          strings.themeModeHelper,
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.textSecondary,
          ),
        ),
        const SizedBox(height: AppTokens.space16),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 576),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final stacked =
                  constraints.maxWidth < 560 ||
                  MediaQuery.textScalerOf(context).scale(14) > 18;
              return Flex(
                key: const ValueKey('settings-theme-select'),
                direction: stacked ? Axis.vertical : Axis.horizontal,
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: stacked
                    ? CrossAxisAlignment.stretch
                    : CrossAxisAlignment.start,
                spacing: stacked ? AppTokens.space8 : AppTokens.space12,
                children: [
                  for (final entry in [
                    (AppThemeMode.system, strings.themeSystem),
                    (AppThemeMode.light, strings.themeLight),
                    (AppThemeMode.dark, strings.themeDark),
                  ])
                    Flexible(
                      key: ValueKey(entry.$1),
                      flex: stacked ? 0 : 1,
                      fit: FlexFit.tight,
                      child: _DesktopThemeOption(
                        mode: entry.$1,
                        label: entry.$2,
                        selected: selected == entry.$1,
                        compact: stacked,
                        onPressed: onChanged == null
                            ? null
                            : () => onChanged!(entry.$1.code),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

class _DesktopThemeOption extends StatelessWidget {
  const _DesktopThemeOption({
    required this.mode,
    required this.label,
    required this.selected,
    required this.compact,
    required this.onPressed,
  });

  final AppThemeMode mode;
  final String label;
  final bool selected;
  final bool compact;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    final preview = ClipRRect(
      borderRadius: BorderRadius.circular(AppTokens.radiusSm),
      child: CustomPaint(
        key: ValueKey('settings-palette-preview-${mode.code}'),
        painter: _PaletteSample(mode),
        child: const AspectRatio(aspectRatio: 1.85),
      ),
    );
    final caption = Row(
      children: [
        Expanded(child: Text(label)),
        if (selected) const Icon(Icons.check_rounded, size: 16),
      ],
    );
    return Semantics(
      selected: selected,
      inMutuallyExclusiveGroup: true,
      child: OutlinedButton(
        key: ValueKey('settings-palette-${mode.code}'),
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          alignment: AlignmentDirectional.centerStart,
          padding: const EdgeInsets.all(AppTokens.space10),
          foregroundColor: selected ? primary : colors.textPrimary,
          side: BorderSide(
            color: selected ? primary : colors.border,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: compact
            ? Row(
                spacing: AppTokens.space12,
                children: [
                  SizedBox(width: 76, child: preview),
                  Expanded(child: caption),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                spacing: AppTokens.space8,
                children: [preview, caption],
              ),
      ),
    );
  }
}

/// A miniature window, not a simulated dashboard. The system option shows
/// the same chrome split across both appearances.
class _PaletteSample extends CustomPainter {
  const _PaletteSample(this.mode);
  final AppThemeMode mode;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    void sample(P2WlanColors colors, bool dark) {
      final accent = dark ? AppTokens.colorDarkAccent : AppTokens.colorAccent;
      void block(
        double x,
        double y,
        double w,
        double h,
        Color color, [
        double radius = 2,
      ]) {
        final rect = Rect.fromLTWH(
          size.width * x,
          size.height * y,
          size.width * w,
          size.height * h,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, Radius.circular(radius)),
          paint..color = color,
        );
      }

      block(0, 0, 1, 1, colors.surface, 0);
      block(0, 0, .27, 1, colors.surfaceMuted, 0);
      block(.04, .13, .12, .055, accent);
      block(.04, .33, .19, .1, colors.selectedSurface);
      block(.065, .37, .11, .026, accent);
      block(.065, .54, .13, .026, colors.textMuted);
      block(.065, .70, .09, .026, colors.textMuted);
      block(.34, .14, .27, .07, colors.textPrimary);
      block(.34, .36, .52, .04, colors.borderStrong);
      block(.34, .52, .38, .04, colors.borderStrong);
      block(.34, .72, .22, .12, accent, 3);
    }

    if (mode != AppThemeMode.dark) sample(P2WlanColors.light, false);
    if (mode == AppThemeMode.light) return;
    canvas.save();
    if (mode == AppThemeMode.system) {
      canvas.clipRect(
        Rect.fromLTRB(size.width / 2, 0, size.width, size.height),
      );
    }
    sample(P2WlanColors.dark, true);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PaletteSample oldDelegate) => mode != oldDelegate.mode;
}
