import assert from 'node:assert/strict'
import { createRequire } from 'node:module'
import test from 'node:test'
import { build } from 'esbuild'
import { createElement } from 'react'
import { renderToStaticMarkup } from 'react-dom/server'

const require = createRequire(import.meta.url)
const { MemoryRouter } = require('react-router-dom')
const { QueryClient, QueryClientProvider } = require('@tanstack/react-query')
const output = await build({
  stdin: {
    contents: "export { ApiError } from './api'; export { resourceListPhase, resourceListRefresh } from './features/resources/ResourceListState'; export { AccountsPage } from './features/accounts/AccountsPage'; export { DevicesPage } from './features/devices/DevicesPage'; export { NetworksPage } from './features/networks/NetworksPage'",
    resolveDir: new URL('../src', import.meta.url).pathname,
    loader: 'tsx',
  },
  bundle: true, platform: 'node', format: 'cjs', write: false,
  external: ['react', 'react-dom', 'react-router-dom', '@tanstack/react-query'],
})
const exported = { exports: {} }
new Function('module', 'exports', 'require', output.outputFiles[0].text)(exported, exported.exports, require)

function renderResource(t, kind, url, data, props = {}, error) {
  const location = new URL(url, 'https://example.test')
  const p = location.searchParams
  const q = p.get('q') || ''
  const cursor = p.get('cursor') || ''
  const account = props.accountScope?.id || p.get('account_id') || ''
  const tab = props.fixedTab || (p.get('tab') === 'rooms' ? 'rooms' : 'networks')
  const client = new QueryClient({ defaultOptions: { queries: { retry: false, retryOnMount: false, staleTime: Infinity } } })
  t.after(() => client.clear())
  const key = kind === 'accounts' ? ['accounts', 'cursor', q, cursor]
    : kind === 'devices' ? ['devices', 'cursor', account, q, p.get('status') || 'all', cursor]
      : [tab, 'snapshot', tab, account, q, cursor]
  if (data) client.setQueryData(key, { generated_at: 1700000000, total: data.items.length, ...data })
  if (error) client.getQueryCache().build(client, { queryKey: key }).setState({ error, status: 'error' })
  const component = exported.exports[`${kind[0].toUpperCase()}${kind.slice(1)}Page`]
  return renderToStaticMarkup(createElement(QueryClientProvider, { client }, createElement(MemoryRouter, { initialEntries: [location.pathname + location.search] }, createElement(component, props))))
}

const account = { id: 'account-a', username: 'Alice', email: 'alice@example.test', online_devices: 1, device_count: 2, network_count: 1, room_count: 0, last_seen: 1700000000, created_at: 1700000000 }
const device = { id: 'device-a', device_name: 'Workstation', owner_id: 'account-a', username: 'Alice', network_id: 'default', network_name: 'Personal', online: true, virtual_ip: '10.20.0.2', platform: 'linux', nat_type: 'unknown', last_seen: 1700000000 }
const network = { id: 'network-a', name: 'Office', owner_id: 'account-a', owner_username: 'Alice', cidr: '10.20.0.0/16', member_count: 1, device_count: 1, online_devices: 1, is_room: false }

test('resource headings stay separate from filters and result metadata retains the count and export action', (t) => {
  for (const [kind, item, search] of [
    ['accounts', account, '搜索用户名或邮箱'],
    ['devices', device, '搜索设备、账号、IP 或网络'],
    ['networks', network, '搜索名称、ID、网段或房间码'],
  ]) {
    const html = renderResource(t, kind, `/${kind}`, { items: [item], total: 7 })
    const header = html.match(/<header class="console-page-header">([\s\S]*?)<\/header>/)?.[1]
    assert.ok(header)
    assert.doesNotMatch(header, /<input|<select|role="search"/)
    assert.equal((html.match(/<h2>/g) || []).length, 1)
    assert.match(html, /resource-result-count"><strong>7<\/strong>条记录/)
    assert.match(html, /class="resource-list-toolbar" role="search"/)
    assert.ok(html.includes(search))
    assert.match(html, /导出已加载记录/)
    if (kind !== 'accounts') assert.match(html, /class="resource-detail-toggle" aria-label="详情: [^"]+" title="技术信息" aria-expanded="false" aria-controls="[^"]+"/)
  }
})

test('resource rows share stable record identities in desktop and mobile views across refreshes', (t) => {
  const room = { ...network, id: 'room-a', code: '12345678', join_locked: false }
  for (const [kind, url, item] of [
    ['accounts', '/accounts', account],
    ['devices', '/devices', device],
    ['networks', '/networks', network],
    ['networks', '/networks?tab=rooms', room],
  ]) {
    const inserted = { ...item, id: 'new-record' }
    for (const items of [[item], [inserted, item], [item, inserted]]) {
      const html = renderResource(t, kind, url, { items, total: items.length })
      assert.deepEqual(
        [...html.matchAll(/<tr[^>]+data-row-id="([^"]+)"/g)].map(match => match[1]),
        items.map(record => record.id),
      )
      assert.deepEqual(
        [...html.matchAll(/<article[^>]+data-row-id="([^"]+)"/g)].map(match => match[1]),
        items.map(record => record.id),
      )
    }
  }
})

test('an empty deployment explains where resources originate and hides export and zero-result pagination', (t) => {
  for (const [kind, message, guidance] of [
    ['accounts', '暂无账号', '用户注册后，账号会显示在这里'],
    ['devices', '尚无设备', '在客户端注册设备后，即可在这里查看'],
    ['networks', '暂无网络', '创建或加入网络后，即可在这里查看'],
  ]) {
    const html = renderResource(t, kind, `/${kind}`, { items: [], total: 0 })
    assert.ok(html.includes(message))
    assert.ok(html.includes(guidance))
    assert.doesNotMatch(html, /没有符合条件|class="pagination-v2"|导出已加载记录/)
    assert.match(html, /resource-empty-state[\s\S]*href="\/(?:system|accounts|devices)"/)
  }
})

test('filtered empty lists offer clearing filters without pretending the deployment has no resources', (t) => {
  for (const kind of ['accounts', 'devices', 'networks']) {
    const html = renderResource(t, kind, `/${kind}?q=no-match`, { items: [], total: 0 })
    assert.match(html, /没有符合条件/)
    assert.match(html, /(?:换个关键词|调整筛选)，或清除筛选/)
    assert.match(html, /清除筛选/)
    assert.doesNotMatch(html, /class="pagination-v2"/)
  }
})

test('an empty cursor page retains first-page recovery instead of presenting a false empty deployment', (t) => {
  for (const kind of ['accounts', 'devices', 'networks']) {
    const html = renderResource(t, kind, `/${kind}?cursor=old-cursor&page=2&q=office`, { items: [], total: 0 })
    assert.match(html, /当前页没有记录/)
    assert.match(html, /重新从首页加载/)
    assert.doesNotMatch(html, /class="pagination-v2"/)
  }
})

test('room tab keeps its tabpanel identity and distinguishes missing rooms from missing networks', (t) => {
  const html = renderResource(t, 'networks', '/networks?tab=rooms', { items: [], total: 0 })
  assert.match(html, /resource-result-count"><strong>0<\/strong>条记录/)
  assert.match(html, /暂无房间/)
  assert.match(html, /在客户端创建或加入房间后，即可在这里查看/)
  assert.match(html, /role="tabpanel" id="network-resources-panel" aria-labelledby="network-resources-rooms"/)
})

test('a rejected cursor overrides retained rows and offers only filter-preserving recovery', (t) => {
  const error = new exported.exports.ApiError(400, 'server detail', 'invalid_cursor')
  for (const [kind, item] of [['accounts', account], ['devices', device], ['networks', network]]) {
    const html = renderResource(t, kind, `/${kind}?q=office&cursor=old&page=1`, { items: [item] }, {}, error)
    assert.match(html, /role="alert"[\s\S]*分页已失效/)
    assert.equal((html.match(/重新从首页加载/g) || []).length, 1)
    assert.doesNotMatch(html, /class="data-table|导出已加载记录|class="query-status|>重试<|server detail/)
  }
})

test('transient failures preserve valid cached rows; hard failures have only the appropriate action', (t) => {
  const { ApiError } = exported.exports
  const cached = renderResource(t, 'devices', '/devices', { items: [device] }, {}, new ApiError(503, 'unavailable'))
  assert.match(cached, /Workstation/)
  assert.match(cached, /以下为缓存快照/)
  const failed = renderResource(t, 'devices', '/devices', undefined, {}, new ApiError(503, 'unavailable'))
  assert.equal((failed.match(/>重试</g) || []).length, 1)
  const filter = renderResource(t, 'devices', '/devices?q=long&cursor=old', undefined, {}, new ApiError(400, 'filter limit'))
  assert.match(filter, /filter limit/)
  assert.doesNotMatch(filter, /分页已失效|重新从首页加载|>重试</)
})

test('changing a search hides old status; rejected queries do not poll or retry', () => {
  const { ApiError, resourceListPhase, resourceListRefresh } = exported.exports
  const error = new ApiError(400, 'invalid cursor', 'invalid_cursor')
  assert.equal(resourceListPhase({ data: {}, isPending: false, error }, true), 'editing')
  const policy = resourceListRefresh(15000)
  assert.equal(policy.retry(0, error), false)
  assert.equal(policy.refetchInterval({ state: { error } }), false)
  assert.equal(policy.refetchOnReconnect({ state: { error } }), false)
  const transient = new ApiError(503, 'unavailable')
  assert.equal(policy.retry(0, transient), true)
  assert.equal(policy.retry(1, transient), false)
  assert.equal(policy.refetchInterval({ state: { error: transient } }), 15000)
})
