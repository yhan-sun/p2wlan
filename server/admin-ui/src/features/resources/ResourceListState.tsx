import { useQueryClient, type QueryKey } from '@tanstack/react-query'
import { CircleAlert } from 'lucide-react'
import { ApiError } from '../../api'
import { tr } from '../../i18n'
import { QueryStatus } from '../../refresh'
import { ErrorBlock, LoadingBlock, PendingBlock } from '../../shared/console'

type ResourceQuery = {
  data?: unknown
  dataUpdatedAt: number
  fetchStatus: string
  isPending: boolean
  error: unknown
  refetch: () => unknown
}

function isRejected(error: unknown): error is ApiError {
  return error instanceof ApiError && error.status === 400
}

export function resourceListRefresh(interval: number | false) {
  return {
    retry: (failures: number, error: unknown) => failures < 1 && !isRejected(error),
    refetchInterval: ({ state }: { state: { error: unknown } }) => isRejected(state.error) ? false : interval,
    refetchOnReconnect: ({ state }: { state: { error: unknown } }) => !isRejected(state.error),
  }
}

export function useResourcePageReset(queryKey: QueryKey, goToFirstPage: () => void) {
  const client = useQueryClient()
  return () => {
    // The first page may still be fresh in the client cache but point to the
    // same rejected cursor. Only discard the inactive first page for this scope.
    client.removeQueries({ queryKey: [...queryKey.slice(0, -1), ''], exact: true, type: 'inactive' })
    goToFirstPage()
  }
}

export function resourceListPhase(query: ResourceQuery, editing: boolean): 'editing' | 'pending' | 'cursor' | 'error' | 'ready' {
  if (editing) return 'editing'
  if (query.isPending || (!query.data && query.fetchStatus !== 'idle')) return 'pending'
  if (isRejected(query.error) && query.error.code === 'invalid_cursor') return 'cursor'
  if (isRejected(query.error) || !query.data) return 'error'
  return 'ready'
}

export function ResourceListStatus({ query, phase }: { query: ResourceQuery; phase: ReturnType<typeof resourceListPhase> }) {
  // Before the first result, the body owns feedback and the sole retry action.
  // During debounce, refetch() would bypass enabled=false and fetch the old search.
  return phase === 'ready' ? <QueryStatus queries={[query]} /> : null
}

export function ResourceListFallback({ query, phase, resetPage, missingMessage }: {
  query: ResourceQuery; phase: ReturnType<typeof resourceListPhase>; resetPage: () => void; missingMessage: string
}) {
  if (phase === 'editing') return <LoadingBlock label="正在应用筛选…" />
  if (phase === 'pending') return <PendingBlock queries={[query]} />
  return <div className="resource-list-feedback">
    {phase === 'cursor' ? <div className="error-block resource-cursor-notice" role="alert">
      <CircleAlert size={18} aria-hidden />
      <div><strong>{tr('分页已失效')}</strong><span>{tr('请从第一页重新加载，当前筛选会保留。')}</span></div>
      <button type="button" className="button secondary compact" onClick={resetPage}>{tr('重新从首页加载')}</button>
    </div> : <ErrorBlock error={query.error || new Error(missingMessage)} onRetry={!isRejected(query.error) && query.fetchStatus === 'idle' ? () => { void query.refetch() } : undefined} />}
  </div>
}
