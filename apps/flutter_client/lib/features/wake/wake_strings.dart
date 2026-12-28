import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../core/api/wake_api.dart';
import '../../core/models/diagnostics_models.dart';
import 'l10n/wake_en.dart';
import 'l10n/wake_ja.dart';
import 'l10n/wake_ko.dart';
import 'l10n/wake_zh_hans.dart';
import 'l10n/wake_zh_hant.dart';

class WakeStrings {
  const WakeStrings(bool zh)
    : appLanguage = zh ? AppLanguage.simplifiedChinese : AppLanguage.english;

  const WakeStrings.forLanguage(this.appLanguage);

  factory WakeStrings.fromCode(String? code) =>
      WakeStrings.forLanguage(AppLanguage.fromCode(code));

  final AppLanguage appLanguage;

  bool get zh =>
      appLanguage == AppLanguage.simplifiedChinese ||
      appLanguage == AppLanguage.traditionalChinese;

  @visibleForTesting
  static const Map<AppLanguage, Map<String, String>> localeTables = {
    AppLanguage.english: wakeStringsEn,
    AppLanguage.simplifiedChinese: wakeStringsZhHans,
    AppLanguage.traditionalChinese: wakeStringsZhHant,
    AppLanguage.japanese: wakeStringsJa,
    AppLanguage.korean: wakeStringsKo,
  };

  Map<String, String> get _table => switch (appLanguage) {
    AppLanguage.english => wakeStringsEn,
    AppLanguage.simplifiedChinese => wakeStringsZhHans,
    AppLanguage.traditionalChinese => wakeStringsZhHant,
    AppLanguage.japanese => wakeStringsJa,
    AppLanguage.korean => wakeStringsKo,
  };

  String _t(String key) => _table[key] ?? wakeStringsEn[key] ?? key;

  String _f(String key, [List<Object?> args = const []]) {
    final template = _t(key);
    return template.replaceAllMapped(RegExp(r'\{(\d+)\}'), (match) {
      final index = int.parse(match[1]!);
      return index < args.length ? '${args[index] ?? ''}' : match[0]!;
    });
  }

  String get title => _t('title');
  String get catalogAction => _t('catalogAction');
  String get close => _t('close');
  String get description => _t('description');
  String get targetDevice => _t('targetDevice');
  String get wakeAgentLabel => _t('wakeAgentLabel');
  String get agentOnline => _t('agentOnline');
  String get note => _t('note');
  String get cancel => _t('cancel');
  String get refresh => _t('refresh');
  String get confirm => _t('confirm');
  String get chooseAndWake => _t('chooseAndWake');
  String get chooseAgent => _t('chooseAgent');
  String get sameLan => _t('sameLan');
  String assignedAgent(String name) => _f('assignedAgent', [name]);
  String get existingJob => _t('existingJob');
  String get loading => _t('loading');
  String get submitting => _t('submitting');
  String get waitingOnline => _t('waitingOnline');
  String get timedOut => _t('timedOut');
  String get manualTimedOut => _t('manualTimedOut');
  String get manualSent => _t('manualSent');
  String get manualTargets => _t('manualTargets');
  String get devices => _t('devices');
  String get noDevices => _t('noDevices');
  String get noTargets => _t('noTargets');
  String get add => _t('add');
  String get actionsLabel => _t('actionsLabel');
  String get edit => _t('edit');
  String get remove => _t('remove');
  String get save => _t('save');
  String get name => _t('name');
  String get mac => _t('mac');
  String get keepMac => _t('keepMac');
  String get invalidName => _t('invalidName');
  String get invalidMac => _t('invalidMac');
  String get enableTarget => _t('enableTarget');
  String get disabled => _t('disabled');
  String get powerUnknownHint => _t('powerUnknownHint');
  String removeNamed(String name) => _f('removeNamed', [name]);

  String availability(WakeAvailability value) => switch (value) {
    WakeAvailability.online => _t('availOnline'),
    WakeAvailability.ready => _t('availReady'),
    WakeAvailability.missingMac => _t('availMissingMac'),
    WakeAvailability.missingAgent => _t('availMissingAgent'),
  };

  String job(WakeJob value, {required bool manual}) => switch (value.state) {
    WakeJobState.queued => _t('jobQueued'),
    WakeJobState.claimed => _t('jobClaimed'),
    WakeJobState.sent => manual ? manualSent : waitingOnline,
    WakeJobState.expired => error('expired'),
    WakeJobState.failed => error(value.reason),
  };

  String error(String code) => switch (code) {
    'auth_expired' || 'wake_device_credential_required' => _t('errAuthExpired'),
    'https_required' => _t('errHttpsRequired'),
    'unsupported' => _t('errUnsupported'),
    'wake_forbidden' => _t('errPermissionDenied'),
    'wake_not_found' || 'target_blocked' => _t('errNotFoundOrBlocked'),
    'wake_agent_unavailable' => _t('errAgentUnavailable'),
    'agent_offline' ||
    'no_agent' => availability(WakeAvailability.missingAgent),
    'wake_agent_ambiguous' => chooseAgent,
    'already_online' => availability(WakeAvailability.online),
    'target_no_mac' => availability(WakeAvailability.missingMac),
    'wake_rate_limited' ||
    'rate_limited' ||
    'wake_queue_full' => _t('errRateLimited'),
    'expired' => _t('errExpired'),
    'send_failed' ||
    'no_lan_interface' ||
    'unsupported_platform' => _t('errSendFailed'),
    'unreachable' => _t('errUnreachable'),
    'context_changed' => _t('errContextChanged'),
    _ => _t('errFallback'),
  };
}
