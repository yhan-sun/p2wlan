import { useQuery } from '@tanstack/react-query'
import { adminApi } from '../../api'
import { PageHeader, Panel } from '../../components/ui/console'
import { ErrorBlock, PendingBlock, formatDate } from '../../shared/console'
import { useAutoRefresh } from '../../refresh'
import { tr } from '../../i18n'

function actionLabel(action: string): string {
  switch (action) {
    case 'account.disable': return tr('禁用账号')
    case 'account.restore': return tr('恢复账号')
    case 'account.ban': return tr('封禁账号')
    case 'registration.approved': return tr('批准注册')
    case 'registration.rejected': return tr('拒绝注册')
    default: return action
  }
}

function resultLabel(result: string): string {
  switch (result) {
    case 'active': return tr('正常')
    case 'disabled': return tr('已禁用')
    case 'banned': return tr('已封禁')
    case 'approved': return tr('已批准')
    case 'rejected': return tr('已拒绝')
    default: return result
  }
}

export function AuditLogPage() {
  const refreshInterval = useAutoRefresh()
  const result = useQuery({
    queryKey: ['admin-audit'],
    queryFn: ({ signal }) => adminApi.auditEvents(100, signal),
    refetchInterval: refreshInterval,
  })
  const events = result.data?.events
  return <div className="page-stack resource-page">
    <PageHeader title={tr('管理员操作日志')} description={tr('只读查看管理员写操作审计记录；不包含邮箱、密码、审批码、凭据或 Relay Ticket。')} />
    <Panel className="registration-review audit-log-panel">
      {result.isPending ? <PendingBlock queries={[result]} label={tr('正在读取管理员操作日志…')} /> : result.isError ? <ErrorBlock error={result.error} onRetry={() => { void result.refetch() }} /> : events && events.length === 0 ? <p>{tr('暂无管理员操作记录')}</p> : <ul className="registration-list">
        {(events || []).map((event) => <li key={event.seq}>
          <strong>{actionLabel(event.action)}</strong>
          <small>{formatDate(event.created_at)} · {tr('执行者')}: {event.actor} · {tr('结果')}: {resultLabel(event.result)}</small>
          <div className="registration-id"><span>{tr('目标 ID')}:</span><code>{event.target_id}</code></div>
        </li>)}
      </ul>}
    </Panel>
  </div>
}
