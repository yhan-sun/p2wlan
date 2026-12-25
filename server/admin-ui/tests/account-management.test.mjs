import assert from 'node:assert/strict'
import { spawn, spawnSync } from 'node:child_process'
import { existsSync, mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import path from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'
import { build } from 'esbuild'

const root = fileURLToPath(new URL('..', import.meta.url))

function findChrome() {
  for (const candidate of [
    process.env.CHROME_PATH,
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    '/Applications/Chromium.app/Contents/MacOS/Chromium',
    '/usr/bin/google-chrome', '/usr/bin/chromium', '/usr/bin/chromium-browser',
  ].filter(Boolean)) if (existsSync(candidate)) return candidate
  for (const command of ['google-chrome', 'chromium', 'chromium-browser']) {
    const found = spawnSync('which', [command], { encoding: 'utf8' })
    if (found.status === 0 && found.stdout.trim()) return found.stdout.trim()
  }
  return ''
}

async function waitFor(check, timeoutMs = 15000) {
  const deadline = Date.now() + timeoutMs
  let lastError
  while (Date.now() < deadline) {
    try { const value = await check(); if (value) return value } catch (error) { lastError = error }
    await new Promise((resolve) => setTimeout(resolve, 50))
  }
  throw lastError ?? new Error(`timed out after ${timeoutMs}ms`)
}

function connectCdp(wsUrl) {
  const ws = new WebSocket(wsUrl)
  let nextId = 1
  const pending = new Map()
  ws.addEventListener('message', (event) => {
    const raw = typeof event.data === 'string' ? event.data : Buffer.from(event.data).toString('utf8')
    const message = JSON.parse(raw)
    if (!message.id) return
    const entry = pending.get(message.id)
    if (!entry) return
    pending.delete(message.id)
    if (message.error) entry.reject(new Error(message.error.message))
    else entry.resolve(message.result)
  })
  return {
    ready: new Promise((resolve, reject) => {
      ws.addEventListener('open', resolve, { once: true })
      ws.addEventListener('error', () => reject(new Error('CDP failed to open')), { once: true })
    }),
    send(method, params = {}) {
      const id = nextId++
      return new Promise((resolve, reject) => { pending.set(id, { resolve, reject }); ws.send(JSON.stringify({ id, method, params })) })
    },
    close() { ws.close() },
  }
}

test('admin account status controls and audit synthetic acceptance', { timeout: 120000 }, async (t) => {
  const chrome = findChrome()
  assert.ok(chrome, 'Chrome/Chromium is required')
  const work = mkdtempSync(path.join(tmpdir(), 'p2wlan-account-ui-'))
  const profile = path.join(work, 'profile')
  mkdirSync(profile)
  const bundleDir = path.join(work, 'bundle')
  await build({
    absWorkingDir: root,
    entryPoints: ['tests/browser/ui09-fixture.tsx'],
    bundle: true, format: 'iife', jsx: 'automatic', outdir: bundleDir, entryNames: 'fixture', assetNames: 'asset-[hash]',
    define: { 'process.env.NODE_ENV': '"production"' }, logLevel: 'silent',
  })
  writeFileSync(path.join(bundleDir, 'index.html'), `<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><link rel="stylesheet" href="/fixture.css"></head><body><div id="root"></div><script src="/fixture.js"></script></body></html>`)
  const mime = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8' }
  const server = createServer((request, response) => {
    const pathname = new URL(request.url ?? '/', 'http://127.0.0.1').pathname
    const relative = pathname === '/' ? 'index.html' : pathname.slice(1)
    const file = path.join(bundleDir, relative)
    if (file.startsWith(bundleDir) && existsSync(file) && !pathname.startsWith('/admin/')) {
      response.writeHead(200, { 'content-type': mime[path.extname(file)] ?? 'application/octet-stream' })
      response.end(readFileSync(file))
      return
    }
    response.writeHead(200, { 'content-type': 'text/html; charset=utf-8' })
    response.end(readFileSync(path.join(bundleDir, 'index.html')))
  })
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve))
  const origin = `http://127.0.0.1:${server.address().port}`
  const chromeProcess = spawn(chrome, ['--headless=new', '--disable-gpu', '--no-sandbox', '--disable-dev-shm-usage', '--hide-scrollbars', '--disable-extensions', '--no-first-run', '--remote-debugging-port=0', `--user-data-dir=${profile}`, '--window-size=1280,900', 'about:blank'], { stdio: 'ignore' })
  let cdp
  t.after(async () => {
    try { cdp?.close() } catch { /* closed */ }
    if (chromeProcess.exitCode === null) {
      const exited = new Promise((resolve) => chromeProcess.once('exit', resolve))
      chromeProcess.kill('SIGKILL')
      await Promise.race([exited, new Promise((resolve) => setTimeout(resolve, 1000))])
    }
    await new Promise((resolve) => server.close(resolve))
    try { rmSync(work, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 }) } catch { /* best effort */ }
  })
  const port = await waitFor(() => {
    const file = path.join(profile, 'DevToolsActivePort')
    if (!existsSync(file)) return null
    return Number(readFileSync(file, 'utf8').split('\n')[0]) || null
  })
  const target = await waitFor(async () => {
    const list = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json()
    return list.find((entry) => entry.type === 'page' && entry.webSocketDebuggerUrl)
  })
  cdp = connectCdp(target.webSocketDebuggerUrl)
  await cdp.ready
  await cdp.send('Page.enable')
  await cdp.send('Runtime.enable')
  const evaluate = async (expression) => {
    const result = await cdp.send('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true })
    if (result.exceptionDetails) throw new Error(result.exceptionDetails.exception?.description ?? result.exceptionDetails.text)
    return result.result.value
  }
  const click = async (selector, index = 0) => {
    const rect = await evaluate(`(() => { const el = document.querySelectorAll(${JSON.stringify(selector)})[${index}]; if (!el) return null; el.scrollIntoView({ block: 'center', inline: 'center' }); const r = el.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 } })()`)
    assert.ok(rect, `missing click target ${selector}[${index}]`)
    await cdp.send('Input.dispatchMouseEvent', { type: 'mousePressed', x: rect.x, y: rect.y, button: 'left', clickCount: 1 })
    await cdp.send('Input.dispatchMouseEvent', { type: 'mouseReleased', x: rect.x, y: rect.y, button: 'left', clickCount: 1 })
  }
  const navigate = async (route, readySelector) => {
    await cdp.send('Page.navigate', { url: `${origin}/admin/${route}` })
    await waitFor(() => evaluate(`Boolean(document.querySelector(${JSON.stringify(readySelector)}))`), 20000)
  }

  await navigate('accounts', '.data-table tbody tr[data-row-id="acct-alice-1"]')
  const statuses = await evaluate(`[...document.querySelectorAll('.data-table tbody tr[data-row-id^="acct-"]')].map((row) => ({ id: row.getAttribute('data-row-id'), status: row.querySelector('.account-status-badge')?.textContent }))`)
  assert.equal(statuses.find((row) => row.id === 'acct-alice-1')?.status, '正常')
  assert.equal(statuses.find((row) => row.id === 'acct-alice-2')?.status, '已禁用')

  await navigate('accounts/acct-alice-1', '.account-status-controls')
  await evaluate(`document.querySelector('.account-status-controls input[type="password"]').focus(); true`)
  await cdp.send('Input.insertText', { text: 'reviewer-fixture-token' })
  await click('.account-status-controls form.registration-actions button[type="submit"]')
  await waitFor(() => evaluate(`[...document.querySelectorAll('.account-status-controls button')].some((button) => button.textContent === '禁用账号')`))
  await click('.account-status-controls .registration-actions button', 0)
  await waitFor(() => evaluate(`Boolean(document.querySelector('.account-status-controls [role="group"]'))`))
  await click('.account-status-controls [role="group"] button', 0)
  await waitFor(async () => {
    const snapshot = await evaluate(`({ calls: window.__ui09.calls.accountStatuses, text: document.querySelector('.account-status-controls')?.textContent ?? '' })`)
    return snapshot.calls.length === 1 && snapshot.text.includes('已禁用')
  }, 10000)
  const state = await evaluate(`({ calls: window.__ui09.calls.accountStatuses, status: window.__ui09.state.audit[0] })`)
  assert.equal(state.calls[0].id, 'acct-alice-1')
  assert.equal(state.calls[0].action, 'disable')
  assert.equal(state.calls[0].authorization, 'Bearer reviewer-fixture-token')
  assert.equal(state.status.action, 'account.disable')
  assert.ok(await evaluate(`[...document.querySelectorAll('.account-status-controls button')].some((button) => button.textContent === '恢复账号')`), 'restore control must appear after disable')

  // Conflict feedback must not pretend the state changed.
  await evaluate(`window.__ui09.state.accountStatusMode = 'conflict'; true`)
  const restoreIndex = await evaluate(`[...document.querySelectorAll('.account-status-controls > .registration-actions button')].findIndex((button) => button.textContent === '恢复账号')`)
  assert.ok(restoreIndex >= 0)
  await click('.account-status-controls > .registration-actions button', restoreIndex)
  await waitFor(() => evaluate(`Boolean(document.querySelector('.account-status-controls [role="group"]'))`))
  await click('.account-status-controls [role="group"] button', 0)
  await waitFor(() => evaluate(`(document.querySelector('.account-status-controls [role="alert"]')?.textContent ?? '').includes('账号状态已变化')`))
  assert.ok((await evaluate(`document.querySelector('.account-status-controls')?.textContent ?? ''`)).includes('已禁用'), 'conflict must not change displayed status')
  assert.equal(await evaluate(`window.__ui09.calls.accountStatuses.length`), 2)
  assert.equal(await evaluate(`window.__ui09.state.audit[0].action`), 'account.disable')

  await navigate('audit', '.audit-log-panel')
  await waitFor(() => evaluate(`(document.querySelector('.audit-log-panel')?.textContent ?? '').includes('acct-alice-2')`))
  const auditText = await evaluate(`document.querySelector('.audit-log-panel')?.textContent ?? ''`)
  assert.match(auditText, /禁用账号/)
  assert.match(auditText, /批准注册/)
  assert.match(auditText, /operator-fixture/)
  assert.match(auditText, /acct-alice-2/)
  assert.ok(await evaluate(`window.__ui09.calls.auditGets >= 1`))
})
