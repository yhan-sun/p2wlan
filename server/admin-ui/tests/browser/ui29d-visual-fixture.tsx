import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { createRoot } from 'react-dom/client'
import { MemoryRouter, Route, Routes } from 'react-router-dom'
import '../../src/styles/app.css'
import '../../src/features/accounts/registration-review.css'
import { Shell } from '../../src/layout/AppShell'
import { Dashboard } from '../../src/features/overview/OverviewPage'
import { AdminRefreshProvider } from '../../src/refresh'
import { setAdminToken } from '../../src/api'
import type {
  AdminAccount,
  AdminConnectionHealth,
  AdminOverview,
  AdminRuntime,
} from '../../src/types'

const now = 1_796_000_000
const runtime: AdminRuntime = {
  status: 'ok',
  build_version: 'v1.0.5-fixture',
  build_commit: 'fixture',
  started_at: now - 86_400,
  uptime_seconds: 86_400,
  admin_mode: 'read-only',
}
const overview: AdminOverview = {
  generated_at: now,
  users: 128,
  networks: 24,
  rooms: 9,
  devices: 342,
  online_devices: 291,
  active_tunnels: 118,
  pending_signals: 3,
  recent_devices: [],
}
const accounts: AdminAccount[] = [
  { id: 'acct-alice', username: 'alice', email: 'alice@example.test', device_count: 4, online_devices: 3, network_count: 2, room_count: 1, last_seen: now - 40, created_at: now - 86400 * 90, status: 'active' },
  { id: 'acct-bob', username: 'bob', email: 'bob@example.test', device_count: 2, online_devices: 1, network_count: 1, room_count: 1, last_seen: now - 300, created_at: now - 86400 * 42, status: 'active' },
  { id: 'acct-carol', username: 'carol', email: 'carol@example.test', device_count: 1, online_devices: 0, network_count: 1, room_count: 0, last_seen: now - 7200, created_at: now - 86400 * 14, status: 'active' },
  { id: 'acct-david', username: 'david', email: 'david@example.test', device_count: 3, online_devices: 2, network_count: 1, room_count: 1, last_seen: now - 900, created_at: now - 86400 * 7, status: 'active' },
]
const health: AdminConnectionHealth = {
  schema_version: 1,
  generated_at: now,
  window_seconds: 3600,
  history_limit_per_direction: 24,
  thresholds: { frequent_path_switches: 4, repeated_path_failures: 3 },
  summary: {
    total_observations: 64,
    fresh_observations: 58,
    stale_observations: 4,
    reporter_offline_observations: 2,
    fresh_direct: 41,
    fresh_relay: 17,
    fresh_online_no_path: 5,
    validation_rtt_samples: 36,
    average_validation_rtt_ms: 28,
    max_validation_rtt_ms: 112,
    recent_path_switches: 7,
    recent_direct_failures: 2,
    recent_relay_failures: 1,
    frequent_switching_connections: 1,
    repeated_failure_connections: 1,
  },
  alerts_total: 2,
  alerts_unfiltered_total: 2,
  alerts_limit: 5,
  alerts_offset: 0,
  alerts: [
    {
      severity: 'warning',
      signals: ['frequent_path_switching', 'stale_observation'],
      reporting_device_id: 'dev-office-laptop',
      reporting_device_name: 'Office laptop',
      reporting_user_id: 'acct-alice',
      reporting_username: 'alice',
      remote_device_id: 'dev-home-nas',
      remote_device_name: 'Home NAS',
      remote_user_id: 'acct-alice',
      remote_username: 'alice',
      network_id: 'net-home',
      network_name: 'Home Lab',
      lifecycle: 'connected',
      current_path: 'relay',
      fresh: false,
      freshness: 'stale',
      received_at: now - 180,
      last_validation_rtt_ms: 86,
      recent_path_switches: 6,
      recent_direct_failures: 2,
      recent_relay_failures: 1,
      last_transition_at: now - 140,
    },
    {
      severity: 'info',
      signals: ['no_active_path'],
      reporting_device_id: 'dev-studio-mac',
      reporting_device_name: 'Studio Mac',
      reporting_user_id: 'acct-bob',
      reporting_username: 'bob',
      remote_device_id: 'dev-travel-phone',
      remote_device_name: 'Travel phone',
      remote_user_id: 'acct-bob',
      remote_username: 'bob',
      network_id: 'net-bob',
      network_name: 'Studio',
      lifecycle: 'connecting',
      current_path: null,
      fresh: true,
      freshness: 'fresh',
      received_at: now - 90,
      recent_path_switches: 1,
      recent_direct_failures: 0,
      recent_relay_failures: 0,
    },
  ],
}

function json(value: unknown, status = 200): Response {
  return new Response(JSON.stringify(value), { status, headers: { 'content-type': 'application/json' } })
}

async function syntheticFetch(input: RequestInfo | URL): Promise<Response> {
  const url = new URL(typeof input === 'string' ? input : input instanceof URL ? input.href : input.url, window.location.origin)
  const path = url.pathname
  if (path === '/admin/api/v1/runtime') return json(runtime)
  if (path === '/admin/api/v1/overview') return json(overview)
  if (path === '/admin/api/v1/accounts') {
    return json({ generated_at: now, total: accounts.length, limit: 6, offset: 0, items: accounts })
  }
  if (path === '/admin/api/v1/connection-health') return json(health)
  return json({ error: 'not found' }, 404)
}

window.fetch = syntheticFetch as typeof window.fetch
setAdminToken('ui29d-visual-fixture')
const queryClient = new QueryClient({
  defaultOptions: { queries: { staleTime: 60_000, retry: 0, refetchOnWindowFocus: false } },
})

function Fixture() {
  return <QueryClientProvider client={queryClient}>
    <AdminRefreshProvider>
      <MemoryRouter initialEntries={['/']}>
        <Routes>
          <Route element={<Shell onLogout={() => {}} />}>
            <Route index element={<Dashboard />} />
          </Route>
        </Routes>
      </MemoryRouter>
    </AdminRefreshProvider>
  </QueryClientProvider>
}

createRoot(document.getElementById('root')!).render(<Fixture />)
