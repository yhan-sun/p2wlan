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
    final colors = P2WlanColors.of(context);
    final desktop = _usesDesktopSettings(context);
    final inset =
        desktop &&
            MediaQuery.sizeOf(context).width >= 520 &&
            MediaQuery.textScalerOf(context).scale(14) < 18
        ? 10.0
        : 0.0;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: inset),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            strings.themeMode,
            style: TextStyle(
              fontSize: 17,
              height: 1.25,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.35,
              color: colors.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            strings.themeModeHelper,
            style: TextStyle(
              fontSize: 13,
              height: 1.4,
              color: colors.textSecondary,
            ),
          ),
          const SizedBox(height: 18),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 430),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final stacked =
                    MediaQuery.sizeOf(context).width < 760 ||
                    constraints.maxWidth < 320 ||
                    MediaQuery.textScalerOf(context).scale(14) > 18;
                return Flex(
                  key: const ValueKey('settings-theme-select'),
                  direction: stacked ? Axis.vertical : Axis.horizontal,
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: stacked
                      ? CrossAxisAlignment.stretch
                      : CrossAxisAlignment.start,
                  spacing: stacked ? 12 : 18,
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
      ),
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
    final primary = colors.successText;
    final preview = DecoratedBox(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF19B99C), Color(0xFF8B83F0)],
        ),
        borderRadius: BorderRadius.circular(11),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3.5),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: CustomPaint(
            key: ValueKey('settings-palette-preview-${mode.code}'),
            painter: _PaletteSample(mode),
            child: const AspectRatio(aspectRatio: 1.82),
          ),
        ),
      ),
    );
    final caption = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (selected) ...[
          Icon(Icons.check_circle_outline_rounded, size: 15, color: primary),
          const SizedBox(width: 5),
        ],
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              height: 1.35,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? primary : colors.textSecondary,
            ),
          ),
        ),
      ],
    );
    final card = Semantics(
      selected: selected,
      inMutuallyExclusiveGroup: true,
      button: true,
      child: OutlinedButton(
        key: ValueKey('settings-palette-${mode.code}'),
        onPressed: onPressed,
        style:
            OutlinedButton.styleFrom(
              padding: const EdgeInsets.all(4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.compact,
              side: BorderSide.none,
              backgroundColor: Colors.transparent,
              foregroundColor: colors.textPrimary,
              overlayColor: Colors.transparent,
              splashFactory: NoSplash.splashFactory,
              animationDuration: _dHoverFadeDuration,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ).copyWith(
              backgroundColor: WidgetStateProperty.resolveWith((states) {
                const active = {
                  WidgetState.hovered,
                  WidgetState.focused,
                  WidgetState.pressed,
                };
                return states.any(active.contains)
                    ? colors.surfaceMuted.withValues(alpha: 0.72)
                    : Colors.transparent;
              }),
              side: WidgetStateProperty.resolveWith((states) {
                return BorderSide(
                  color: states.contains(WidgetState.focused)
                      ? Theme.of(context).colorScheme.primary
                      : Colors.transparent,
                  width: 1.5,
                );
              }),
            ),
        child: compact
            ? Row(
                spacing: 12,
                children: [
                  SizedBox(width: 104, child: preview),
                  Expanded(child: caption),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                spacing: 10,
                children: [preview, caption],
              ),
      ),
    );
    return card;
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
    void rrect(double x, double y, double w, double h, Color color, double r) {
      final rect = Rect.fromLTWH(
        size.width * x,
        size.height * y,
        size.width * w,
        size.height * h,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(r)),
        paint..color = color,
      );
    }

    void lightSample() {
      rrect(0, 0, 1, 1, const Color(0xFFF8FAFC), 0);
      rrect(0, 0, .30, 1, const Color(0xFFE8EDF2), 0);
      rrect(.04, .22, .13, .08, const Color(0xFF16A88D), 3);
      rrect(.04, .42, .21, .08, const Color(0xFFCBD4DC), 3);
      rrect(.04, .60, .16, .08, const Color(0xFFCBD4DC), 3);
      rrect(.36, .22, .24, .08, const Color(0xFF16A88D), 3);
      rrect(.36, .42, .51, .08, const Color(0xFFCED7DF), 3);
      rrect(.36, .62, .40, .08, const Color(0xFFCED7DF), 3);
    }

    void darkSample() {
      rrect(0, 0, 1, 1, const Color(0xFF191D22), 0);
      rrect(0, 0, .30, 1, const Color(0xFF242A31), 0);
      rrect(.04, .22, .13, .08, const Color(0xFF35C4A6), 3);
      rrect(.04, .42, .21, .08, const Color(0xFF46515C), 3);
      rrect(.04, .60, .16, .08, const Color(0xFF46515C), 3);
      rrect(.36, .22, .24, .08, const Color(0xFF35C4A6), 3);
      rrect(.36, .42, .51, .08, const Color(0xFF596572), 3);
      rrect(.36, .62, .40, .08, const Color(0xFF596572), 3);
    }

    if (mode == AppThemeMode.light) {
      lightSample();
    } else if (mode == AppThemeMode.dark) {
      darkSample();
    } else {
      lightSample();
      canvas.save();
      canvas.clipRect(
        Rect.fromLTWH(size.width / 2, 0, size.width / 2, size.height),
      );
      darkSample();
      canvas.restore();
      // Keep the horizontal text bars crossing the split like the reference.
      rrect(.36, .22, .18, .08, const Color(0xFF18B99C), 3);
      rrect(.36, .42, .40, .08, const Color(0xFFB8C3CC), 3);
      rrect(.36, .62, .32, .08, const Color(0xFFB8C3CC), 3);
    }
  }

  @override
  bool shouldRepaint(_PaletteSample oldDelegate) => mode != oldDelegate.mode;
}
