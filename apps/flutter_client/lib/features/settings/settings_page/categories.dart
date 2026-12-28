part of '../settings_page.dart';

/// Second-level settings categories. These are NOT product navigation —
/// they are content navigation inside the Settings section, so they live
/// outside [P2WlanSection].
enum SettingsCategory {
  general,
  appearance,
  accountNetwork,
  advancedNetwork,
  developer,
  about;

  /// User-facing label in the given locale.
  String label(AppStrings strings, {bool desktop = false}) {
    return switch (this) {
      SettingsCategory.general => strings.settingsSectionGeneral,
      SettingsCategory.appearance => strings.appearanceLabel,
      SettingsCategory.about => strings.aboutLabel,
      SettingsCategory.accountNetwork => strings.settingsSectionAccountNetwork,
      SettingsCategory.advancedNetwork =>
        strings.settingsSectionAdvancedNetwork,
      SettingsCategory.developer =>
        desktop
            ? strings.diagnostics
            : strings.settingsSectionDeveloperDiagnostics,
    };
  }

  String get iconAsset {
    return switch (this) {
      SettingsCategory.general => 'sliders',
      SettingsCategory.appearance => 'layers',
      SettingsCategory.accountNetwork => 'shield',
      SettingsCategory.advancedNetwork => 'network',
      SettingsCategory.developer => 'activity',
      SettingsCategory.about => 'status-info',
    };
  }

  IconData get icon {
    return switch (this) {
      SettingsCategory.general => Icons.tune_rounded,
      SettingsCategory.appearance => Icons.contrast_rounded,
      SettingsCategory.about => Icons.info_outline_rounded,
      SettingsCategory.accountNetwork => Icons.admin_panel_settings_outlined,
      SettingsCategory.advancedNetwork => Icons.router_outlined,
      SettingsCategory.developer => Icons.monitor_heart_outlined,
    };
  }
}

/// Categories to show for a given capability set. Categories without a real
/// capability are hidden entirely — never rendered as a row of disabled pages.
List<SettingsCategory> visibleSettingsCategories(
  PlatformCapabilities caps, {
  bool desktop = false,
}) {
  final categories = <SettingsCategory>[
    SettingsCategory.general,
    if (desktop) SettingsCategory.appearance,
    SettingsCategory.accountNetwork,
  ];
  if (caps.canActAsLocalVpnNode) {
    categories.add(SettingsCategory.advancedNetwork);
  }
  categories.add(SettingsCategory.developer);
  if (desktop) categories.add(SettingsCategory.about);
  return categories;
}

/// A compact rail still leaves room for stacked controls at 800px window width.
const _settingsDesktopSidebarBreakpoint = 584.0;
const _settingsTouchSidebarBreakpoint = 880.0;

bool _usesDesktopSettings(BuildContext context) =>
    AppTokens.isDesktopPlatform(Theme.of(context).platform);

enum _SettingsLayout { expanded, rootDetail }

extension _PreferenceCopy on AppStrings {
  String get backToSettingsOverview => switch (appLanguage) {
    AppLanguage.english => 'Back to settings',
    AppLanguage.simplifiedChinese => '返回设置',
    AppLanguage.traditionalChinese => '返回設定',
    AppLanguage.japanese => '設定に戻る',
    AppLanguage.korean => '설정으로 돌아가기',
  };

  String get appearanceLabel => switch (appLanguage) {
    AppLanguage.english => 'Appearance',
    AppLanguage.simplifiedChinese => '外观',
    AppLanguage.traditionalChinese => '外觀',
    AppLanguage.japanese => '外観',
    AppLanguage.korean => '화면 설정',
  };

  String get aboutLabel => switch (appLanguage) {
    AppLanguage.english => 'About & updates',
    AppLanguage.simplifiedChinese => '关于',
    AppLanguage.traditionalChinese => '關於',
    AppLanguage.japanese => '情報と更新',
    AppLanguage.korean => '정보 및 업데이트',
  };

  String get settingsDeviceSectionLabel => switch (appLanguage) {
    AppLanguage.english => 'Device',
    AppLanguage.simplifiedChinese => '设备',
    AppLanguage.traditionalChinese => '裝置',
    AppLanguage.japanese => 'デバイス',
    AppLanguage.korean => '기기',
  };

  String get settingsConnectionSectionLabel => switch (appLanguage) {
    AppLanguage.english => 'Connection',
    AppLanguage.simplifiedChinese => '连接',
    AppLanguage.traditionalChinese => '連線',
    AppLanguage.japanese => '接続',
    AppLanguage.korean => '연결',
  };

  String get settingsAccountCurrentLabel => switch (appLanguage) {
    AppLanguage.english => 'Current account',
    AppLanguage.simplifiedChinese => '当前账户',
    AppLanguage.traditionalChinese => '目前帳戶',
    AppLanguage.japanese => '現在のアカウント',
    AppLanguage.korean => '현재 계정',
  };

  String get settingsRemoteWakeSectionLabel => switch (appLanguage) {
    AppLanguage.english => 'Remote wake',
    AppLanguage.simplifiedChinese => '远程开机',
    AppLanguage.traditionalChinese => '遠端開機',
    AppLanguage.japanese => 'リモート起動',
    AppLanguage.korean => '원격 깨우기',
  };

  String get settingsDiagnosticsServiceGroup => switch (appLanguage) {
    AppLanguage.english => 'Local service',
    AppLanguage.simplifiedChinese => '本机服务',
    AppLanguage.traditionalChinese => '本機服務',
    AppLanguage.japanese => 'ローカルサービス',
    AppLanguage.korean => '로컬 서비스',
  };

  String get settingsLogsBuildGroup => switch (appLanguage) {
    AppLanguage.english => 'Logs & build',
    AppLanguage.simplifiedChinese => '日志与构建',
    AppLanguage.traditionalChinese => '日誌與建置',
    AppLanguage.japanese => 'ログとビルド',
    AppLanguage.korean => '로그 및 빌드',
  };

  String get settingsAboutP2wlanLabel => switch (appLanguage) {
    AppLanguage.english => 'About P2WLAN',
    AppLanguage.simplifiedChinese => '关于 P2WLAN',
    AppLanguage.traditionalChinese => '關於 P2WLAN',
    AppLanguage.japanese => 'P2WLAN について',
    AppLanguage.korean => 'P2WLAN 정보',
  };

  String get settingsCopyPathLabel => switch (appLanguage) {
    AppLanguage.english => 'Copy path',
    AppLanguage.simplifiedChinese => '复制路径',
    AppLanguage.traditionalChinese => '複製路徑',
    AppLanguage.japanese => 'パスをコピー',
    AppLanguage.korean => '경로 복사',
  };

  String get settingsOpenTroubleshootingLabel => switch (appLanguage) {
    AppLanguage.english => 'Open troubleshooting',
    AppLanguage.simplifiedChinese => '打开故障排查',
    AppLanguage.traditionalChinese => '開啟故障排解',
    AppLanguage.japanese => 'トラブルシューティングを開く',
    AppLanguage.korean => '문제 해결 열기',
  };

  String get signOutImpact => switch (appLanguage) {
    AppLanguage.english => 'This removes the saved sign-in on this device. Unsaved settings will be lost.',
    AppLanguage.simplifiedChinese => '将清除这台设备上保存的登录凭据，未保存的设置也会丢失。',
    AppLanguage.traditionalChinese => '將清除此裝置儲存的登入憑證，未儲存的設定也會遺失。',
    AppLanguage.japanese => 'この端末のログイン情報が削除され、未保存の設定は破棄されます。',
    AppLanguage.korean => '이 기기에 저장된 로그인 정보가 삭제되며 저장하지 않은 설정은 사라집니다.',
  };
}
