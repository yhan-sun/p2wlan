import assert from 'node:assert/strict'
import { createRequire } from 'node:module'
import test from 'node:test'
import { build } from 'esbuild'
import { createElement } from 'react'
import { renderToStaticMarkup } from 'react-dom/server'

const require = createRequire(import.meta.url)
const { MemoryRouter } = require('react-router-dom')
const { QueryClient, QueryClientProvider } = require('@tanstack/react-query')
const bundle = await build({
  stdin: {
    contents: "export { SystemPage } from './features/system/SystemPage'; export { Dashboard } from './features/overview/OverviewPage'",
    resolveDir: new URL('../src', import.meta.url).pathname,
  },
  bundle: true, platform: 'node', format: 'cjs', write: false,
  external: ['react', 'react-dom', 'react-router-dom', '@tanstack/react-query'],
})
const compiled = { exports: {} }
new Function('module', 'exports', 'require', bundle.outputFiles[0].text)(compiled, compiled.exports, require)
const { SystemPage, Dashboard } = compiled.exports
const runtime = { build_version: 'fixture-v1', build_commit: 'lab-commit', started_at: 1700000000, uptime_seconds: 120 }
const overview = { devices: 4, online_devices: 2, active_tunnels: 0, pending_signals: 0, users: 2, networks: 1, rooms: 0 }
const health = { alerts: [], alerts_total: 0, summary: { total_observations: 3, fresh_direct: 2, fresh_relay: 0, recent_path_switches: 1 } }

function render(t, Page, queries) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false, retryOnMount: false, staleTime: Infinity } } })
  t.after(() => client.clear())
  for (const [key, state] of queries) {
    const query = client.getQueryCache().build(client, { queryKey: key })
    if (state.data) client.setQueryData(key, state.data)
    if (state.error || state.fetchStatus) query.setState({ ...state, ...(state.error ? { status: 'error' } : {}) })
  }
  return renderToStaticMarkup(createElement(QueryClientProvider, { client }, createElement(MemoryRouter, null, createElement(Page))))
}

test('control-plane statistics failing at first load do not erase the successful runtime panel', (t) => {
  const html = render(t, SystemPage, [[['runtime'], { data: runtime }], [['overview'], { error: new Error('Statistics unavailable') }]])
  assert.match(html, /fixture-v1/)
  assert.match(html, /Statistics unavailable/)
  assert.equal((html.match(/>重试</g) || []).length, 1)
  assert.doesNotMatch(html, /class="system-metrics"/)
})

test('the process and cached system counters show separate freshness; observed zero stays zero', (t) => {
  const html = render(t, SystemPage, [[['runtime'], { data: runtime }], [['overview'], { data: overview, error: new Error('Statistics unavailable') }]])
  assert.match(html, /class="system-metrics"/)
  assert.match(html, /活动隧道<\/span><strong>0<\/strong>/)
  assert.match(html, /控制面状态 · <\/strong>刷新失败/)
  assert.doesNotMatch(html, /badge success large/)
})

test('initial overview failure offers one retry and other sections remain useful', (t) => {
  const html = render(t, Dashboard, [[['overview'], { error: new Error('Statistics unavailable') }], [['connection-health', 'dashboard', 3600], { data: health }]])
  assert.equal((html.match(/>重试</g) || []).length, 1)
  assert.match(html, /当前范围没有待关注提醒/)
  assert.match(html, /overview-metric-value">—/)
})

test('missing uptime or a missing counter is unknown, while known zero is not', (t) => {
  const html = render(t, SystemPage, [[['runtime'], { data: { ...runtime, uptime_seconds: undefined } }], [['overview'], { data: { ...overview, pending_signals: undefined } }]])
  assert.match(html, /system-hero[\s\S]*?<strong>—<\/strong>/)
  assert.match(html, /待处理信令<\/span><strong>—<\/strong>/)
  assert.match(html, /活动隧道<\/span><strong>0<\/strong>/)
})

const dashboardKey = ['connection-health', 'dashboard', 3600]
const alert = {
  reporting_device_id: 'from-1', remote_device_id: 'to-2', network_id: 'lan-3',
  severity: 'warning', signals: ['no_active_path'], received_at: 1700000000,
}
const attention = { ...health, alerts: [alert], alerts_total: 8 }

test('overview leads with the full alert count and preserves the selected direction, not just the preview length', (t) => {
  const html = render(t, Dashboard, [[dashboardKey, { data: attention }], [['overview'], { data: overview }]])
  assert.match(html, /连接提醒.*?data-active="true">8<.*?最近 1 小时.*?更新于.*?<time/)
  assert.match(html, /href="\/connections\?tab=health&amp;selected_network_id=lan-3&amp;reporting_device_id=from-1&amp;remote_device_id=to-2"/)
  assert.match(html, /from-1.*?至.*?to-2.*?在线但无活动路径.*?overview-resources.*?overview-accounts-panel/)
  assert.match(html, /href="\/connections\?tab=all"/)
  assert.match(html, /href="\/devices\?status=online"/)
  assert.match(html, /href="\/devices\?status=offline"/)
})

test('failed refresh keeps actionable cached alerts but never gives them a live timestamp or active count', (t) => {
  const html = render(t, Dashboard, [
    [dashboardKey, { data: attention, error: new Error('Connection unavailable') }],
    [['overview'], { data: overview }],
  ])
  assert.match(html, /连接提醒快照.*?data-active="false">8<.*?以下为缓存快照，不能确认当前状态。.*?from-1/)
  assert.doesNotMatch(html, /更新于|data-active="true"/)
  assert.equal((html.match(/>重试</g) || []).length, 1)
})

test('offline snapshot, missing observations and expired observations have distinct empty states', (t) => {
  const paused = render(t, Dashboard, [[dashboardKey, { data: health, fetchStatus: 'paused' }]])
  assert.match(paused, /当前离线，更新已暂停。.*?上次快照中没有待关注提醒/)
  const empty = render(t, Dashboard, [[dashboardKey, { data: { ...health, summary: { total_observations: 0, fresh_observations: 0 } } }]])
  assert.match(empty, /尚无连接观测.*?href="\/devices"/)
  const expired = render(t, Dashboard, [[dashboardKey, { data: { ...health, summary: { ...health.summary, fresh_observations: 0 } } }]])
  assert.match(expired, /暂无有效期内的观测.*?保留的记录无法确认当前连接状态。/)
  for (const html of [paused, empty, expired]) assert.doesNotMatch(html, /当前范围没有待关注提醒/)
})

test('a failed initial health query is not zero alerts or an all-clear; inventory still works', (t) => {
  const html = render(t, Dashboard, [
    [dashboardKey, { error: new Error('No health data') }], [['overview'], { data: overview }],
  ])
  assert.match(html, /No health data.*?href="\/devices\?status=online"/)
  assert.doesNotMatch(html, /overview-count|当前范围没有待关注提醒|尚无连接观测|更新于/)
  assert.equal((html.match(/>重试</g) || []).length, 1)
})
