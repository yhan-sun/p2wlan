import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'app_tokens.dart';
import 'p2wlan_colors.dart';

abstract final class AppTheme {
  static ThemeData get lightTheme => _theme(Brightness.light);
  static ThemeData get darkTheme => _theme(Brightness.dark);

  /// Theme with locale-aware CJK fallbacks and the resolved OS font branch.
  static ThemeData lightThemeFor(
    String? languageCode, {
    String? operatingSystem,
  }) => _theme(
    Brightness.light,
    languageCode: languageCode,
    operatingSystem: operatingSystem,
  );

  static ThemeData darkThemeFor(
    String? languageCode, {
    String? operatingSystem,
  }) => _theme(
    Brightness.dark,
    languageCode: languageCode,
    operatingSystem: operatingSystem,
  );

  static ThemeData _theme(
    Brightness brightness, {
    String? languageCode,
    String? operatingSystem,
  }) {
    final dark = brightness == Brightness.dark;
    final primaryFont = AppTokens.primaryFontFamilyFor(
      defaultTargetPlatform,
      operatingSystem: operatingSystem,
    );
    final fontFallback = languageCode == null
        ? AppTokens.fontFamilyFallback
        : AppTokens.fontFamilyFallbackFor(languageCode);
    final desktop = AppTokens.isDesktopPlatform(defaultTargetPlatform);
    final colors = dark ? P2WlanColors.dark : P2WlanColors.light;
    final canvas = dark
        ? AppTokens.colorDarkBg
        : desktop
        ? AppTokens.colorDesktopCanvas
        : AppTokens.colorBg;
    final primary = colors.focus;
    final onPrimary = dark ? canvas : colors.surfaceElevated;
    final action = dark
        ? AppTokens.designActionDark
        : AppTokens.designActionLight;
    final scheme = ColorScheme(
      brightness: brightness,
      surface: colors.surface,
      onSurface: colors.textPrimary,
      onSurfaceVariant: colors.textSecondary,
      outline: colors.border,
      outlineVariant: colors.divider,
      primary: primary,
      onPrimary: onPrimary,
      primaryContainer: colors.selectedSurface,
      onPrimaryContainer: colors.textPrimary,
      secondary: primary,
      onSecondary: onPrimary,
      secondaryContainer: colors.selectedSurface,
      onSecondaryContainer: colors.textPrimary,
      error: colors.dangerText,
      onError: dark ? canvas : colors.surfaceElevated,
      surfaceContainerHighest: colors.surfaceMuted,
      surfaceContainerHigh: colors.surfaceElevated,
      surfaceContainer: colors.surface,
      surfaceContainerLow: canvas,
      surfaceContainerLowest: canvas,
    );
    final radius = BorderRadius.circular(
      desktop ? AppTokens.designButtonRadius : AppTokens.radiusControl,
    );
    final shape = RoundedRectangleBorder(borderRadius: radius);
    final controlHeight = desktop
        ? AppTokens.desktopControlHeight
        : AppTokens.minTouchTarget;
    final controlText = TextStyle(
      fontFamily: primaryFont,
      fontFamilyFallback: fontFallback,
      fontFeatures: desktop ? AppTokens.tabularFontFeatures : null,
      fontSize: desktop ? 13 : 14,
      fontWeight: desktop ? FontWeight.w500 : FontWeight.w600,
    );

    ButtonStyle button({
      required Color foreground,
      Color? background,
      Color? disabledBackground,
      Color? focus,
      bool outlined = false,
      bool icon = false,
    }) {
      final resting = outlined
          ? BorderSide(color: colors.border)
          : BorderSide.none;
      return ButtonStyle(
        foregroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.disabled)
              ? colors.disabled
              : foreground,
        ),
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.disabled)
              ? disabledBackground
              : background,
        ),
        mouseCursor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.disabled)
              ? SystemMouseCursors.basic
              : SystemMouseCursors.click,
        ),
        side: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.focused) &&
                  !states.contains(WidgetState.disabled)
              ? BorderSide(color: focus ?? primary, width: 2)
              : resting,
        ),
        overlayColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) return Colors.transparent;
          if (states.contains(WidgetState.pressed)) {
            return foreground.withValues(alpha: .12);
          }
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.focused)) {
            return foreground.withValues(alpha: .08);
          }
          return Colors.transparent;
        }),
        iconSize: WidgetStatePropertyAll(desktop ? 18 : 22),
        minimumSize: WidgetStatePropertyAll(Size.square(controlHeight)),
        padding: WidgetStatePropertyAll(
          icon
              ? EdgeInsets.all(desktop ? AppTokens.space6 : AppTokens.space8)
              : EdgeInsets.symmetric(
                  horizontal: AppTokens.space12,
                  vertical: desktop ? AppTokens.space6 : AppTokens.space10,
                ),
        ),
        tapTargetSize: desktop ? MaterialTapTargetSize.shrinkWrap : null,
        visualDensity: desktop ? VisualDensity.standard : null,
        textStyle: WidgetStatePropertyAll(controlText),
        shape: WidgetStatePropertyAll(shape),
        animationDuration: AppTokens.durationHover,
        splashFactory: NoSplash.splashFactory,
      );
    }

    OutlineInputBorder inputBorder(
      Color color, {
      double width = AppTokens.borderWidth,
    }) => OutlineInputBorder(
      borderRadius: radius,
      borderSide: BorderSide(color: color, width: width),
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      fontFamily: primaryFont,
      fontFamilyFallback: fontFallback,
      scaffoldBackgroundColor: canvas,
      colorScheme: scheme,
      textTheme: desktop ? _desktopTypography : null,
      extensions: [colors],
      hoverColor: colors.hoverSurface,
      splashFactory: NoSplash.splashFactory,
      highlightColor: primary.withValues(alpha: .08),
      focusColor: primary.withValues(alpha: .15),
      appBarTheme: AppBarTheme(
        backgroundColor: colors.surface,
        foregroundColor: colors.textPrimary,
        elevation: AppTokens.elevationFlat,
        scrolledUnderElevation: AppTokens.elevationFlat,
        surfaceTintColor: Colors.transparent,
        titleSpacing: AppTokens.space16,
        titleTextStyle: TextStyle(
          color: colors.textPrimary,
          fontSize: 16,
          fontWeight: FontWeight.w600,
          letterSpacing: 0,
          fontFamily: primaryFont,
          fontFamilyFallback: fontFallback,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        // First design: inputs are soft, borderless fields; only keyboard focus
        // draws the 1.5 px teal ring. Error guidance remains red text below.
        filled: true,
        fillColor: colors.surfaceMuted,
        isDense: desktop,
        prefixIconConstraints: BoxConstraints(
          minHeight: controlHeight,
          minWidth: controlHeight,
        ),
        suffixIconConstraints: BoxConstraints(
          minHeight: controlHeight,
          minWidth: controlHeight,
        ),
        contentPadding: EdgeInsets.symmetric(
          horizontal: desktop ? 13 : AppTokens.space12,
          vertical: desktop ? 10 : AppTokens.space12,
        ),
        labelStyle: TextStyle(
          color: colors.textSecondary,
          fontSize: desktop ? 13 : 14,
        ),
        floatingLabelStyle: TextStyle(
          color: primary,
          fontSize: desktop ? 13 : 14,
        ),
        hintStyle: TextStyle(
          color: colors.textMuted,
          fontSize: desktop ? 13 : 14,
        ),
        helperStyle: TextStyle(color: colors.textMuted, fontSize: 12),
        errorStyle: TextStyle(color: colors.dangerText, fontSize: 12),
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: inputBorder(primary, width: 1.5),
        errorBorder: InputBorder.none,
        focusedErrorBorder: inputBorder(primary, width: 1.5),
        disabledBorder: InputBorder.none,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: button(
          foreground: Colors.white,
          background: action,
          disabledBackground: colors.border,
          focus: onPrimary,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: button(foreground: colors.textSecondary),
      ),
      textButtonTheme: TextButtonThemeData(style: button(foreground: primary)),
      iconButtonTheme: IconButtonThemeData(
        style: button(foreground: colors.textSecondary, icon: true),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: button(foreground: colors.textPrimary, outlined: true).copyWith(
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? colors.selectedSurface
                : null,
          ),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: colors.surfaceMuted,
        selectedColor: colors.selectedSurface,
        secondarySelectedColor: colors.selectedSurface,
        side: BorderSide(color: colors.border),
        shape: shape,
        labelStyle: TextStyle(fontSize: 12, color: colors.textPrimary),
        secondaryLabelStyle: TextStyle(fontSize: 12, color: primary),
        checkmarkColor: primary,
        padding: const EdgeInsets.symmetric(horizontal: AppTokens.space8),
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: AppTokens.durationTooltipWait,
        padding: const EdgeInsets.symmetric(
          horizontal: AppTokens.space10,
          vertical: AppTokens.space6,
        ),
        constraints: const BoxConstraints(maxWidth: 320),
        decoration: BoxDecoration(
          color: colors.consoleSurface,
          borderRadius: BorderRadius.circular(AppTokens.radiusSm),
          border: Border.all(color: colors.consoleBorder),
        ),
        textStyle: controlText.copyWith(
          color: colors.consoleText,
          fontSize: desktop ? 12 : 14,
        ),
      ),
      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(colors.surfaceElevated),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          shadowColor: WidgetStatePropertyAll(AppTokens.shadowMenu.first.color),
          elevation: const WidgetStatePropertyAll(AppTokens.elevationMenu),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.all(AppTokens.space4),
          ),
          shape: WidgetStatePropertyAll(shape),
          side: const WidgetStatePropertyAll(BorderSide.none),
        ),
      ),
      menuButtonTheme: MenuButtonThemeData(
        style: button(foreground: colors.textPrimary),
      ),
      checkboxTheme: CheckboxThemeData(
        materialTapTargetSize: desktop
            ? MaterialTapTargetSize.shrinkWrap
            : MaterialTapTargetSize.padded,
        visualDensity: desktop ? VisualDensity.compact : VisualDensity.standard,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusXs),
        ),
        side: WidgetStateBorderSide.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return BorderSide.none;
          if (states.contains(WidgetState.disabled)) {
            return BorderSide(color: colors.borderStrong);
          }
          return BorderSide(
            color: states.contains(WidgetState.focused)
                ? primary
                : colors.textSecondary,
            width: 1.5,
          );
        }),
      ),
      dialogTheme: DialogThemeData(
        elevation: AppTokens.elevationDialog,
        barrierColor: brightness == Brightness.dark
            ? AppTokens.designDialogBarrierDark
            : AppTokens.designDialogBarrierLight,
        titleTextStyle: controlText.copyWith(
          fontWeight: FontWeight.w600,
          fontSize: desktop ? 17 : 20,
          color: colors.textPrimary,
        ),
        contentTextStyle: controlText.copyWith(
          fontWeight: FontWeight.w400,
          height: 1.5,
          color: colors.textSecondary,
        ),
        backgroundColor: colors.surfaceElevated,
        surfaceTintColor: Colors.transparent,
        shadowColor: AppTokens.shadowDialog.first.color,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusOverlay),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: colors.surfaceElevated,
        elevation: AppTokens.elevationMenu,
        shadowColor: AppTokens.shadowMenu.first.color,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusPanel),
        ),
      ),
      switchTheme: SwitchThemeData(
        materialTapTargetSize: desktop
            ? MaterialTapTargetSize.shrinkWrap
            : MaterialTapTargetSize.padded,
        overlayColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) return Colors.transparent;
          if (states.contains(WidgetState.focused) ||
              states.contains(WidgetState.pressed)) {
            return primary.withValues(alpha: .18);
          }
          return states.contains(WidgetState.hovered)
              ? primary.withValues(alpha: .09)
              : Colors.transparent;
        }),
        mouseCursor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.disabled)
              ? SystemMouseCursors.basic
              : SystemMouseCursors.click,
        ),
        thumbColor: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          if (states.contains(WidgetState.disabled)) {
            return selected
                ? onPrimary.withValues(alpha: 0.7)
                : colors.textMuted;
          }
          return selected ? onPrimary : colors.textSecondary;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          if (states.contains(WidgetState.disabled)) {
            return selected
                ? primary.withValues(alpha: 0.4)
                : colors.surfaceMuted.withValues(alpha: 0.6);
          }
          return selected ? primary : colors.surfaceMuted;
        }),
        trackOutlineColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? Colors.transparent
              : colors.border,
        ),
        trackOutlineWidth: const WidgetStatePropertyAll(AppTokens.borderWidth),
      ),
      scrollbarTheme: ScrollbarThemeData(
        thickness: const WidgetStatePropertyAll(6),
        radius: const Radius.circular(6),
        thumbColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.hovered) ||
                  states.contains(WidgetState.dragged)
              ? colors.textSecondary.withValues(alpha: 0.55)
              : colors.textMuted.withValues(alpha: 0.45),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: colors.consoleSurface,
        contentTextStyle: TextStyle(color: colors.consoleText, fontSize: 13),
        shape: shape,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: colors.surface,
        elevation: AppTokens.elevationFlat,
        indicatorColor: primary,
        indicatorShape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        ),
        height: AppTokens.mobileNavHeight,
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => TextStyle(
            fontSize: 12,
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w600
                : FontWeight.w500,
            color: states.contains(WidgetState.selected)
                ? primary
                : colors.textSecondary,
          ),
        ),
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            color: states.contains(WidgetState.selected)
                ? onPrimary
                : colors.textSecondary,
            size: 22,
          ),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: colors.divider,
        thickness: AppTokens.borderWidth,
        space: AppTokens.borderWidth,
      ),
    );
  }

  static const _desktopTypography = TextTheme(
    headlineSmall: TextStyle(
      fontFeatures: AppTokens.tabularFontFeatures,
      fontSize: AppTokens.desktopTitleSize,
      height: 1.2,
      fontWeight: FontWeight.w600,
      letterSpacing: -.65,
    ),
    titleLarge: TextStyle(
      fontFeatures: AppTokens.tabularFontFeatures,
      fontSize: 20,
      height: 1.3,
      fontWeight: FontWeight.w600,
      letterSpacing: -.4,
    ),
    titleMedium: TextStyle(
      fontFeatures: AppTokens.tabularFontFeatures,
      fontSize: 15,
      height: 1.35,
      fontWeight: FontWeight.w600,
      letterSpacing: 0,
    ),
    titleSmall: TextStyle(
      fontFeatures: AppTokens.tabularFontFeatures,
      fontSize: 13,
      height: 1.35,
      fontWeight: FontWeight.w600,
      letterSpacing: 0,
    ),
    bodyLarge: TextStyle(
      fontFeatures: AppTokens.tabularFontFeatures,
      fontSize: 14,
      height: 1.45,
      letterSpacing: 0,
    ),
    bodyMedium: TextStyle(
      fontFeatures: AppTokens.tabularFontFeatures,
      fontSize: 13,
      height: 1.45,
      letterSpacing: 0,
    ),
    bodySmall: TextStyle(
      fontFeatures: AppTokens.tabularFontFeatures,
      fontSize: 12,
      height: 1.4,
      letterSpacing: 0,
    ),
    labelLarge: TextStyle(
      fontFeatures: AppTokens.tabularFontFeatures,
      fontSize: 13,
      height: 1.35,
      fontWeight: FontWeight.w500,
      letterSpacing: 0,
    ),
    labelMedium: TextStyle(
      fontFeatures: AppTokens.tabularFontFeatures,
      fontSize: 12,
      height: 1.35,
      fontWeight: FontWeight.w500,
      letterSpacing: 0,
    ),
    labelSmall: TextStyle(
      fontFeatures: AppTokens.tabularFontFeatures,
      fontSize: 11,
      height: 1.35,
      fontWeight: FontWeight.w500,
      letterSpacing: .1,
    ),
  );
}

/// Shared compact/destructive/icon button variants. Feature pages use these
/// before adding local `styleFrom` overrides so density and focus rings stay
/// consistent across desktop and mobile.
abstract final class AppButtonStyles {
  static ButtonStyle compactOutlined(
    BuildContext context, {
    double minWidth = 0,
    BorderSide? side,
  }) {
    final colors = P2WlanColors.of(context);
    return OutlinedButton.styleFrom(
      foregroundColor: colors.textPrimary,
      side: side ?? BorderSide(color: colors.border),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusSm),
      ),
      minimumSize: Size(minWidth, AppTokens.desktopControlHeight),
      padding: const EdgeInsets.symmetric(horizontal: AppTokens.space12),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }

  static ButtonStyle compactFilled(
    BuildContext context, {
    double minWidth = 0,
    EdgeInsetsGeometry padding = const EdgeInsets.symmetric(
      horizontal: AppTokens.space8,
      vertical: AppTokens.space4,
    ),
  }) => FilledButton.styleFrom(
    padding: padding,
    minimumSize: Size(minWidth, AppTokens.desktopControlHeight),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppTokens.radiusSm),
    ),
  );

  static ButtonStyle dangerFilled(BuildContext context) {
    final colors = P2WlanColors.of(context);
    return FilledButton.styleFrom(
      backgroundColor: colors.dangerText,
      foregroundColor: colors.dangerSurface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusSm),
      ),
    );
  }

  static ButtonStyle compactIcon(BuildContext context) {
    final colors = P2WlanColors.of(context);
    return IconButton.styleFrom(
      foregroundColor: colors.textSecondary,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusSm),
      ),
    ).copyWith(
      side: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.focused)
            ? BorderSide(color: colors.focus, width: 1.5)
            : BorderSide.none,
      ),
    );
  }
}
