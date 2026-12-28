import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/l10n/runtime_messages.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/features/rooms/room_strings.dart';
import 'package:p2wlan_flutter_client/features/wake/wake_strings.dart';
import 'package:p2wlan_flutter_client/shared/permission_copy.dart';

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

    test('diagnostics copy uses natural Chinese service terms', () {
      final zh = AppStrings.fromCode('zh-Hans');
      final zhHant = AppStrings.fromCode('zh-Hant');
      expect(zh.clientLogFileLabel, '客户端启动日志');
      expect(zh.daemonLogFileLabel, '本地服务日志');
      expect(zh.recentDaemonLogs, '最近本地服务日志');
      expect(zhHant.clientLogFileLabel, '用戶端啟動日誌');
      expect(zhHant.daemonLogFileLabel, '本機服務日誌');
      expect(zhHant.recentDaemonLogs, '最近本機服務日誌');
      expect(zh.restartRequiredDetail, contains('本地服务'));
      expect(zhHant.restartRequiredDetail, contains('本機服務'));
      expect(zh.localServiceSubtitle, contains('本地服务'));
      expect(zhHant.localServiceSubtitle, contains('本機服務'));

      // Technical identifiers, protocols, paths and raw diagnostic values stay.
      expect(zh.diagnosticsUrlHelper, contains('p2wlan-daemon'));
      expect(zh.daemonControlText, contains('p2wlan-daemon'));
      expect(zh.onboardingDaemonSubtitle, contains('p2wlan-daemon'));
      expect(zh.daemonBinaryLoadFailed, contains('p2wlan-daemon'));
      expect(zh.daemonWintunDllMissing, contains('p2wlan-daemon.exe'));
      expect(zh.permActionWintunMissing(), contains('wintun.dll'));
      expect(zh.permActionWintunMissing(), contains('P2WLAN_WINTUN_DLL'));
      expect(zh.daemonStartupTimeout, contains('Control HTTPS/WSS'));
      expect(zh.daemonStartupTimeout, contains('CA'));
      expect(zhHant.daemonStartupTimeout, contains('Control HTTPS/WSS'));
      expect(zhHant.daemonStartupTimeout, contains('CA'));
      const rawPath = '~/.local/state/p2wlan/logs/p2wlan-daemon.log';
      expect(zh.diagnosticsLogFileMissing(rawPath), contains(rawPath));
      expect(zhHant.diagnosticsLogFileMissing(rawPath), contains(rawPath));
      expect(
        zh.diagnosticsLogFileMissing(rawPath),
        isNot(contains('daemon 日志')),
      );
      expect(
        zhHant.diagnosticsLogFileMissing(rawPath),
        isNot(contains('daemon 日誌')),
      );
    });

    test('Chinese tables contain no mixed generic Client/daemon terms', () {
      final mixed = RegExp(r'\b(?:Client|client|daemon|Daemon)\b');
      for (final language in const [
        AppLanguage.simplifiedChinese,
        AppLanguage.traditionalChinese,
      ]) {
        final table = AppStrings.localeTables[language]!;
        for (final entry in table.entries) {
          final withoutExecutable = entry.value
              .replaceAll('p2wlan-daemon.exe', '')
              .replaceAll('p2wlan-daemon', '');
          expect(
            mixed.hasMatch(withoutExecutable),
            isFalse,
            reason: '${language.code}:${entry.key} => ${entry.value}',
          );
        }
      }
    });

    test('diagnostics scope caption describes scope, not active checking', () {
      final en = AppStrings.fromCode('en');
      final zh = AppStrings.fromCode('zh-Hans');
      expect(
        en.diagnosticsScopeDefaultLocal,
        'Scope: default local connection',
      );
      expect(
        en.diagnosticsScopeDefaultLocal.toLowerCase(),
        isNot(contains('checking')),
      );
      expect(en.rechecking, 'Checking…');
      expect(en.overviewUnavailableTitle, 'Diagnostics unavailable');
      expect(zh.diagnosticsScopeDefaultLocal, '检查范围：本机默认连接');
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

    test('runtime message tables reference valid AppStrings keys', () {
      final enTable = AppStrings.localeTables[AppLanguage.english]!;
      for (final key in exactRuntimeMessageKeys.values) {
        expect(enTable.containsKey(key), isTrue, reason: 'Missing key: $key');
      }
      for (final key in startupCodeMessageKeys.values) {
        expect(
          enTable.containsKey(key),
          isTrue,
          reason: 'Missing code key: $key',
        );
      }
    });

    test('Windows PID identity, Control TLS timeout, and UAC failures stay distinct', () {
      final en = AppStrings.fromCode('en');
      final zh = AppStrings.fromCode('zh-Hans');
      const failed = DaemonCommandResult(ok: false, message: '');
      final enPid = daemonStartupFailurePresentation(
        en,
        failed,
        failureCode: DaemonStartupFailureCode.pidMarkerFailed,
      );
      final zhPid = daemonStartupFailurePresentation(
        zh,
        failed,
        failureCode: DaemonStartupFailureCode.pidMarkerFailed,
      );
      final enTimeout = daemonStartupFailurePresentation(
        en,
        failed,
        failureCode: DaemonStartupFailureCode.startupTimeout,
      );
      final zhTimeout = daemonStartupFailurePresentation(
        zh,
        failed,
        failureCode: DaemonStartupFailureCode.startupTimeout,
      );
      expect(enPid.toLowerCase(), contains('process identity'));
      expect(zhPid, contains('进程身份'));
      expect(enPid.toLowerCase(), isNot(contains('certificate')));
      expect(zhPid, isNot(contains('证书')));
      expect(enTimeout, contains('Control HTTPS/WSS'));
      expect(zhTimeout, contains('Control HTTPS/WSS'));
      expect(enTimeout, contains('CA'));
      expect(zhTimeout, contains('CA'));
      expect(enTimeout.toLowerCase(), isNot(contains('process identity')));
      expect(zhTimeout, isNot(contains('进程身份')));
      expect(en.windowsUacCancelled.toLowerCase(), contains('authorization'));
      expect(zh.windowsUacCancelled, contains('管理员授权'));
    });

    test('runtime and startup errors localize cleanly without leaking CJK in en', () {
      final en = AppStrings.fromCode('en');
      final zh = AppStrings.fromCode('zh-Hans');
      final cjk = RegExp(r'[\u4e00-\u9fff]');

      const samples = [
        'ControlApiException: 无法连接控制服务器：https://control.example.com。请确认服务端已启动。',
        'ControlApiException: 控制服务器 TLS 握手失败：https://control.example.com',
        'ControlApiException: 日志文件过大，请缩短本次启动时间后再试',
        'ControlApiException: 本次最多可上传 8 个房间实例的日志',
        'SecureTokenStorageException: 无法限制本地凭据目录权限，未能保存 P2WLAN 登录凭据。',
        'FormatException: 管理员密码不能为空。',
        '[WINTUN_DLL_MISSING] 找不到 wintun.dll 请查看日志：/tmp/p2wlan.log',
        '[CLIENT_DAEMON_BUILD_MISMATCH] Flutter client 与 daemon build identity 不一致（tag mismatch），已阻止 TUN 启动。',
        '检测到旧 p2wlan-daemon，但启动新实例前无法停止它：已取消管理员授权，p2wlan-daemon 未启动。',
        'pkexec 启动失败（exitCode=126）。',
        'Android VPN 启动失败：Android VPN 服务拒绝启动请求。',
        'Harmony VPN 启动失败（101）。',
        'Failed to save local settings: disk full',
      ];

      for (final sample in samples) {
        final renderedEn = en.localizeRuntimeError(sample);
        expect(renderedEn.trim(), isNotEmpty);
        expect(
          cjk.hasMatch(renderedEn),
          isFalse,
          reason: 'CJK leaked for: $sample -> $renderedEn',
        );
        expect(zh.localizeRuntimeError(sample).trim(), isNotEmpty);
      }

      for (final code in DaemonStartupFailureCode.values) {
        final msgEn = daemonStartupFailurePresentation(
          en,
          DaemonCommandResult(ok: false, message: '', failureCode: code),
        );
        expect(msgEn.trim(), isNotEmpty);
        expect(
          cjk.hasMatch(msgEn),
          isFalse,
          reason: 'CJK in startup code $code',
        );
      }

      final roomEn = RoomStrings.fromCode('en');
      for (final msg in const [
        '当前平台无法检查本机路由冲突',
        '无法读取本机 IPv4 路由，未启动房间',
        '无法确认本机路由无冲突，未启动房间',
      ]) {
        final localized = roomEn.runtimeText(msg);
        expect(
          cjk.hasMatch(localized),
          isFalse,
          reason: 'Room CJK leaked: $msg',
        );
        expect(localized, isNot(roomEn.text('房间操作失败，请刷新后确认状态')));
      }
    });
  });
}
