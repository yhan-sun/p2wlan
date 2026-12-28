import '../../app/app_strings.dart';
import '../../core/models/diagnostics_models.dart';

/// C-group First-design copy. Kept inside C-owned features so the first design
/// can use exact user-facing wording without changing shared localization
/// ownership. Every string has the same five supported languages as AppStrings.
String firstCopy(AppStrings strings, String key, [Object? arg, Object? arg2]) {
  final table = _copy[key];
  final entry =
      table?[strings.appLanguage] ?? table?[AppLanguage.simplifiedChinese];
  final raw = entry ?? key;
  return raw
      .replaceAll('{0}', '${arg ?? ''}')
      .replaceAll('{1}', '${arg2 ?? ''}');
}

const Map<String, Map<AppLanguage, String>> _copy = {
  'connected': {
    AppLanguage.simplifiedChinese: '本机已连接',
    AppLanguage.traditionalChinese: '本機已連線',
    AppLanguage.japanese: '接続済み',
    AppLanguage.korean: '연결됨',
    AppLanguage.english: 'Connected',
  },
  'pathsConfirmed': {
    AppLanguage.simplifiedChinese: '{0} 条路径已确认',
    AppLanguage.traditionalChinese: '{0} 條路徑已確認',
    AppLanguage.japanese: '確認済みパス {0} 件',
    AppLanguage.korean: '확인된 경로 {0}개',
    AppLanguage.english: '{0} paths confirmed',
  },
  'emptyDevicesBody': {
    AppLanguage.simplifiedChinese: '设备上线后，可在这里查看连接方式和延迟。',
    AppLanguage.traditionalChinese: '裝置上線後，可在此查看連線方式與延遲。',
    AppLanguage.japanese: 'デバイスがオンラインになると、ここで接続方式と遅延を確認できます。',
    AppLanguage.korean: '기기가 온라인되면 여기에서 연결 방식과 지연을 확인할 수 있습니다.',
    AppLanguage.english:
        'Online devices appear here with their connection path and latency.',
  },
  'awaitingSamples': {
    AppLanguage.simplifiedChinese: '等待速率样本',
    AppLanguage.traditionalChinese: '等待速率樣本',
    AppLanguage.japanese: '速度サンプルを待機中',
    AppLanguage.korean: '속도 샘플 대기 중',
    AppLanguage.english: 'Awaiting rate samples',
  },
  'currentSession': {
    AppLanguage.simplifiedChinese: '本次会话',
    AppLanguage.traditionalChinese: '本次工作階段',
    AppLanguage.japanese: '現在のセッション',
    AppLanguage.korean: '현재 세션',
    AppLanguage.english: 'Current session',
  },
  'realtimeRate': {
    AppLanguage.simplifiedChinese: '实时速率',
    AppLanguage.traditionalChinese: '即時速率',
    AppLanguage.japanese: 'リアルタイム速度',
    AppLanguage.korean: '실시간 속도',
    AppLanguage.english: 'Live rate',
  },
  'total': {
    AppLanguage.simplifiedChinese: '总计',
    AppLanguage.traditionalChinese: '總計',
    AppLanguage.japanese: '合計',
    AppLanguage.korean: '합계',
    AppLanguage.english: 'Total',
  },
  'backHome': {
    AppLanguage.simplifiedChinese: '返回首页',
    AppLanguage.traditionalChinese: '返回首頁',
    AppLanguage.japanese: 'ホームへ戻る',
    AppLanguage.korean: '홈으로',
    AppLanguage.english: 'Back to Home',
  },
  'localNetworkStopped': {
    AppLanguage.simplifiedChinese: '本机网络已停止',
    AppLanguage.traditionalChinese: '本機網路已停止',
    AppLanguage.japanese: 'ローカルネットワークは停止中',
    AppLanguage.korean: '로컬 네트워크 중지됨',
    AppLanguage.english: 'Local network stopped',
  },
  'startMainNetwork': {
    AppLanguage.simplifiedChinese: '启动主网络',
    AppLanguage.traditionalChinese: '啟動主網路',
    AppLanguage.japanese: 'メインネットワークを起動',
    AppLanguage.korean: '기본 네트워크 시작',
    AppLanguage.english: 'Start main network',
  },
  'stoppedDevicesTitle': {
    AppLanguage.simplifiedChinese: '启动主网络后查看设备',
    AppLanguage.traditionalChinese: '啟動主網路後檢視裝置',
    AppLanguage.japanese: 'メインネットワークを起動してデバイスを表示',
    AppLanguage.korean: '기본 네트워크를 시작하면 기기를 볼 수 있습니다',
    AppLanguage.english: 'Start the main network to view devices',
  },
  'stoppedDevicesBody': {
    AppLanguage.simplifiedChinese: '未连接时，无法获取当前设备状态与实时流量。',
    AppLanguage.traditionalChinese: '未連線時，無法取得目前裝置狀態與即時流量。',
    AppLanguage.japanese: '未接続のため、現在のデバイス状態とリアルタイム通信量は取得できません。',
    AppLanguage.korean: '연결되지 않은 동안에는 기기 상태와 실시간 트래픽을 가져올 수 없습니다.',
    AppLanguage.english:
        'While disconnected, device status and live traffic are unavailable.',
  },
  'healthyTitle': {
    AppLanguage.simplifiedChinese: '网络运行正常',
    AppLanguage.traditionalChinese: '網路運作正常',
    AppLanguage.japanese: 'ネットワークは正常です',
    AppLanguage.korean: '네트워크가 정상입니다',
    AppLanguage.english: 'Network is healthy',
  },
  'healthyDetail': {
    AppLanguage.simplifiedChinese: '本机已连接，{0} 台在线设备的路径均已确认。',
    AppLanguage.traditionalChinese: '本機已連線，{0} 台線上裝置的路徑均已確認。',
    AppLanguage.japanese: '接続済みです。オンラインの {0} 台すべてのパスを確認しました。',
    AppLanguage.korean: '연결되었습니다. 온라인 기기 {0}대의 경로가 모두 확인되었습니다.',
    AppLanguage.english: 'Connected. Paths confirmed for {0} online device(s).',
  },
  'controlDownTitle': {
    AppLanguage.simplifiedChinese: '无法连接控制服务器',
    AppLanguage.traditionalChinese: '無法連線控制伺服器',
    AppLanguage.japanese: '制御サーバーに接続できません',
    AppLanguage.korean: '제어 서버에 연결할 수 없습니다',
    AppLanguage.english: 'Cannot reach control server',
  },
  'controlDownDetail': {
    AppLanguage.simplifiedChinese: '设备目录可能已过期，请检查服务器地址和本机网络。',
    AppLanguage.traditionalChinese: '裝置目錄可能已過期，請檢查伺服器位址與本機網路。',
    AppLanguage.japanese: 'デバイス一覧が古い可能性があります。サーバーアドレスとローカルネットワークを確認してください。',
    AppLanguage.korean: '기기 목록이 오래되었을 수 있습니다. 서버 주소와 로컬 네트워크를 확인하세요.',
    AppLanguage.english: 'The device list may be stale. Check the server address and local network.',
  },
  'checkSettings': {
    AppLanguage.simplifiedChinese: '检查设置',
    AppLanguage.traditionalChinese: '檢查設定',
    AppLanguage.japanese: '設定を確認',
    AppLanguage.korean: '설정 확인',
    AppLanguage.english: 'Check settings',
  },
  'controlServerNormal': {
    AppLanguage.simplifiedChinese: '控制服务器正常',
    AppLanguage.traditionalChinese: '控制伺服器正常',
    AppLanguage.japanese: '制御サーバーは正常',
    AppLanguage.korean: '제어 서버 정상',
    AppLanguage.english: 'Control server normal',
  },
  'connectionChecks': {
    AppLanguage.simplifiedChinese: '连接检查',
    AppLanguage.traditionalChinese: '連線檢查',
    AppLanguage.japanese: '接続チェック',
    AppLanguage.korean: '연결 확인',
    AppLanguage.english: 'Connection checks',
  },
  'localNetworkService': {
    AppLanguage.simplifiedChinese: '本机网络服务',
    AppLanguage.traditionalChinese: '本機網路服務',
    AppLanguage.japanese: 'ローカルネットワークサービス',
    AppLanguage.korean: '로컬 네트워크 서비스',
    AppLanguage.english: 'Local network service',
  },
  'controlServer': {
    AppLanguage.simplifiedChinese: '控制服务器',
    AppLanguage.traditionalChinese: '控制伺服器',
    AppLanguage.japanese: '制御サーバー',
    AppLanguage.korean: '제어 서버',
    AppLanguage.english: 'Control server',
  },
  'ready': {
    AppLanguage.simplifiedChinese: '已就绪',
    AppLanguage.traditionalChinese: '已就緒',
    AppLanguage.japanese: '準備完了',
    AppLanguage.korean: '준비됨',
    AppLanguage.english: 'Ready',
  },
  'unreachable': {
    AppLanguage.simplifiedChinese: '不可达',
    AppLanguage.traditionalChinese: '無法連線',
    AppLanguage.japanese: '到達不能',
    AppLanguage.korean: '연결 불가',
    AppLanguage.english: 'Unreachable',
  },
  'waitingUpdate': {
    AppLanguage.simplifiedChinese: '等待更新',
    AppLanguage.traditionalChinese: '等待更新',
    AppLanguage.japanese: '更新待ち',
    AppLanguage.korean: '업데이트 대기',
    AppLanguage.english: 'Waiting for update',
  },
  'directPaths': {
    AppLanguage.simplifiedChinese: '{0} 条直连',
    AppLanguage.traditionalChinese: '{0} 條直連',
    AppLanguage.japanese: '直接 {0} 件',
    AppLanguage.korean: '직접 {0}개',
    AppLanguage.english: '{0} direct',
  },
  'relayPaths': {
    AppLanguage.simplifiedChinese: '{0} 条中继',
    AppLanguage.traditionalChinese: '{0} 條中繼',
    AppLanguage.japanese: 'リレー {0} 件',
    AppLanguage.korean: '릴레이 {0}개',
    AppLanguage.english: '{0} relay',
  },
  'moreInfo': {
    AppLanguage.simplifiedChinese: '更多信息',
    AppLanguage.traditionalChinese: '更多資訊',
    AppLanguage.japanese: '詳細情報',
    AppLanguage.korean: '추가 정보',
    AppLanguage.english: 'More information',
  },
  'recentLogs': {
    AppLanguage.simplifiedChinese: '最近日志',
    AppLanguage.traditionalChinese: '最近日誌',
    AppLanguage.japanese: '最近のログ',
    AppLanguage.korean: '최근 로그',
    AppLanguage.english: 'Recent logs',
  },
  'backTroubleshooting': {
    AppLanguage.simplifiedChinese: '返回故障排查',
    AppLanguage.traditionalChinese: '返回疑難排解',
    AppLanguage.japanese: 'トラブルシューティングへ戻る',
    AppLanguage.korean: '문제 해결로 돌아가기',
    AppLanguage.english: 'Back to Troubleshooting',
  },
  'personalNetwork': {
    AppLanguage.simplifiedChinese: '个人网络',
    AppLanguage.traditionalChinese: '個人網路',
    AppLanguage.japanese: '個人ネットワーク',
    AppLanguage.korean: '개인 네트워크',
    AppLanguage.english: 'Personal network',
  },
  'personalNetworkDetail': {
    AppLanguage.simplifiedChinese: '本机通过网关访问远端局域网。',
    AppLanguage.traditionalChinese: '本機透過閘道存取遠端區域網路。',
    AppLanguage.japanese: 'このデバイスはゲートウェイ経由でリモート LAN にアクセスします。',
    AppLanguage.korean: '이 기기는 게이트웨이를 통해 원격 LAN에 접속합니다.',
    AppLanguage.english:
        'This device reaches the remote LAN through the gateway.',
  },
  'remoteSubnet': {
    AppLanguage.simplifiedChinese: '远端网段',
    AppLanguage.traditionalChinese: '遠端網段',
    AppLanguage.japanese: 'リモートサブネット',
    AppLanguage.korean: '원격 서브넷',
    AppLanguage.english: 'Remote subnet',
  },
  'subnetPrefix': {
    AppLanguage.simplifiedChinese: '网段',
    AppLanguage.traditionalChinese: '網段',
    AppLanguage.japanese: 'サブネット',
    AppLanguage.korean: '서브넷',
    AppLanguage.english: 'Subnet',
  },
  'gateway': {
    AppLanguage.simplifiedChinese: '网关',
    AppLanguage.traditionalChinese: '閘道',
    AppLanguage.japanese: 'ゲートウェイ',
    AppLanguage.korean: '게이트웨이',
    AppLanguage.english: 'Gateway',
  },
  'routingAndLease': {
    AppLanguage.simplifiedChinese: '路由与租约',
    AppLanguage.traditionalChinese: '路由與租約',
    AppLanguage.japanese: 'ルートとリース',
    AppLanguage.korean: '경로 및 임대',
    AppLanguage.english: 'Route & lease',
  },
  'subnetDisclaimer': {
    AppLanguage.simplifiedChinese: '尚未验证端到端可达性。实际访问取决于网关、防火墙和目标服务。',
    AppLanguage.traditionalChinese: '尚未驗證端對端可達性。實際存取取決於閘道、防火牆與目標服務。',
    AppLanguage.japanese:
        'エンドツーエンドの到達性は未検証です。実際のアクセスはゲートウェイ、ファイアウォール、対象サービスに依存します。',
    AppLanguage.korean:
        '종단 간 연결은 아직 검증되지 않았습니다. 실제 접속은 게이트웨이, 방화벽 및 대상 서비스에 따라 달라집니다.',
    AppLanguage.english: 'End-to-end reachability is not verified. Actual access depends on the gateway, firewall, and target service.',
  },
};
