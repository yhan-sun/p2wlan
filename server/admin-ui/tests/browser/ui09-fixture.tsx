import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { createRoot } from 'react-dom/client'
import '../../src/styles/app.css'
import '../../src/features/accounts/registration-review.css'
import App from '../../src/App'
import { AdminRefreshProvider } from '../../src/refresh'
import { setAdminToken } from '../../src/api'
import { setLocale } from '../../src/i18n'

type DecisionMode = 'ok' | 'wrongCode' | 'expired' | 'serverError' | 'unauthorized'
type PendingApplication = { id: string; email: string; expires_at: number }
type ReviewDecision = { id: string; actor: string; result: 'approved' | 'rejected'; decided_at: number }

const accounts = [
  { id: 'acct-alice-1', username: 'alice', email: 'alice.one@example.test', device_count: 2, online_devices: 1, network_count: 1, room_count: 1, last_seen: 1700000000, created_at: 1690000000, status: 'active' },
  { id: 'acct-alice-2', username: 'alice', email: 'alice.two@example.test', device_count: 1, online_devices: 0, network_count: 2, room_count: 0, last_seen: 1700001000, created_at: 1690001000, status: 'disabled' },
  { id: 'acct-bob', username: 'bob', email: 'bob@example.test', device_count: 0, online_devices: 0, network_count: 0, room_count: 0, last_seen: 1700002000, created_at: 1690002000, status: 'banned' },
]

const state = {
  adminExpired: false,
  reviewerExpired: false,
  reviewerToken: 'reviewer-fixture-token',
  holdDecision: false,
  decisionMode: 'ok' as DecisionMode,
  queueMode: 'ok' as 'ok' | 'serverError' | 'unauthorized',
  holdQueue: false,
  pending: [
    { id: 'req-pending-1', email: 'applicant.one@example.test', expires_at: 1800000000 },
    { id: 'req-pending-2', email: 'applicant.two@example.test', expires_at: 1800003600 },
  ] as PendingApplication[],
  decisions: [
    { id: 'req-history-approved', actor: 'reviewer-history', result: 'approved', decided_at: 1700000100 },
    { id: 'req-history-rejected', actor: 'reviewer-history', result: 'rejected', decided_at: 1700000200 },
  ] as ReviewDecision[],
  audit: [
    { seq: 2, actor: 'operator-fixture', action: 'account.disable', target_id: 'acct-alice-2', result: 'disabled', created_at: 1700000300 },
    { seq: 1, actor: 'reviewer-history', action: 'registration.approved', target_id: 'req-history-approved', result: 'approved', created_at: 1700000100 },
  ],
  accountStatusMode: 'ok' as 'ok' | 'unauthorized' | 'conflict' | 'serverError',
}
const calls = {
  decisions: [] as Array<{ id: string; body: { decision?: string; code?: string } }>,
  accountQueries: [] as Array<{ q: string; cursor: string }>,
  accountStatuses: [] as Array<{ id: string; action: string; authorization: string }>,
  queueGets: 0,
  auditGets: 0,
}
const deferredResolvers: Array<(mode: DecisionMode) => void> = []
const queueResolvers: Array<(mode: 'ok' | 'serverError' | 'unauthorized') => void> = []

function json(value: unknown, status = 200): Response {
  return new Response(JSON.stringify(value), { status, headers: { 'content-type': 'application/json' } })
}

function queueResponse(mode: 'ok' | 'serverError' | 'unauthorized' = 'ok'): Response {
  if (mode === 'unauthorized') return json({ error: 'registration reviewer authentication required' }, 401)
  if (mode === 'serverError') return json({ error: 'queue https://secret.example.test token=super-secret' }, 500)
  return json({ pending: state.pending.map((item) => ({ ...item })), decisions: state.decisions.map((item) => ({ ...item })) })
}

function decisionResponse(id: string, body: { decision?: string; code?: string }, mode: DecisionMode): Response {
  if (mode === 'unauthorized') return json({ error: 'registration reviewer authentication required' }, 401)
  if (mode === 'wrongCode') return json({ error: 'incorrect registration approval code', code: 'approval_code_mismatch' }, 409)
  if (mode === 'expired') return json({ error: 'registration application no longer pending' }, 409)
  if (mode === 'serverError') return json({ error: 'upstream https://secret.example.test token=super-secret' }, 500)
  const index = state.pending.findIndex((item) => item.id === id)
  if (index < 0) return json({ error: 'registration application no longer pending' }, 409)
  state.pending.splice(index, 1)
  state.decisions.unshift({
    id,
    actor: 'reviewer-fixture',
    result: body.decision === 'approve' ? 'approved' : 'rejected',
    decided_at: 1700000300,
  })
  return json({ success: true })
}

async function syntheticFetch(input: RequestInfo | URL, init: RequestInit = {}): Promise<Response> {
  const url = new URL(typeof input === 'string' ? input : input instanceof URL ? input.href : input.url, window.location.origin)
  const path = url.pathname
  const method = (init.method ?? 'GET').toUpperCase()
  const auth = new Headers(init.headers as HeadersInit | undefined).get('Authorization') ?? ''

  if (path === '/admin/api/v1/runtime') {
    if (state.adminExpired) return json({ error: 'admin session expired' }, 401)
    return json({ status: 'ok', build_version: 'fixture', build_commit: 'synthetic', started_at: 1700000000, uptime_seconds: 321, admin_mode: 'read-only' })
  }
  if (path === '/admin/api/v1/registration-options') {
    if (state.adminExpired) return json({ error: 'admin session expired' }, 401)
    return json({ review_enabled: true, account_write_enabled: true, audit_enabled: true })
  }
  if (path === '/admin/api/v1/audit') {
    if (state.adminExpired) return json({ error: 'admin session expired' }, 401)
    calls.auditGets += 1
    return json({ events: state.audit.map((event) => ({ ...event })) })
  }
  const accountStatus = path.match(/^\/admin\/api\/v1\/accounts\/([^/]+)\/status$/)
  if (accountStatus && method === 'POST') {
    const id = decodeURIComponent(accountStatus[1])
    const body = await new Response(init.body ?? '{}').json() as { action?: string }
    const action = String(body.action ?? '')
    calls.accountStatuses.push({ id, action, authorization: auth })
    if (state.accountStatusMode === 'unauthorized' || state.reviewerExpired || auth !== `Bearer ${state.reviewerToken}`) return json({ error: 'writer authentication required' }, 401)
    if (state.accountStatusMode === 'conflict') return json({ error: 'account status conflict', error_code: 'account_status_conflict' }, 409)
    if (state.accountStatusMode === 'serverError') return json({ error: 'account status update failed', error_code: 'account_status_failed' }, 503)
    const account = accounts.find((item) => item.id === id)
    if (!account) return json({ error: 'account not found' }, 404)
    const nextStatus = action === 'disable' ? 'disabled' : action === 'ban' ? 'banned' : action === 'restore' ? 'active' : ''
    if (!nextStatus) return json({ error: 'invalid action' }, 400)
    account.status = nextStatus
    state.audit.unshift({ seq: 100 + calls.accountStatuses.length, actor: 'operator-fixture', action: `account.${action}`, target_id: id, result: nextStatus, created_at: 1700000500 })
    return json({ success: true, account_id: id, status: nextStatus, revoked_devices: 2, revoked_credentials: 2 })
  }
  if (path === '/admin/api/v1/accounts') {
    if (state.adminExpired) return json({ error: 'admin session expired' }, 401)
    const q = (url.searchParams.get('q') ?? '').trim().toLowerCase()
    const cursor = url.searchParams.get('cursor') ?? ''
    calls.accountQueries.push({ q, cursor })
    const filtered = accounts.filter((account) => !q || account.username.toLowerCase().includes(q) || account.email.toLowerCase().includes(q))
    const page = cursor === 'acct-cursor-2' ? filtered.slice(2, 3) : filtered.slice(0, 2)
    const next = !q && cursor !== 'acct-cursor-2' && filtered.length > 2 ? 'acct-cursor-2' : ''
    return json({ items: page, total: filtered.length, limit: 25, ...(next ? { next_cursor: next } : {}) })
  }
  const summary = path.match(/^\/admin\/api\/v1\/accounts\/([^/]+)$/)
  if (summary && method === 'GET' && url.searchParams.get('view') === 'summary') {
    if (state.adminExpired) return json({ error: 'admin session expired' }, 401)
    const account = accounts.find((item) => item.id === decodeURIComponent(summary[1]))
    return account ? json({ account }) : json({ error: 'not found' }, 404)
  }
  if (summary && method === 'GET') {
    if (state.adminExpired) return json({ error: 'admin session expired' }, 401)
    const account = accounts.find((item) => item.id === decodeURIComponent(summary[1]))
    return account ? json({ account, devices: [], networks: [], rooms: [] }) : json({ error: 'not found' }, 404)
  }
  if (path === '/admin/api/v1/registration-applications') {
    if (state.reviewerExpired || auth !== `Bearer ${state.reviewerToken}`) {
      return json({ error: 'registration reviewer authentication required' }, 401)
    }
    calls.queueGets += 1
    if (state.holdQueue) {
      return new Promise<Response>((resolve) => {
        queueResolvers.push((mode) => resolve(queueResponse(mode)))
      })
    }
    return queueResponse(state.queueMode)
  }
  const decision = path.match(/^\/admin\/api\/v1\/registration-applications\/([^/]+)$/)
  if (decision && method === 'POST') {
    if (state.reviewerExpired || auth !== `Bearer ${state.reviewerToken}`) {
      return json({ error: 'registration reviewer authentication required' }, 401)
    }
    const body = await new Response(init.body ?? '{}').json() as { decision?: string; code?: string }
    const id = decodeURIComponent(decision[1])
    calls.decisions.push({ id, body })
    if (state.holdDecision) {
      return new Promise<Response>((resolve) => {
        deferredResolvers.push((mode) => resolve(decisionResponse(id, body, mode)))
      })
    }
    return decisionResponse(id, body, state.decisionMode)
  }
  return json({ error: 'synthetic fixture route missing', path }, 404)
}

declare global {
  interface Window {
    __ui09: {
      state: typeof state
      calls: typeof calls
      setLocale: (locale: 'zh-CN' | 'en-US') => void
      finishDecision: (mode?: DecisionMode) => boolean
      pendingDeferred: () => number
      finishQueue: (mode?: 'ok' | 'serverError' | 'unauthorized') => boolean
      pendingQueueDeferred: () => number
    }
  }
}

window.fetch = syntheticFetch as typeof window.fetch
setAdminToken('admin-fixture-token')
setLocale(window.localStorage.getItem('p2wlan-admin-locale') === 'en-US' ? 'en-US' : 'zh-CN')
window.__ui09 = {
  state,
  calls,
  setLocale,
  finishDecision(mode = state.decisionMode) {
    const resolve = deferredResolvers.shift()
    if (!resolve) return false
    resolve(mode)
    return true
  },
  pendingDeferred: () => deferredResolvers.length,
  finishQueue(mode = 'ok') {
    const resolve = queueResolvers.shift()
    if (!resolve) return false
    resolve(mode)
    return true
  },
  pendingQueueDeferred: () => queueResolvers.length,
}

const client = new QueryClient({ defaultOptions: { queries: { retry: false, refetchOnWindowFocus: false } } })
createRoot(document.getElementById('root')!).render(
  <QueryClientProvider client={client}>
    <AdminRefreshProvider>
      <App />
    </AdminRefreshProvider>
  </QueryClientProvider>,
)
