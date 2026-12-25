import { useQuery } from '@tanstack/react-query'
import { type ColumnDef } from '@tanstack/react-table'
import { Search } from 'lucide-react'
import { useMemo } from 'react'
import { Link, useLocation } from 'react-router-dom'
import { SnapshotExport } from '../../SnapshotExport'
import { adminApi } from '../../api'
import { PageHeader } from '../../components/ui/console'
import { getLocale, tr } from '../../i18n'
import { accountReturnState, useCursorPage, usePageState } from '../../pageState'
import { useAutoRefresh } from '../../refresh'
import { AccountMark, CursorPagination, DataTable, Panel, ResourceEmptyState, formatAgo, formatDate, useDebouncedValue } from '../../shared/console'
import type { AdminAccount } from '../../types'
import { ResourceListFallback, ResourceListStatus, resourceListPhase, resourceListRefresh, useResourcePageReset } from '../resources/ResourceListState'
import { RegistrationReview } from './RegistrationReview'
import { accountStatusClass, accountStatusLabel } from './accountStatus'
const PAGE_SIZE = 25

export function AccountsPage() {
  const refreshInterval = useAutoRefresh()
  const location = useLocation()
  const { params, update } = usePageState()
  const paging = useCursorPage()
  const query = params.get('q') || ''
  const debounced = useDebouncedValue(query)
  const queryKey = ['accounts', 'cursor', debounced, paging.cursor]
  const result = useQuery({
    queryKey,
    queryFn: ({ signal }) => adminApi.accountsSnapshot(debounced, paging.cursor, PAGE_SIZE, signal),
    ...resourceListRefresh(refreshInterval),
    enabled: debounced === query,
  })

  const columns = useMemo<ColumnDef<AdminAccount, unknown>[]>(() => [
    { id: 'account', header: '账号', cell: ({ row }) => <div className="identity-cell resource-account-identity"><AccountMark account={row.original} /><div><Link className="identity-link resource-name" title={row.original.username} to={`/accounts/${encodeURIComponent(row.original.id)}`} state={accountReturnState(location)}>{row.original.username}</Link><span className="resource-secondary" title={row.original.email}>{row.original.email}</span></div></div> },
    { id: 'status', header: '账号状态', cell: ({ row }) => <span className={`account-status-badge ${accountStatusClass(row.original.status)}`}>{accountStatusLabel(row.original.status)}</span> },
    { id: 'devices', header: '设备', cell: ({ row }) => <div className="resource-device-count"><span><strong>{row.original.online_devices}</strong><span> / {row.original.device_count}</span></span><small>{tr('在线 / 总数')}</small></div> },
    { accessorKey: 'network_count', header: '网络' },
    { accessorKey: 'room_count', header: '房间' },
    { id: 'last_seen', header: '最近活动', cell: ({ row }) => formatAgo(row.original.last_seen) },
    { id: 'created_at', header: '注册时间', cell: ({ row }) => formatDate(row.original.created_at) },
  ], [location])

  const hasFilters = Boolean(query.trim())
  const clearFilters = () => update({ q: '', cursor: '', page: '' })
  const resetPage = useResourcePageReset(queryKey, () => update({ cursor: '', page: '' }, true))
  const phase = resourceListPhase(result, debounced !== query)
  const resultCount = phase === 'ready' && result.data ? new Intl.NumberFormat(getLocale()).format(result.data.total) : null

  return <div className="page-stack resource-page">
    <PageHeader title={tr('所有账号')} description={tr('查看账号的设备、网络和最近活动。')} />
    <RegistrationReview />
    <Panel className="resource-results-panel resource-accounts-panel">
      <div className="resource-list-toolbar" role="search" aria-label={tr('账号筛选')}>
        <div className="resource-toolbar-fields">
          <label className="search-field"><Search size={16} aria-hidden /><input value={query} onChange={(event) => update({ q: event.target.value, cursor: '', page: '' }, true)} placeholder={tr('搜索用户名或邮箱')} aria-label={tr('搜索用户名或邮箱')} /></label>
          {hasFilters && <button type="button" className="button secondary resource-filter-clear" onClick={clearFilters}>{tr('清除筛选')}</button>}
        </div>
      </div>
      <div className="resource-list-meta">
        {resultCount !== null && <span className="resource-result-count"><strong>{resultCount}</strong>{tr('条记录')}</span>}
        <ResourceListStatus query={result} phase={phase} />
        {result.data && result.data.items.length > 0 && phase === 'ready' && <SnapshotExport items={result.data.items} filename="accounts" total={result.data.total} scope={{ q: query, cursor: paging.cursor }} />}
      </div>
      {phase === 'ready' && result.data ? <>
        {result.data.items.length ? <DataTable<AdminAccount> columns={columns} data={result.data.items} /> : <ResourceEmptyState
          message={paging.cursor ? '当前页没有记录' : hasFilters ? '没有符合条件的账号' : '暂无账号'}
          description={paging.cursor ? '返回首页，重新读取列表。' : hasFilters ? '换个关键词，或清除筛选。' : '用户注册后，账号会显示在这里。'}
          onReset={paging.cursor ? resetPage : undefined}
          onClear={hasFilters ? clearFilters : undefined}
          action={{ to: '/system', label: '查看运行状态' }}
        />}
        {result.data.total > 0 && <CursorPagination
          total={result.data.total}
          pageIndex={paging.pageIndex}
          canPrev={paging.canPrev}
          previousIsFirst={paging.previousIsFirst}
          itemCount={result.data.items.length}
          limit={PAGE_SIZE}
          canNext={Boolean(result.data.next_cursor)}
          onPrev={paging.prev}
          onNext={() => paging.next(result.data?.next_cursor || '')}
        />}
      </> : <ResourceListFallback query={result} phase={phase} resetPage={resetPage} missingMessage="控制面未返回账号列表。" />}
    </Panel>
  </div>
}
