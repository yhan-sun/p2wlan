part of '../settings_page.dart';

/// Choose by looking at the actual app palettes. Compact layouts keep the
/// same selection model through the standard adaptive segmented control.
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
          child: Row(
            key: const ValueKey('settings-theme-select'),
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: AppTokens.space12,
            children: [
              for (final entry in [
                (AppThemeMode.system, strings.themeSystem),
                (AppThemeMode.light, strings.themeLight),
                (AppThemeMode.dark, strings.themeDark),
              ])
                Expanded(
                  child: Semantics(
                    selected: selected == entry.$1,
                    inMutuallyExclusiveGroup: true,
                    child: OutlinedButton(
                      key: ValueKey('settings-palette-${entry.$1.code}'),
                      onPressed: onChanged == null
                          ? null
                          : () => onChanged!(entry.$1.code),
                      style: OutlinedButton.styleFrom(
                        alignment: AlignmentDirectional.topStart,
                        padding: const EdgeInsets.all(AppTokens.space10),
                        foregroundColor: selected == entry.$1
                            ? theme.colorScheme.primary
                            : colors.textPrimary,
                        side: BorderSide(
                          color: selected == entry.$1
                              ? theme.colorScheme.primary
                              : colors.border,
                          width: selected == entry.$1 ? 1.5 : 1,
                        ),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(
                              AppTokens.radiusSm,
                            ),
                            child: CustomPaint(
                              painter: _PaletteSample(entry.$1),
                              child: const AspectRatio(aspectRatio: 1.85),
                            ),
                          ),
                          const SizedBox(height: AppTokens.space8),
                          Row(
                            children: [
                              Expanded(child: Text(entry.$2)),
                              if (selected == entry.$1)
                                const Icon(Icons.check_rounded, size: 16),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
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
