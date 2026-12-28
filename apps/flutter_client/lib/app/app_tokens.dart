import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Design tokens for P2WLAN Flutter Client UI/UX.
/// Calm connectivity aesthetic: modern, reliable, precise, and platform-neutral.
abstract final class AppTokens {
  // First-design (P2WLAN Design Review 01) light palette. Keep the original
  // public token names so existing pages and tests continue to compile; the
  // literal values now come from design.css. Sidebar/splash-specific fills live
  // in the design* constants below.
  static const colorDesktopCanvas = Color(0xFFFFFFFF);
  static const colorDesktopBorder = Color(0xFFE9EFF2);
  static const colorDesktopHover = Color(0xFFEDF2F5);
  static const colorBg = Color(0xFFFFFFFF);
  static const colorSurface = Color(0xFFFFFFFF);
  static const colorSurfaceSubtle = Color(0xFFF3F6F8);
  static const colorBorder = Color(0xFFE9EFF2);
  static const colorBorderSubtle = Color(0xFFEEF3F5);
  static const colorTextPrimary = Color(0xFF18232D);
  static const colorTextSecondary = Color(0xFF52616E);
  static const colorTextMuted = Color(0xFF62717E);
  // 4.5:1 or better for 13 px label text on neutral and selected surfaces.
  static const colorAction = Color(0xFF008272);
  static const colorAccent = Color(0xFF007969);

  // Dark theme: independent first-design palette (not an inverted light tint).
  static const colorDarkBg = Color(0xFF15181D);
  static const colorDarkSurface = Color(0xFF21272F);
  static const colorDarkSurfaceSubtle = Color(0xFF101317);
  static const colorDarkBorder = Color(0xFF2C343D);
  static const colorDarkBorderSubtle = Color(0xFF242B33);
  static const colorDarkTextPrimary = Color(0xFFF1F5F8);
  static const colorDarkTextSecondary = Color(0xFFC1CBD4);
  static const colorDarkTextMuted = Color(0xFFA5B1BE);
  static const colorDarkAccent = Color(0xFF65DDC1);

  // Shared design.css literals. Dark is selected by brightness, never derived
  // by alpha-blending the light palette.
  static const designBgLight = Color(0xFFFFFFFF);
  static const designBgDark = Color(0xFF15181D);
  static const designSideLight = Color(0xFFF3F5F7);
  static const designSideDark = Color(0xFF101317);
  static const designFadeLight = Color(0xFFEEF9F7);
  static const designFadeDark = Color(0xFF172B2C);
  static const designSoftLight = Color(0xFFF3F6F8);
  static const designSoftDark = Color(0xFF21272F);
  static const designLineLight = Color(0xFFE9EFF2);
  static const designLineDark = Color(0xFF2C343D);
  static const designMintLight = Color(0xFFDCF1EB);
  static const designMintDark = Color(0xFF1D3E3B);
  static const designTealLight = Color(0xFF007969);
  static const designTealDark = Color(0xFF65DDC1);
  static const designBlueLight = Color(0xFF376CD6);
  static const designBlueDark = Color(0xFF83AAFE);
  static const designSandLight = Color(0xFF9A5C12);
  static const designSandDark = Color(0xFFEDB76D);
  static const designActionLight = Color(0xFF008272);
  static const designActionDark = Color(0xFF006E60);
  static const designDialogBarrierLight = Color(0x380E1928);
  static const designDialogBarrierDark = Color(0x7003070E);
  static const designDangerLight = Color(0xFFBB3D39);
  static const designDangerDark = Color(0xFFFF9085);
  static const designDimLight = Color(0xFF62717E);
  static const designDimDark = Color(0xFFA5B1BE);
  static const designSubLight = Color(0xFF52616E);
  static const designSubDark = Color(0xFFC1CBD4);
  static const designModalDark = Color(0xFF232831);
  static const designModalInputDark = Color(0xFF323844);

  // Product semantics. Relay and warning both use amber with distinct roles.
  static const colorGoodBg = Color(0xFFDCF1EB);
  static const colorGoodBorder = Color(0xFFC3E1DA);
  static const colorGoodText = Color(0xFF007969);
  static const colorWarnBg = Color(0xFFF9F1E5);
  static const colorWarnBorder = Color(0xFFE8D6BC);
  static const colorWarnText = Color(0xFF8F5510);
  static const colorBadBg = Color(0xFFFAEBE9);
  static const colorBadBorder = Color(0xFFEACBC8);
  static const colorBadText = Color(0xFFBB3D39);
  static const colorNeutralBg = Color(0xFFF0F3F5);
  static const colorNeutralBorder = Color(0xFFDEE5E9);
  static const colorNeutralText = colorTextMuted;
  static const colorProgress = Color(0xFF376CD6);

  static const colorDarkGoodBg = Color(0xFF1D3E3B);
  static const colorDarkGoodBorder = Color(0xFF2B5751);
  static const colorDarkGoodText = Color(0xFF65DDC1);
  static const colorDarkGoodDot = Color(0xFF65DDC1);
  static const colorDarkWarnBg = Color(0xFF30281D);
  static const colorDarkWarnBorder = Color(0xFF54452F);
  static const colorDarkWarnText = Color(0xFFE0A85A);
  static const colorDarkWarnDot = Color(0xFFEDB76D);
  static const colorDarkBadBg = Color(0xFF332224);
  static const colorDarkBadBorder = Color(0xFF5D3936);
  static const colorDarkBadText = Color(0xFFFF9085);
  static const colorDarkBadDot = Color(0xFFFF9085);
  static const colorDarkNeutralBg = Color(0xFF252C34);
  static const colorDarkNeutralBorder = Color(0xFF3A444E);
  static const colorDarkNeutralText = colorDarkTextSecondary;
  static const colorDarkNeutralDot = Color(0xFF8B98A6);
  static const colorDarkProgress = Color(0xFF83AAFE);

  static const colorConsoleBg = Color(0xFF141918);
  static const colorConsoleBorder = Color(0xFF2D3833);
  static const colorConsoleText = Color(0xFFE5ECE8);

  // Wave/double-ring connection artwork from the first design draft:
  // teal -> blue -> violet, identical stops in both themes.
  static const colorBrandStart = Color(0xFF00B695);
  static const colorBrandMid = Color(0xFF258DCB);
  static const colorBrandEnd = Color(0xFF8E75ED);
  static const colorBrandDeepStart = Color(0xFF006C61);
  static const colorBrandDeepMid = Color(0xFF2458A6);
  static const colorBrandDeepEnd = Color(0xFF5642B8);
  static const colorBrandNode = Color(0xFFFFFFFF);
  static const colorBrandGlow = Color(0x3363EDD9);

  /// Shared icon family geometry: one 24-unit optical grid, 1.65–1.85 line
  /// weight, rounded caps/joins, and an optional secondary-tone layer.
  static const iconStrokeWidth = 1.8;
  static const iconStrokeMin = 1.65;
  static const iconStrokeMax = 1.85;
  static const iconOpticalSizes = <double>[16, 20, 24, 32];

  /// First-design review sizes (16/18/20/24); legacy 32 stays available.
  static const iconDesignSizes = <double>[16, 18, 20, 24];
  static const iconLarge = 24.0;
  static const iconExtraLarge = 32.0;
  static const iconSecondaryColor = Color(0xFF5B5F68);
  static const iconSecondaryOpacity = 0.55;

  /// Brand double-ring interaction timing. A connection confirmation is a
  /// one-shot handshake trace: travel, settle, and a short cancellable reverse.
  static const durationHandshake = Duration(milliseconds: 760);
  static const durationHandshakeSettle = Duration(milliseconds: 260);
  static const durationHandshakeCancel = Duration(milliseconds: 180);
  static const curveHandshake = Cubic(0.2, 0.78, 0.18, 1.0);
  static const curveHandshakeSettle = Cubic(0.16, 1.0, 0.3, 1.0);
  static const curveHandshakeCancel = Cubic(0.4, 0.0, 0.8, 0.2);

  static const elevationFlat = 0.0;
  static const elevationMenu = 4.0;
  static const elevationDialog = 8.0;
  static const shadowBorder = <BoxShadow>[];
  static const shadowMenu = <BoxShadow>[
    BoxShadow(color: Color(0x1F0F172A), blurRadius: 16, offset: Offset(0, 4)),
  ];
  static const shadowDialog = <BoxShadow>[
    BoxShadow(color: Color(0x290F172A), blurRadius: 28, offset: Offset(0, 10)),
  ];
  static const shadowOverlay = <BoxShadow>[
    BoxShadow(color: Color(0x33000000), blurRadius: 28, offset: Offset(0, -8)),
  ];

  // --- Radius & Spacing ---
  static const radiusXs = 4.0;
  static const radiusSm = 8.0;
  static const radiusMd = 10.0;
  static const radiusLg = 10.0;

  /// Semantic radius roles. Prefer these in new UI:
  /// controls/inputs → [radiusControl]; panels/cards → [radiusPanel];
  /// dialogs/sheets/popovers → [radiusOverlay]; inner chips → [radiusChip].
  static const radiusControl = radiusSm;
  static const radiusPanel = radiusMd;
  static const radiusOverlay = 12.0;
  static const radiusChip = radiusXs;

  // --- Spacing scale (visual rhythm) ---
  // page/section/card rhythm uses these; per-row or painter-specific offsets
  // may stay local literals.
  static const space2 = 2.0;
  static const space4 = 4.0;
  static const space6 = 6.0;
  static const space8 = 8.0;
  static const space10 = 10.0;
  static const space12 = 12.0;
  static const space14 = 14.0;
  static const space16 = 16.0;
  static const space20 = 20.0;
  static const space24 = 24.0;
  static const space28 = 28.0;
  static const space32 = 32.0;
  static const space40 = 40.0;

  // First-design desktop geometry (design.css 1080×752 reference).
  static const desktopSidebarWidth = 181.0;
  static const desktopSidebarPadding = 13.0;
  static const desktopSidebarNavHeight = 39.0;
  static const desktopSidebarNavGap = 5.0;
  static const desktopSidebarGroupGap = 15.0;
  static const desktopSidebarFooterBottom = 23.0;
  static const desktopShellTitleHeight = 82.0;
  static const desktopContentGutter = 33.0;
  static const designControlHeight = 33.0;
  static const designButtonRadius = 9.0;
  static const designNavRadius = 10.0;

  /// Unified hover/focus fill radius for clickable rows (polish round).
  static const designHoverRadius = 8.0;
  static const designModalRadius = 20.0;
  static const designPanelRadius = 13.0;
  static const designLoginButtonHeight = 40.0;
  static const designLoginInputHeight = 42.0;
  static const designLoginFormWidth = 332.0;
  static const designLoginBrandTop = 58.0;

  // Touch Targets
  static const minTouchTarget = 48.0;
  static const desktopControlHeight = designControlHeight;
  static const desktopNavHeight = desktopSidebarNavHeight;
  static const desktopRailWidth = 56.0;
  static const desktopTitleSize = 24.0;
  static const mobileNavHeight = 68.0;
  static const desktopToolbarHeight = 48.0;
  static const desktopPagePadding = space24;
  static const desktopPageMaxWidth = 1040.0;
  static double desktopPageGutter(double width) => width >= 900
      ? desktopContentGutter
      : width < 480
      ? space16
      : space24;
  static const iconSm = 16.0;
  static const iconMd = 20.0;
  static const borderWidth = 1.0;

  static bool isDesktopPlatform(TargetPlatform platform) => switch (platform) {
    TargetPlatform.macOS ||
    TargetPlatform.windows ||
    TargetPlatform.linux => true,
    _ => false,
  };

  // --- Durations & Curves ---
  static const durationFast = Duration(milliseconds: 110);
  static const durationMedium = Duration(milliseconds: 160);
  static const durationDisclosure = Duration(milliseconds: 180);
  static const durationDismiss = Duration(milliseconds: 140);
  static const durationPanel = Duration(milliseconds: 220);
  static const durationNavigation = Duration(milliseconds: 220);
  static const curveEase = Curves.easeOutQuart;
  // Copy confirmation resets after one shared interval in every surface.
  static const durationCopyFeedback = Duration(milliseconds: 1600);
  // Chart-only timings keep their sampling semantics: the activity sweep is
  // a coarse window transition, the speed-test reveal follows 200ms samples.
  static const durationChartWindow = Duration(milliseconds: 260);
  static const durationChartSampleReveal = Duration(milliseconds: 134);
  static const durationConnectedPulse = Duration(milliseconds: 650);

  /// Continuous row hover fade; pointer entry/exit both reverse from the
  /// current value without a dead-time timer.
  static const durationHover = Duration(milliseconds: 130);
  // Legacy delayed-intent timings kept for modules that still use
  // SidebarHoverIntent directly until their own polish pass migrates.
  static const durationHoverEnter = Duration(milliseconds: 60);
  static const durationHoverExit = Duration(milliseconds: 36);
  static const durationTooltipWait = Duration(milliseconds: 500);

  // --- Tabular Figures TextStyle modifier ---
  static const tabularFontFeatures = [FontFeature.tabularFigures()];

  // Ordered locale-specific fallbacks. The first families are the native UI
  // faces for that language on Windows/macOS, followed by the open-source
  // Noto/Source Han/WenQuanYi faces available on Linux and SDK ports.
  static const _fallbackHans = [
    'Microsoft YaHei UI',
    'Microsoft YaHei',
    'PingFang SC',
    'Hiragino Sans GB',
    'Noto Sans CJK SC',
    'Source Han Sans SC',
    'WenQuanYi Micro Hei',
  ];
  static const _fallbackHant = [
    'Microsoft JhengHei UI',
    'Microsoft JhengHei',
    'PingFang TC',
    'Noto Sans CJK TC',
    'Source Han Sans TC',
  ];
  static const _fallbackJa = [
    'Yu Gothic UI',
    'Yu Gothic',
    'Hiragino Sans',
    'Noto Sans CJK JP',
    'Source Han Sans JP',
  ];
  static const _fallbackKo = [
    'Malgun Gothic',
    'Apple SD Gothic Neo',
    'Noto Sans CJK KR',
    'Source Han Sans KR',
  ];
  static const _platformFallback = [
    'Segoe UI',
    'SF Pro Text',
    'Roboto',
    'Noto Sans',
    'Arial',
    'sans-serif',
  ];

  /// Default fallback order kept for callers that do not know the locale.
  static const fontFamilyFallback = [
    ..._fallbackHans,
    ..._fallbackHant,
    ..._fallbackJa,
    ..._fallbackKo,
    'HarmonyOS Sans',
    ..._platformFallback,
  ];

  /// Locale-aware fallback list. Simplified Chinese fonts must not precede the
  /// Japanese/Korean native faces for those locales, otherwise kanji/hangul
  /// can render with Chinese glyph shapes and baselines.
  static List<String> fontFamilyFallbackFor(String? languageCode) {
    final code = (languageCode ?? '').trim().toLowerCase().replaceAll('_', '-');
    final parts = code.split('-').where((part) => part.isNotEmpty).toList();
    final lang = parts.isNotEmpty ? parts.first : '';
    final rest = parts.skip(1).toSet();
    if (lang == 'zh') {
      final traditional =
          rest.contains('hant') ||
          rest.contains('tw') ||
          rest.contains('hk') ||
          rest.contains('mo');
      return [
        ...(traditional ? _fallbackHant : _fallbackHans),
        ...(traditional ? _fallbackHans : _fallbackHant),
        ..._fallbackJa,
        ..._fallbackKo,
        'HarmonyOS Sans',
        ..._platformFallback,
      ];
    }
    if (lang == 'ja') {
      return [
        ..._fallbackJa,
        ..._fallbackHans,
        ..._fallbackHant,
        ..._fallbackKo,
        'HarmonyOS Sans',
        ..._platformFallback,
      ];
    }
    if (lang == 'ko') {
      return [
        ..._fallbackKo,
        ..._fallbackHans,
        ..._fallbackHant,
        ..._fallbackJa,
        'HarmonyOS Sans',
        ..._platformFallback,
      ];
    }
    return fontFamilyFallback;
  }

  /// Native UI family for Latin text, with an explicit OHOS/Harmony branch.
  /// Unknown SDK ports fall back to the common open-source sans family.
  static String primaryFontFamilyFor(
    TargetPlatform platform, {
    String? operatingSystem,
  }) {
    if (operatingSystem == 'ohos') return 'HarmonyOS Sans';
    return switch (platform) {
      TargetPlatform.windows => 'Segoe UI',
      TargetPlatform.macOS || TargetPlatform.iOS => 'SF Pro Text',
      TargetPlatform.android || TargetPlatform.fuchsia => 'Roboto',
      // Covers Linux and additional platforms supplied by SDK ports.
      _ => 'Noto Sans',
    };
  }

  /// Use the native UI family for Latin text on each desktop/mobile platform
  /// and let the ordered fallback list fill in CJK glyphs. In particular,
  /// Windows must not inherit the renderer's generic fallback family: that
  /// produces visibly mismatched weights and awkward Chinese glyph metrics.
  static String get primaryFontFamily =>
      primaryFontFamilyFor(defaultTargetPlatform);
}
