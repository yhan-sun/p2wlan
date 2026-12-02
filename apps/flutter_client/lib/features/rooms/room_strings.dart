import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../app/app_strings.dart';
import '../../core/models/diagnostics_models.dart';
import '../../core/rooms/room_api.dart';
import '../../core/rooms/room_connectivity.dart';
import 'l10n/room_en.dart';
import 'l10n/room_ja.dart';
import 'l10n/room_ko.dart';
import 'l10n/room_zh_hant.dart';

/// Copy for room UI. Domain models and runtime ownership remain language-neutral.
class RoomStrings {
  const RoomStrings([bool isZh = true])
    : appLanguage = isZh ? AppLanguage.simplifiedChinese : AppLanguage.english;

  const RoomStrings.forLanguage(this.appLanguage);

  factory RoomStrings.fromCode(String? code) =>
      RoomStrings.forLanguage(AppLanguage.fromCode(code));

  final AppLanguage appLanguage;

  bool get isZh =>
      appLanguage == AppLanguage.simplifiedChinese ||
      appLanguage == AppLanguage.traditionalChinese;

  @visibleForTesting
  static const Map<AppLanguage, Map<String, String>> localeTables = {
    AppLanguage.english: roomStringsEn,
    AppLanguage.traditionalChinese: roomStringsZhHant,
    AppLanguage.japanese: roomStringsJa,
    AppLanguage.korean: roomStringsKo,
  };

  Map<String, String>? get _table => switch (appLanguage) {
    AppLanguage.simplifiedChinese => null,
    AppLanguage.traditionalChinese => roomStringsZhHant,
    AppLanguage.english => roomStringsEn,
    AppLanguage.japanese => roomStringsJa,
    AppLanguage.korean => roomStringsKo,
  };

  String _lookup(String source) {
    final table = _table;
    if (table == null) return source;
    return table[source] ?? roomStringsEn[source] ?? source;
  }

  String text(String source, [List<Object?> values = const []]) {
    final template = _lookup(source);
    return template.replaceAllMapped(RegExp(r'\{(\d+)\}'), (match) {
      final index = int.parse(match[1]!);
      return index < values.length ? '${values[index] ?? ''}' : match[0]!;
    });
  }

  /// Known runtime messages are presentation only; they never drive behavior.
  String runtimeText(String message) {
    if (appLanguage == AppLanguage.simplifiedChinese) return message;
    final table = _table!;
    final direct = table[message];
    if (direct != null) return direct;
    final limit = RegExp(r'^已达到并行房间上限 (\d+)$').firstMatch(message);
    if (limit != null) return text('已达到并行房间上限 {0}', [limit[1]]);
    final prevExit = RegExp(r'^此房间的旧连接未能退出：(.+)$').firstMatch(message);
    if (prevExit != null) {
      return text('此房间的旧连接未能退出：{0}', [runtimeText(prevExit[1]!)]);
    }
    final overlap = RegExp(
      r'^房间网段 (\S+) 与(.+?)的 (\S+) 重叠。房间已加入，但尚未连接；请先断开使用该网段的其他 VPN，或检查旧连接是否已退出。不会自动删除现有路由。$',
    ).firstMatch(message);
    if (overlap != null) {
      final rawIface = overlap[2]!;
      final ifaceLabel = rawIface == '未标明接口的路由'
          ? text('未标明接口的路由')
          : rawIface.startsWith('接口 ')
          ? text('接口 {0}', [rawIface.substring('接口 '.length)])
          : rawIface;
      return text(
        '房间网段 {0} 与{1}的 {2} 重叠。房间已加入，但尚未连接；请先断开使用该网段的其他 VPN，或检查旧连接是否已退出。不会自动删除现有路由。',
        [overlap[1], ifaceLabel, overlap[3]],
      );
    }
    if (message.endsWith('；无法保存本地自动连接设置')) {
      final reason = message.substring(
        0,
        message.length - '；无法保存本地自动连接设置'.length,
      );
      return '${runtimeText(reason)}; ${AppStrings(appLanguage).failedToSaveLocalSettings}';
    }
    if (message.endsWith('；停止失败，运行时仍被保留，请重试断开')) {
      final reason = message.substring(
        0,
        message.length - '；停止失败，运行时仍被保留，请重试断开'.length,
      );
      return '${runtimeText(reason)}; ${text('停止失败，运行时仍被保留，请重试断开')}';
    }
    final enFallback = roomStringsEn[message];
    if (enFallback != null) return enFallback;
    if (RegExp(r'[\u4e00-\u9fff]').hasMatch(message)) {
      return text('房间操作失败，请刷新后确认状态');
    }
    return message;
  }

  String error(Object error) {
    if (error is! RoomException) return text('操作未完成，请检查连接后重试');
    // Use the stable server reason before legacy localized messages.
    final source = switch (error.code) {
      'auth_expired' => '登录状态已失效，请重新登录',
      'room_device_blocked' => '此设备已被禁止连接该房间，请解除限制后重试',
      'room_device_pending' => '此设备正在等待房主审批，请批准后在本机重新连接',
      'room_device_paused' => '此设备已被远程断开，请在本机手动连接',
      'room_exists' => '每个账号最多创建一个房间',
      'room_join' => '无法加入：房间号、密码或邀请无效，房间已锁定，或账号已被封禁',
      'room_access' => '无权操作该房间，或你已不再是成员',
      'room_invalid' => '输入无效，请检查名称、密码、IP 或邀请设置',
      'room_ip_conflict' => '该 IP 无法分配，请检查网段或选择未占用的地址',
      'room_device_state_conflict' => '此设备状态已变化，申请可能已被处理，请查看最新状态',
      'room_invite_limit' => '有效邀请已达上限，请先撤销不再使用的邀请',
      'room_conflict' => '操作与当前房间状态冲突，请刷新后重试',
      'room_exhausted' => '服务器没有可用子网或房间 IP，请联系管理员',
      'room_rate_limit' => '加入尝试过于频繁，请一分钟后重试',
      _ => error.message,
    };
    return runtimeText(source);
  }

  String connectivityLabel(RoomConnectivitySummary summary) =>
      runtimeText(summary.label);
  String connectivityDetails(RoomConnectivitySummary summary) =>
      text('在线 {0} · 链路已建立 {1} · 直连 {2} / 中继 {3} / 待建链 {4}', [
        summary.online,
        summary.established,
        summary.direct,
        summary.relay,
        summary.pending,
      ]);
}
