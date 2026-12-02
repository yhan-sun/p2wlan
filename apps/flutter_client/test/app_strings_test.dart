import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/features/rooms/room_strings.dart';
import 'package:p2wlan_flutter_client/features/wake/wake_strings.dart';

void main() {
  group('supported languages', () {
    test('zh-Hans and en both construct', () {
      expect(AppStrings.fromCode('zh-Hans').isZh, isTrue);
      expect(AppStrings.fromCode('en').isZh, isFalse);
    });
  });

  group('terminology consistency', () {
    test('path terms are stable across locales', () {
      final zh = AppStrings.fromCode('zh-Hans');
      final en = AppStrings.fromCode('en');
      expect(zh.direct, '直连');
      expect(en.direct, 'Direct');
      expect(zh.relay, '中继');
      expect(en.relay, 'Relay');
      expect(zh.probing, '探测中');
      expect(en.probing.toLowerCase(), 'probing');
      expect(zh.offline, '离线');
      expect(en.offline, 'Offline');
    });

    test('navigation labels are consistent', () {
      final zh = AppStrings.fromCode('zh-Hans');
      final en = AppStrings.fromCode('en');
      expect(zh.home, '首页');
      expect(en.home, 'Home');
      expect(zh.nodes, '节点');
      expect(en.nodes, 'Nodes');
      expect(zh.settings, isNotEmpty);
      expect(en.settings, isNotEmpty);
      expect(zh.diagnostics, isNotEmpty);
      expect(en.diagnostics, isNotEmpty);
      expect(zh.troubleshooting, '故障排查');
      expect(en.troubleshooting, 'Troubleshooting');
    });

    test('pending NAT classification uses a clear detection state', () {
      final zh = AppStrings.fromCode('zh-Hans');
      final en = AppStrings.fromCode('en');
      expect(zh.natTypeDetectionInProgress, '检测中');
      expect(zh.natTypeDetectionInProgressDetail, contains('全锥形'));
      expect(en.natTypeDetectionInProgress, 'Detecting');
      expect(en.natTypeDetectionInProgressDetail, contains('Full Cone'));
      expect(zh.natTypeConservativeFallbackDetail, contains('端口受限锥形'));
      expect(
        en.natTypeConservativeFallbackDetail,
        contains('Port-Restricted Cone'),
      );
      expect(zh.natTraversalTypeCompactLabel(NatTraversalType.fullCone), '全锥形');
      expect(
        zh.natTraversalTypeCompactLabel(NatTraversalType.restrictedCone),
        '受限锥形',
      );
      expect(
        zh.natTraversalTypeCompactLabel(NatTraversalType.portRestrictedCone),
        '端口受限锥形',
      );
      expect(
        zh.natTraversalTypeCompactLabel(NatTraversalType.symmetric),
        '对称型',
      );
      expect(
        en.natTraversalTypeCompactLabel(NatTraversalType.fullCone),
        'Full Cone',
      );
      expect(
        en.natTraversalTypeCompactLabel(NatTraversalType.restrictedCone),
        'Restricted Cone',
      );
      expect(
        en.natTraversalTypeCompactLabel(NatTraversalType.portRestrictedCone),
        'Port-Restricted Cone',
      );
      expect(
        en.natTraversalTypeCompactLabel(NatTraversalType.symmetric),
        'Symmetric',
      );
      expect(zh.natTraversalTypeCompactLabel(NatTraversalType.unknown), '未确认');
      expect(
        en.natTraversalTypeCompactLabel(NatTraversalType.unknown),
        'Unconfirmed',
      );
    });
  });

  group('key user-facing getters are present', () {
    test('core copy is non-empty for both locales', () {
      for (final code in ['zh-Hans', 'en']) {
        final s = AppStrings.fromCode(code);
        expect(s.signIn.trim(), isNotEmpty);
        expect(s.createAccount.trim(), isNotEmpty);
        expect(s.diagnosticsSubtitle.trim(), isNotEmpty);
        expect(s.onboardingTitle.trim(), isNotEmpty);
        expect(s.networkAndRoutes.trim(), isNotEmpty);
        expect(s.overviewHealthyTitle.trim(), isNotEmpty);
        expect(s.loginErrorUnknownTitle.trim(), isNotEmpty);
        expect(s.settingsSaveFailed.trim(), isNotEmpty);
      }
    });
  });

  group('plural handling (English)', () {
    test('device count uses singular for 1', () {
      final en = AppStrings.fromCode('en');
      expect(en.deviceCountSummary(1, 1), '1 other device · 1 online');
      expect(en.deviceCountSummary(2, 1), '2 other devices · 1 online');
      expect(en.devicesNeedPathReview(1), '1 device needs path review');
      expect(en.devicesNeedPathReview(2), '2 devices need path review');
      expect(en.shellPeersOnline(1), '1 device online');
      expect(en.shellPeersOnline(2), '2 devices online');
    });

    test('Chinese does not inflect', () {
      final zh = AppStrings.fromCode('zh-Hans');
      expect(zh.deviceCountSummary(1, 1), '其他设备 1 台 · 1 在线');
      expect(zh.deviceCountSummary(2, 1), '其他设备 2 台 · 1 在线');
      expect(zh.devicesNeedPathReview(1), '1 台设备的连接路径需要检查');
    });
  });

  group('dynamic copy stays per-locale', () {
    test('device count phrasing is locale independent, not spliced', () {
      final zh = AppStrings.fromCode('zh-Hans');
      final en = AppStrings.fromCode('en');
      expect(zh.devicesOnlineOk(3), contains('台在线'));
      expect(en.devicesOnlineOk(3), '3 online, no path anomalies');
    });

    test(
      'homeNetworksNeedAttention inflects singular vs plural in English',
      () {
        final en = AppStrings.fromCode('en');
        expect(en.homeNetworksNeedAttention(1), '1 network needs attention');
        expect(en.homeNetworksNeedAttention(2), '2 networks need attention');
      },
    );

    test('all 5 locale tables preserve keys and placeholder tokens', () {
      List<String> placeholders(String text) =>
          RegExp(r'\{(\d+)\}').allMatches(text).map((m) => m.group(0)!).toList()
            ..sort();

      final appBase = AppStrings.localeTables[AppLanguage.english]!;
      final appPluralKeys = appBase.keys
          .where((k) => k.endsWith('_one'))
          .toSet();
      final appRequiredKeys = appBase.keys.toSet().difference(appPluralKeys);
      for (final lang in AppLanguage.values) {
        final table = AppStrings.localeTables[lang]!;
        expect(
          table.keys.toSet().containsAll(appRequiredKeys),
          isTrue,
          reason: 'AppStrings missing keys for ${lang.code}',
        );
        for (final key in appRequiredKeys) {
          if (appBase[key]!.isNotEmpty) {
            expect(
              table[key]!.trim().isNotEmpty,
              isTrue,
              reason: 'AppStrings blank value for ${lang.code}:$key',
            );
          }
          expect(
            placeholders(table[key]!),
            placeholders(appBase[key]!),
            reason: 'AppStrings placeholder mismatch for ${lang.code}:$key',
          );
        }
      }

      final wakeBase = WakeStrings.localeTables[AppLanguage.english]!;
      for (final lang in AppLanguage.values) {
        final table = WakeStrings.localeTables[lang]!;
        expect(
          table.keys.toSet(),
          wakeBase.keys.toSet(),
          reason: 'WakeStrings key mismatch for ${lang.code}',
        );
        for (final key in wakeBase.keys) {
          expect(
            placeholders(table[key]!),
            placeholders(wakeBase[key]!),
            reason: 'WakeStrings placeholder mismatch for ${lang.code}:$key',
          );
        }
      }

      final roomBase = RoomStrings.localeTables[AppLanguage.english]!;
      for (final lang in const [
        AppLanguage.english,
        AppLanguage.traditionalChinese,
        AppLanguage.japanese,
        AppLanguage.korean,
      ]) {
        final table = RoomStrings.localeTables[lang]!;
        expect(
          table.keys.toSet(),
          roomBase.keys.toSet(),
          reason: 'RoomStrings key mismatch for ${lang.code}',
        );
        for (final key in roomBase.keys) {
          expect(
            placeholders(table[key]!),
            placeholders(roomBase[key]!),
            reason: 'RoomStrings placeholder mismatch for ${lang.code}:$key',
          );
        }
      }

      for (final lang in AppLanguage.values) {
        final appStrings = AppStrings(lang);
        final wakeStrings = WakeStrings.forLanguage(lang);
        final roomStrings = RoomStrings.forLanguage(lang);
        expect(appStrings.signIn.trim().isNotEmpty, isTrue);
        expect(wakeStrings.title.trim().isNotEmpty, isTrue);
        expect(roomStrings.text('房间号 {0}', ['12345678']), isNotEmpty);
      }
    });
  });
}
