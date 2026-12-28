import 'package:flutter/material.dart';

import 'app_tokens.dart';

/// Product-semantic colors that Material's `ColorScheme` cannot express
/// cleanly (connection path states, subtle status surfaces, console, text
/// hierarchy, interaction surfaces).
///
/// Both palettes are static constants; widgets read them through
/// [P2WlanColors.of] and never branch on `Theme.of(context).brightness`.
@immutable
class P2WlanColors extends ThemeExtension<P2WlanColors> {
  const P2WlanColors({
    required this.focus,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.border,
    required this.borderStrong,
    required this.divider,
    required this.surface,
    required this.surfaceElevated,
    required this.surfaceMuted,
    required this.selectedSurface,
    required this.hoverSurface,
    required this.direct,
    required this.relay,
    required this.probing,
    required this.offline,
    required this.successSurface,
    required this.successBorder,
    required this.successText,
    required this.successDot,
    required this.warningSurface,
    required this.warningBorder,
    required this.warningText,
    required this.warningDot,
    required this.dangerSurface,
    required this.dangerBorder,
    required this.dangerText,
    required this.dangerDot,
    required this.neutralSurface,
    required this.neutralBorder,
    required this.neutralText,
    required this.neutralDot,
    required this.consoleSurface,
    required this.consoleBorder,
    required this.consoleText,
  });

  // Text hierarchy.
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;

  // Lines.
  final Color border;
  final Color borderStrong;
  final Color divider;

  // Surface hierarchy.
  final Color surface;
  final Color surfaceElevated;
  final Color surfaceMuted;
  final Color selectedSurface;
  final Color hoverSurface;

  // Connection path semantics. Relay can remain healthy and usable.
  final Color direct;
  final Color relay;
  final Color probing;
  final Color offline;

  // Status tone surfaces (bg / border / text / dot).
  final Color successSurface;
  final Color successBorder;
  final Color successText;
  final Color successDot;
  final Color warningSurface;
  final Color warningBorder;
  final Color warningText;
  final Color warningDot;
  final Color dangerSurface;
  final Color dangerBorder;
  final Color dangerText;
  final Color dangerDot;
  final Color neutralSurface;
  final Color neutralBorder;
  final Color neutralText;
  final Color neutralDot;

  // Technical console (logs / raw JSON / commands). Intentionally the same
  // dark terminal look in both themes.
  final Color consoleSurface;
  final Color consoleBorder;
  final Color consoleText;

  Color get progress => probing;
  // Semantic names keep interaction states separate from transport quality.
  Color get connected => successDot;
  Color get disconnected => neutralDot;
  Color get connecting => probing;
  Color get reconnecting => warningDot;
  Color get disabled => textMuted;
  final Color focus;

  static const light = P2WlanColors(
    focus: AppTokens.designTealLight,
    textPrimary: AppTokens.colorTextPrimary,
    textSecondary: AppTokens.colorTextSecondary,
    textMuted: AppTokens.colorTextMuted,
    border: AppTokens.colorBorder,
    borderStrong: Color(0xFFCFD8DD),
    divider: AppTokens.colorBorder,
    surface: AppTokens.colorSurface,
    surfaceElevated: AppTokens.designBgLight,
    surfaceMuted: AppTokens.colorSurfaceSubtle,
    selectedSurface: AppTokens.designMintLight,
    hoverSurface: Color(0xFFEDF2F5),
    direct: AppTokens.designTealLight,
    relay: AppTokens.designSandLight,
    probing: AppTokens.designBlueLight,
    offline: AppTokens.designDimLight,
    successSurface: AppTokens.designMintLight,
    successBorder: AppTokens.colorGoodBorder,
    successText: AppTokens.designTealLight,
    successDot: Color(0xFF18A383),
    warningSurface: AppTokens.colorWarnBg,
    warningBorder: AppTokens.colorWarnBorder,
    warningText: Color(0xFF8F5510),
    warningDot: AppTokens.designSandLight,
    dangerSurface: AppTokens.colorBadBg,
    dangerBorder: AppTokens.colorBadBorder,
    dangerText: AppTokens.designDangerLight,
    dangerDot: AppTokens.designDangerLight,
    neutralSurface: AppTokens.colorNeutralBg,
    neutralBorder: AppTokens.colorNeutralBorder,
    neutralText: AppTokens.colorTextSecondary,
    neutralDot: Color(0xFF97A2AA),
    consoleSurface: AppTokens.colorConsoleBg,
    consoleBorder: AppTokens.colorConsoleBorder,
    consoleText: AppTokens.colorConsoleText,
  );

  static const dark = P2WlanColors(
    focus: AppTokens.designTealDark,
    textPrimary: AppTokens.colorDarkTextPrimary,
    textSecondary: AppTokens.colorDarkTextSecondary,
    textMuted: AppTokens.colorDarkTextMuted,
    border: AppTokens.colorDarkBorder,
    borderStrong: Color(0xFF46515C),
    divider: AppTokens.colorDarkBorder,
    surface: AppTokens.designBgDark,
    surfaceElevated: AppTokens.designModalDark,
    surfaceMuted: AppTokens.colorDarkSurface,
    selectedSurface: AppTokens.designMintDark,
    hoverSurface: Color(0xFF242B33),
    direct: AppTokens.designTealDark,
    relay: AppTokens.designSandDark,
    probing: AppTokens.designBlueDark,
    offline: AppTokens.designDimDark,
    successSurface: AppTokens.designMintDark,
    successBorder: AppTokens.colorDarkGoodBorder,
    successText: AppTokens.designTealDark,
    successDot: AppTokens.designTealDark,
    warningSurface: AppTokens.colorDarkWarnBg,
    warningBorder: AppTokens.colorDarkWarnBorder,
    warningText: Color(0xFFE0A85A),
    warningDot: AppTokens.designSandDark,
    dangerSurface: AppTokens.colorDarkBadBg,
    dangerBorder: AppTokens.colorDarkBadBorder,
    dangerText: AppTokens.designDangerDark,
    dangerDot: AppTokens.designDangerDark,
    neutralSurface: AppTokens.colorDarkNeutralBg,
    neutralBorder: AppTokens.colorDarkNeutralBorder,
    neutralText: AppTokens.colorDarkNeutralText,
    neutralDot: AppTokens.colorDarkNeutralDot,
    consoleSurface: AppTokens.colorConsoleBg,
    consoleBorder: AppTokens.colorConsoleBorder,
    consoleText: AppTokens.colorConsoleText,
  );

  /// Resolves the palette for [context]. The official `AppTheme` themes always
  /// register the extension explicitly; this fallback only guards against a
  /// theme that lacks it, choosing the palette that matches the effective
  /// brightness so a dark theme never silently falls back to light colors.
  static P2WlanColors of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<P2WlanColors>() ??
        (theme.brightness == Brightness.dark
            ? P2WlanColors.dark
            : P2WlanColors.light);
  }

  /// First-design primary-action fill for buttons that commit an operation.
  /// Selection/links/focus keep [focus] (teal); filled action buttons use the
  /// slightly deeper action fill with white text, as in design.css.
  static Color actionFor(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
      ? AppTokens.designActionDark
      : AppTokens.designActionLight;

  @override
  P2WlanColors copyWith({
    Color? focus,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? border,
    Color? borderStrong,
    Color? divider,
    Color? surface,
    Color? surfaceElevated,
    Color? surfaceMuted,
    Color? selectedSurface,
    Color? hoverSurface,
    Color? direct,
    Color? relay,
    Color? probing,
    Color? offline,
    Color? successSurface,
    Color? successBorder,
    Color? successText,
    Color? successDot,
    Color? warningSurface,
    Color? warningBorder,
    Color? warningText,
    Color? warningDot,
    Color? dangerSurface,
    Color? dangerBorder,
    Color? dangerText,
    Color? dangerDot,
    Color? neutralSurface,
    Color? neutralBorder,
    Color? neutralText,
    Color? neutralDot,
    Color? consoleSurface,
    Color? consoleBorder,
    Color? consoleText,
  }) {
    return P2WlanColors(
      focus: focus ?? this.focus,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      border: border ?? this.border,
      borderStrong: borderStrong ?? this.borderStrong,
      divider: divider ?? this.divider,
      surface: surface ?? this.surface,
      surfaceElevated: surfaceElevated ?? this.surfaceElevated,
      surfaceMuted: surfaceMuted ?? this.surfaceMuted,
      selectedSurface: selectedSurface ?? this.selectedSurface,
      hoverSurface: hoverSurface ?? this.hoverSurface,
      direct: direct ?? this.direct,
      relay: relay ?? this.relay,
      probing: probing ?? this.probing,
      offline: offline ?? this.offline,
      successSurface: successSurface ?? this.successSurface,
      successBorder: successBorder ?? this.successBorder,
      successText: successText ?? this.successText,
      successDot: successDot ?? this.successDot,
      warningSurface: warningSurface ?? this.warningSurface,
      warningBorder: warningBorder ?? this.warningBorder,
      warningText: warningText ?? this.warningText,
      warningDot: warningDot ?? this.warningDot,
      dangerSurface: dangerSurface ?? this.dangerSurface,
      dangerBorder: dangerBorder ?? this.dangerBorder,
      dangerText: dangerText ?? this.dangerText,
      dangerDot: dangerDot ?? this.dangerDot,
      neutralSurface: neutralSurface ?? this.neutralSurface,
      neutralBorder: neutralBorder ?? this.neutralBorder,
      neutralText: neutralText ?? this.neutralText,
      neutralDot: neutralDot ?? this.neutralDot,
      consoleSurface: consoleSurface ?? this.consoleSurface,
      consoleBorder: consoleBorder ?? this.consoleBorder,
      consoleText: consoleText ?? this.consoleText,
    );
  }

  @override
  P2WlanColors lerp(ThemeExtension<P2WlanColors>? other, double t) {
    if (other is! P2WlanColors) return this;
    return P2WlanColors(
      focus: Color.lerp(focus, other.focus, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      border: Color.lerp(border, other.border, t)!,
      borderStrong: Color.lerp(borderStrong, other.borderStrong, t)!,
      divider: Color.lerp(divider, other.divider, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceElevated: Color.lerp(surfaceElevated, other.surfaceElevated, t)!,
      surfaceMuted: Color.lerp(surfaceMuted, other.surfaceMuted, t)!,
      selectedSurface: Color.lerp(selectedSurface, other.selectedSurface, t)!,
      hoverSurface: Color.lerp(hoverSurface, other.hoverSurface, t)!,
      direct: Color.lerp(direct, other.direct, t)!,
      relay: Color.lerp(relay, other.relay, t)!,
      probing: Color.lerp(probing, other.probing, t)!,
      offline: Color.lerp(offline, other.offline, t)!,
      successSurface: Color.lerp(successSurface, other.successSurface, t)!,
      successBorder: Color.lerp(successBorder, other.successBorder, t)!,
      successText: Color.lerp(successText, other.successText, t)!,
      successDot: Color.lerp(successDot, other.successDot, t)!,
      warningSurface: Color.lerp(warningSurface, other.warningSurface, t)!,
      warningBorder: Color.lerp(warningBorder, other.warningBorder, t)!,
      warningText: Color.lerp(warningText, other.warningText, t)!,
      warningDot: Color.lerp(warningDot, other.warningDot, t)!,
      dangerSurface: Color.lerp(dangerSurface, other.dangerSurface, t)!,
      dangerBorder: Color.lerp(dangerBorder, other.dangerBorder, t)!,
      dangerText: Color.lerp(dangerText, other.dangerText, t)!,
      dangerDot: Color.lerp(dangerDot, other.dangerDot, t)!,
      neutralSurface: Color.lerp(neutralSurface, other.neutralSurface, t)!,
      neutralBorder: Color.lerp(neutralBorder, other.neutralBorder, t)!,
      neutralText: Color.lerp(neutralText, other.neutralText, t)!,
      neutralDot: Color.lerp(neutralDot, other.neutralDot, t)!,
      consoleSurface: Color.lerp(consoleSurface, other.consoleSurface, t)!,
      consoleBorder: Color.lerp(consoleBorder, other.consoleBorder, t)!,
      consoleText: Color.lerp(consoleText, other.consoleText, t)!,
    );
  }
}
