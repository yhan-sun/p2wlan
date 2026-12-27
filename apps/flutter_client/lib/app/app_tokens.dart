import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Design tokens for P2WLAN Flutter Client UI/UX.
/// Calm connectivity aesthetic: modern, reliable, precise, and platform-neutral.
abstract final class AppTokens {
  // Neutral desktop workspace. Touch surfaces retain the warmer base;
  // the original deep green remains the light wordmark, not a page tint.
  static const colorDesktopCanvas = Color(0xFFFAFAFA);
  static const colorDesktopBorder = Color(0xFFE4E7E6);
  static const colorDesktopHover = Color(0xFFEEF1F2);
  static const colorBg = Color(0xFFF7F7F4);
  static const colorSurface = Color(0xFFFCFCF9);
  static const colorSurfaceSubtle = Color(0xFFF3F4F5);
  static const colorBorder = Color(0xFFE4E7E6);
  static const colorBorderSubtle = Color(0xFFEBEDEC);
  static const colorTextPrimary = Color(0xFF181D1C);
  static const colorTextSecondary = Color(0xFF505B57);
  static const colorTextMuted = Color(0xFF626C68);
  // 4.5:1 or better for 13 px label text on neutral and selected surfaces.
  static const colorAction = Color(0xFF196C57);
  static const colorAccent = Color(0xFF173E3C);

  // Dark theme: charcoal with a subtle green undertone.
  static const colorDarkBg = Color(0xFF151817);
  static const colorDarkSurface = Color(0xFF202523);
  static const colorDarkSurfaceSubtle = Color(0xFF191D1C);
  static const colorDarkBorder = Color(0xFF303734);
  static const colorDarkBorderSubtle = Color(0xFF303633);
  static const colorDarkTextPrimary = Color(0xFFEDF0EE);
  static const colorDarkTextSecondary = Color(0xFFB7C0BC);
  static const colorDarkTextMuted = Color(0xFF9AA7A1);
  static const colorDarkAccent = Color(0xFF65C5A6);

  // Product semantics. Relay and warning both use amber with distinct roles.
  static const colorGoodBg = Color(0xFFE9F4EE);
  static const colorGoodBorder = Color(0xFFC8DFD2);
  static const colorGoodText = Color(0xFF21644E);
  static const colorWarnBg = Color(0xFFFAF1E4);
  static const colorWarnBorder = Color(0xFFE6D6BC);
  static const colorWarnText = Color(0xFF81531E);
  static const colorBadBg = Color(0xFFF9EDE9);
  static const colorBadBorder = Color(0xFFEACCC4);
  static const colorBadText = Color(0xFF9A3C31);
  static const colorNeutralBg = Color(0xFFEBEEE8);
  static const colorNeutralBorder = Color(0xFFD9DED6);
  static const colorNeutralText = colorTextMuted;
  static const colorProgress = Color(0xFF285E98);

  static const colorDarkGoodBg = Color(0xFF213731);
  static const colorDarkGoodBorder = Color(0xFF395A4D);
  static const colorDarkGoodText = Color(0xFF81D7B8);
  static const colorDarkGoodDot = Color(0xFF58C8A0);
  static const colorDarkWarnBg = Color(0xFF372D20);
  static const colorDarkWarnBorder = Color(0xFF5E4D35);
  static const colorDarkWarnText = Color(0xFFF0C180);
  static const colorDarkWarnDot = Color(0xFFDBA959);
  static const colorDarkBadBg = Color(0xFF392825);
  static const colorDarkBadBorder = Color(0xFF63413B);
  static const colorDarkBadText = Color(0xFFF0A399);
  static const colorDarkBadDot = Color(0xFFE58276);
  static const colorDarkNeutralBg = Color(0xFF2B322E);
  static const colorDarkNeutralBorder = Color(0xFF465049);
  static const colorDarkNeutralText = colorDarkTextSecondary;
  static const colorDarkNeutralDot = Color(0xFF89988F);
  static const colorDarkProgress = Color(0xFF91BDFC);

  static const colorConsoleBg = Color(0xFF141918);
  static const colorConsoleBorder = Color(0xFF2D3833);
  static const colorConsoleText = Color(0xFFE5ECE8);

  // Brand double-ring ribbon and connection-state artwork. Dark surfaces use
  // the luminous cyan -> blue -> violet stops; light surfaces use the darker
  // high-contrast sibling so decorative strokes stay legible on light cards.
  static const colorBrandStart = Color(0xFF47F9DA);
  static const colorBrandMid = Color(0xFF7BCEFF);
  static const colorBrandEnd = Color(0xFFAC92FF);
  static const colorBrandDeepStart = Color(0xFF006C61);
  static const colorBrandDeepMid = Color(0xFF2458A6);
  static const colorBrandDeepEnd = Color(0xFF5642B8);
  static const colorBrandNode = Color(0xFFFFFFFF);
  static const colorBrandGlow = Color(0x3363EDD9);

  /// Shared icon family geometry: one 24-unit optical grid, one line weight,
  /// rounded caps/joins, and an optional secondary-tone layer.
  static const iconStrokeWidth = 1.8;
  static const iconOpticalSizes = <double>[16, 20, 24, 32];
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

  // Touch Targets
  static const minTouchTarget = 48.0;
  static const desktopControlHeight = 32.0;
  static const desktopNavHeight = 36.0;
  static const desktopSidebarWidth = 180.0;
  static const desktopRailWidth = 56.0;
  static const desktopTitleSize = 23.0;
  static const mobileNavHeight = 68.0;
  static const desktopToolbarHeight = 48.0;
  static const desktopPagePadding = space24;
  static const desktopPageMaxWidth = 1040.0;
  static double desktopPageGutter(double width) =>
      width < 480 ? space16 : space24;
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
