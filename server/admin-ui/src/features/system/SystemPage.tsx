import { useQuery } from '@tanstack/react-query'
import { CircleAlert, Server } from 'lucide-react'
import { adminApi } from '../../api'
import { PageHeader } from '../../components/ui/console'
import { getLocale, tr } from '../../i18n'
import { QueryStatus, useAutoRefresh } from '../../refresh'
import { ErrorBlock, Panel, PendingBlock, formatDate, formatDuration } from '../../shared/console'

type ReadState = { data?: unknown; dataUpdatedAt: number; isPending: boolean; fetchStatus: string; error: unknown; refetch: () => unknown }

function SystemReadState({ query, label }: { query: ReadState; label: string }) {
  if (query.data) return <QueryStatus queries={[query]} label={label} />
  if (query.isPending || query.fetchStatus !== 'idle') return <PendingBlock queries={[query]} />
  return <ErrorBlock error={query.error ?? new Error('控制面未返回完整的运行状态快照。')} onRetry={() => { void query.refetch() }} />
}

export function SystemPage() {
  const refreshInterval = useAutoRefresh()
  const runtime = useQuery({ queryKey: ['runtime'], queryFn: ({ signal }) => adminApi.runtime(signal), refetchInterval: refreshInterval })
  const overview = useQuery({ queryKey: ['overview'], queryFn: ({ signal }) => adminApi.overview(signal), refetchInterval: refreshInterval })
  const formatCount = (value: number) => Number.isFinite(value) ? new Intl.NumberFormat(getLocale()).format(value) : '—'
  return <div className="page-stack system-page">
    <PageHeader title={tr('运行状态')} description={tr('分别查看控制面进程和数据库统计。')} />
    <section className="system-grid">
      <Panel className="system-process" title={tr('进程')} subtitle={tr('构建与启动信息')}>
        <div className="system-read-state"><SystemReadState query={runtime} label="进程" /></div>
        {runtime.data && <>
          <div className="system-hero"><div className="system-hero-icon"><Server size={26} aria-hidden /></div><div><span>{tr('UPTIME')}</span><strong>{formatDuration(runtime.data.uptime_seconds)}</strong></div></div>
          <dl className="detail-list">
            <div><dt>{tr('构建版本')}</dt><dd>{runtime.data.build_version || '—'}</dd></div>
            <div><dt>{tr('源码提交')}</dt><dd className="mono">{runtime.data.build_commit || '—'}</dd></div>
            <div><dt>{tr('启动时间')}</dt><dd>{formatDate(runtime.data.started_at)}</dd></div>
            <div><dt>{tr('管理权限')}</dt><dd>{tr('read-only')}</dd></div>
          </dl>
        </>}
      </Panel>
      <Panel className="system-counters" title={tr('控制面状态')} subtitle={tr('不是业务数据面吞吐')}>
        <div className="system-read-state"><SystemReadState query={overview} label="控制面状态" /></div>
        {overview.data && <div className="system-metrics">
          <div><span>{tr('待处理信令')}</span><strong>{formatCount(overview.data.pending_signals)}</strong></div>
          <div><span>{tr('活动隧道')}</span><strong>{formatCount(overview.data.active_tunnels)}</strong></div>
          <div><span>{tr('在线设备')}</span><strong>{formatCount(overview.data.online_devices)}</strong></div>
          <div><span>{tr('账号')}</span><strong>{formatCount(overview.data.users)}</strong></div>
        </div>}
      </Panel>
    </section>
    <div className="truth-notice system-notice">
      <CircleAlert size={15} aria-hidden />
      <span>{tr('控制面正常、设备在线和 Relay RTT 都不能单独证明真实 TUN 或应用流量已端到端可达。主机级部署问题请使用 p2wlan-server doctor 分层检查。')}</span>
    </div>
  </div>
}
