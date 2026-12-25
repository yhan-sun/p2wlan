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
const screenshotDir = process.env.P2WLAN_UI09_SCREENSHOT_DIR

function findChrome() {
  const candidates = [
    process.env.CHROME_PATH,
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    '/Applications/Chromium.app/Contents/MacOS/Chromium',
    '/usr/bin/google-chrome',
    '/usr/bin/google-chrome-stable',
    '/usr/bin/chromium',
    '/usr/bin/chromium-browser',
  ].filter(Boolean)
  for (const candidate of candidates) if (existsSync(candidate)) return candidate
  for (const command of ['google-chrome', 'google-chrome-stable', 'chromium', 'chromium-browser']) {
    const found = spawnSync('which', [command], { encoding: 'utf8' })
    if (found.status === 0 && found.stdout.trim()) return found.stdout.trim()
  }
  return ''
}

async function waitFor(check, timeoutMs = 15000, intervalMs = 50) {
  const deadline = Date.now() + timeoutMs
  let lastError
  while (Date.now() < deadline) {
    try {
      const value = await check()
      if (value) return value
    } catch (error) {
      lastError = error
    }
    await new Promise((resolve) => setTimeout(resolve, intervalMs))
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
    if (message.error) entry.reject(new Error(`${message.error.message} (${entry.method})`))
    else entry.resolve(message.result)
  })
  const ready = new Promise((resolve, reject) => {
    ws.addEventListener('open', resolve, { once: true })
    ws.addEventListener('error', () => reject(new Error('CDP WebSocket failed to open')), { once: true })
  })
  return {
    ready,
    send(method, params = {}) {
      const id = nextId++
      return new Promise((resolve, reject) => {
        pending.set(id, { resolve, reject, method })
        ws.send(JSON.stringify({ id, method, params }))
      })
    },
    close() { ws.close() },
  }
}

test('UI09 registration review and account management synthetic acceptance', { timeout: 120000 }, async (t) => {
  const chrome = findChrome()
  assert.ok(chrome, 'Chrome/Chromium is required (set CHROME_PATH to override)')
  const work = mkdtempSync(path.join(tmpdir(), 'p2wlan-ui09-'))
  const profile = path.join(work, 'profile')
  mkdirSync(profile)
  if (screenshotDir) mkdirSync(screenshotDir, { recursive: true })
  const bundleDir = path.join(work, 'bundle')
  await build({
    absWorkingDir: root,
    entryPoints: ['tests/browser/ui09-fixture.tsx'],
    bundle: true,
    format: 'iife',
    jsx: 'automatic',
    outdir: bundleDir,
    entryNames: 'fixture',
    assetNames: 'asset-[hash]',
    define: { 'process.env.NODE_ENV': '"production"' },
    logLevel: 'silent',
  })
  writeFileSync(path.join(bundleDir, 'index.html'), `<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>P2WLAN UI09 synthetic fixture</title>
<script>try { if (!localStorage.getItem('p2wlan-admin-locale')) localStorage.setItem('p2wlan-admin-locale', 'zh-CN') } catch {}</script>
<link rel="stylesheet" href="/fixture.css">
</head><body><div id="root"></div><script src="/fixture.js"></script></body></html>`)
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
  const chromeProcess = spawn(chrome, [
    '--headless=new', '--disable-gpu', '--no-sandbox', '--disable-dev-shm-usage', '--hide-scrollbars',
    '--disable-extensions', '--no-first-run', '--remote-debugging-port=0', `--user-data-dir=${profile}`,
    '--window-size=1280,800', 'about:blank',
  ], { stdio: 'ignore' })
  let cdp
  t.after(async () => {
    try { cdp?.close() } catch { /* already closed */ }
    if (chromeProcess.exitCode === null) {
      const exited = new Promise((resolve) => chromeProcess.once('exit', resolve))
      chromeProcess.kill('SIGKILL')
      await Promise.race([exited, new Promise((resolve) => setTimeout(resolve, 1000))])
    }
    await new Promise((resolve) => server.close(resolve))
    try { rmSync(work, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 }) } catch { /* temp profile cleanup best effort */ }
  })
  const port = await waitFor(() => {
    const file = path.join(profile, 'DevToolsActivePort')
    if (!existsSync(file)) return null
    const [line] = readFileSync(file, 'utf8').split('\n')
    return Number(line) || null
  }, 15000)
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
  const setViewport = (width, height) => cdp.send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: false })
  const pressKey = async (key, code, windowsVirtualKeyCode) => {
    for (const type of ['keyDown', 'keyUp']) {
      await cdp.send('Input.dispatchKeyEvent', { type, key, code, windowsVirtualKeyCode, nativeVirtualKeyCode: windowsVirtualKeyCode, ...(type === 'keyDown' && key === 'Enter' ? { text: '\r' } : {}) })
    }
  }
  const click = async (selector, index = 0) => {
    const rect = await evaluate(`(() => { const el = document.querySelectorAll(${JSON.stringify(selector)})[${index}]; if (!el) return null; el.scrollIntoView({ block: 'center', inline: 'center' }); const r = el.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 } })()`)
    assert.ok(rect, `missing click target ${selector}[${index}]`)
    await cdp.send('Input.dispatchMouseEvent', { type: 'mousePressed', x: rect.x, y: rect.y, button: 'left', clickCount: 1 })
    await cdp.send('Input.dispatchMouseEvent', { type: 'mouseReleased', x: rect.x, y: rect.y, button: 'left', clickCount: 1 })
  }
  const reload = async () => {
    await cdp.send('Page.navigate', { url: `${origin}/admin/accounts` })
    await waitFor(() => evaluate(`Boolean(document.querySelector('.registration-review')) && Boolean(document.querySelector('.data-table tbody tr[data-row-id="acct-alice-1"]'))`), 20000)
  }
  const openQueue = async () => {
    await evaluate(`document.querySelector('.registration-review input[type="password"]').focus(); true`)
    await cdp.send('Input.insertText', { text: 'reviewer-fixture-token' })
    await click('.registration-review form.registration-actions button[type="submit"]')
    await waitFor(() => evaluate(`Boolean(document.querySelector('.registration-list'))`), 10000)
    await evaluate(`document.querySelector('.registration-review details').open = true; true`)
    await new Promise((resolve) => setTimeout(resolve, 50))
  }
  const rejectRefState = () => evaluate(`(() => {
    const root = document.querySelector('.registration-review')
    if (!root) return null
    const key = Object.keys(root).find((name) => name.startsWith('__reactFiber$'))
    if (!key) return null
    let fiber = root[key]
    while (fiber) {
      let hook = fiber.memoizedState
      let guard = 0
      while (hook && guard++ < 80) {
        const value = hook.memoizedState && typeof hook.memoizedState === 'object' ? hook.memoizedState.current : undefined
        const isButton = (item) => typeof HTMLButtonElement !== 'undefined' && item instanceof HTMLButtonElement
        if (value instanceof Map) {
          const entries = [...value.entries()]
          if (entries.every(([k, v]) => typeof k === 'string' && (v === null || isButton(v)))) return { kind: 'map', keys: entries.map(([k]) => k).sort() }
        }
        if (value && typeof value === 'object' && Object.getPrototypeOf(value) === Object.prototype) {
          const entries = Object.entries(value)
          if (entries.some(([k]) => k.startsWith('req-')) && entries.every(([k, v]) => typeof k === 'string' && (v === null || isButton(v)))) return { kind: 'object', keys: entries.map(([k]) => k).sort() }
        }
        hook = hook.next
      }
      fiber = fiber.return
    }
    return null
  })()`)
  const capture = async (name, width, height) => {
    const shot = await cdp.send('Page.captureScreenshot', { format: 'png', captureBeyondViewport: false })
    const buffer = Buffer.from(shot.data, 'base64')
    assert.equal(buffer.readUInt32BE(16), width)
    assert.equal(buffer.readUInt32BE(20), height)
    if (screenshotDir) writeFileSync(path.join(screenshotDir, `ui09-${name}.png`), buffer)
  }

  await reload()
  // Same-display-name accounts keep distinct stable IDs, links and identity marks.
  const accountRows = await evaluate(`[...document.querySelectorAll('.data-table tbody tr[data-row-id^="acct-"]')].map((row) => ({
    id: row.getAttribute('data-row-id'),
    href: row.querySelector('a.identity-link')?.getAttribute('href'),
    mark: row.querySelector('.account-mark')?.getAttribute('style'),
    text: row.textContent,
  }))`)
  assert.equal(accountRows.length, 2)
  assert.deepEqual(accountRows.map((row) => row.id), ['acct-alice-1', 'acct-alice-2'])
  assert.ok(accountRows.every((row) => row.text.includes('alice')))
  assert.equal(accountRows[0].href, '/admin/accounts/acct-alice-1')
  assert.equal(accountRows[1].href, '/admin/accounts/acct-alice-2')
  assert.notEqual(accountRows[0].mark, accountRows[1].mark, 'same-name accounts need distinct ID-derived identity marks')

  // Pagination and filter switching reset cursors and clear stale rows.
  await click('.pagination-v2 button', 1)
  await waitFor(() => evaluate(`Boolean(document.querySelector('.data-table tbody tr[data-row-id="acct-bob"]'))`), 5000)
  assert.equal(await evaluate(`document.querySelectorAll('.data-table tbody tr[data-row-id^="acct-"]').length`), 1)
  await click('.pagination-v2 button', 0)
  await waitFor(() => evaluate(`Boolean(document.querySelector('.data-table tbody tr[data-row-id="acct-alice-1"]'))`), 5000)
  await evaluate(`document.querySelector('input[aria-label="搜索用户名或邮箱"]').focus(); true`)
  await cdp.send('Input.insertText', { text: 'two@' })
  await waitFor(() => evaluate(`document.querySelectorAll('.data-table tbody tr[data-row-id^="acct-"]').length === 1 && Boolean(document.querySelector('.data-table tbody tr[data-row-id="acct-alice-2"]'))`), 5000)
  assert.equal(await evaluate(`window.__ui09.calls.accountQueries.at(-1)?.q`), 'two@')
  assert.equal(await evaluate(`window.__ui09.calls.accountQueries.at(-1)?.cursor`), '')
  await evaluate(`document.querySelector('.resource-filter-clear')?.click(); true`)
  await waitFor(() => evaluate(`document.querySelectorAll('.data-table tbody tr[data-row-id^="acct-"]').length === 2`), 5000)

  // Pending/approved/rejected history and locale-reactive reviewer copy.
  await openQueue()
  const queueText = await evaluate(`document.querySelector('.registration-review').innerText`)
  assert.match(queueText, /注册审批/)
  assert.match(queueText, /applicant\.one@example\.test/)
  assert.match(queueText, /applicant\.two@example\.test/)
  const queueHistory = await evaluate(`document.querySelector('.registration-review details')?.textContent || ''`)
  assert.match(queueHistory, /已批准/)
  assert.match(queueHistory, /已拒绝/)
  assert.match(queueHistory, /reviewer-history/)
  await click('.console-preferences > button')
  await waitFor(() => evaluate(`Boolean(document.querySelector('.console-preferences-panel'))`), 5000)
  await click('.locale-switch button', 1)
  await waitFor(() => evaluate(`document.querySelector('.registration-review')?.innerText.includes('Registration review')`), 5000)
  const english = await evaluate(`document.querySelector('.registration-review').innerText`)
  const englishHistory = await evaluate(`document.querySelector('.registration-review details')?.textContent || ''`)
  assert.match(englishHistory, /Approved/)
  assert.match(englishHistory, /Rejected/)
  assert.equal(await evaluate(`document.querySelector('.registration-list input[name="code"]')?.getAttribute('aria-label')`), 'Approval code from applicant')
  await click('.locale-switch button', 0)
  await waitFor(() => evaluate(`document.querySelector('.registration-review')?.innerText.includes('注册审批')`), 5000)
  await click('.console-preferences > button')

  // Reject opens an explicit confirmation; focus moves into it; Escape cancels and restores focus without submission.
  await click('.registration-list > li:first-child form.registration-actions button[type="button"]')
  await waitFor(() => evaluate(`Boolean(document.querySelector('.registration-list > li:first-child div.registration-actions'))`), 5000)
  assert.equal(await evaluate(`Boolean(document.activeElement?.closest('.registration-list > li:first-child div.registration-actions'))`), true, 'focus must move to reject confirmation')
  await pressKey('Escape', 'Escape', 27)
  await waitFor(() => evaluate(`!document.querySelector('.registration-list > li:first-child div.registration-actions')`), 5000)
  assert.equal(await evaluate(`Boolean(document.activeElement?.closest('.registration-list > li:first-child form.registration-actions'))`), true, 'Escape must return focus to reject trigger')
  assert.equal(await evaluate(`window.__ui09.calls.decisions.length`), 0)

  // Approve requires code, ignores repeat clicks while in flight, and updates pending/history after refresh.
  await evaluate(`window.__ui09.state.holdDecision = true; true`)
  await evaluate(`document.querySelector('.registration-list > li:first-child form input[name="code"]').focus(); true`)
  await cdp.send('Input.insertText', { text: 'code-one' })
  await click('.registration-list > li:first-child form.registration-actions button[type="submit"]')
  await waitFor(() => evaluate(`window.__ui09.calls.decisions.length === 1 && window.__ui09.pendingDeferred() === 1`), 5000)
  await evaluate(`(() => { const button = document.querySelector('.registration-list > li:first-child form.registration-actions button[type="submit"]'); button.click(); button.click(); return true })()`)
  await new Promise((resolve) => setTimeout(resolve, 100))
  assert.equal(await evaluate(`window.__ui09.calls.decisions.length`), 1, 'repeat approve clicks must not submit twice')
  assert.equal(await evaluate(`window.__ui09.calls.decisions[0].body.code`), 'code-one')
  await evaluate(`window.__ui09.finishDecision('ok'); true`)
  await waitFor(() => evaluate(`!document.querySelector('.registration-review')?.innerText.includes('applicant.one@example.test') && document.querySelector('.registration-review')?.innerText.includes('applicant.two@example.test')`), 5000)
  assert.match(await evaluate(`document.querySelector('.registration-review details')?.textContent || ''`), /已批准/)
  assert.match(await evaluate(`document.querySelector('.registration-review details')?.textContent || ''`), /req-pending-1/)
  assert.equal(await evaluate(`window.__ui09.state.pending.length`), 1)

  // Failure rollback: wrong code and server errors keep the pending item, never leak backend details, and show localized recovery.
  await evaluate(`window.__ui09.state.holdDecision = false; window.__ui09.state.decisionMode = 'wrongCode'; true`)
  await evaluate(`document.querySelector('.registration-list > li:first-child form input[name="code"]').focus(); true`)
  await cdp.send('Input.insertText', { text: 'wrong-code' })
  await click('.registration-list > li:first-child form.registration-actions button[type="submit"]')
  await waitFor(() => evaluate(`Boolean(document.querySelector('.registration-review [role="alert"]'))`), 5000)
  assert.match(await evaluate(`document.querySelector('.registration-review [role="alert"]').textContent`), /审批码不匹配/)
  await click('.console-preferences > button')
  await waitFor(() => evaluate(`Boolean(document.querySelector('.console-preferences-panel'))`), 5000)
  await click('.locale-switch button', 1)
  await waitFor(() => evaluate(`document.querySelector('.registration-review [role="alert"]')?.textContent.includes('The code does not match')`), 5000)
  await click('.locale-switch button', 0)
  await waitFor(() => evaluate(`document.querySelector('.registration-review [role="alert"]')?.textContent.includes('审批码不匹配')`), 5000)
  await click('.console-preferences > button')
  assert.equal(await evaluate(`window.__ui09.state.pending.length`), 1)
  assert.match(await evaluate(`document.querySelector('.registration-review').innerText`), /applicant\.two@example\.test/)
  await evaluate(`window.__ui09.state.decisionMode = 'serverError'; true`)
  await click('.registration-list > li:first-child form.registration-actions button[type="button"]')
  await waitFor(() => evaluate(`Boolean(document.querySelector('.registration-list > li:first-child div.registration-actions'))`), 5000)
  await click('.registration-list > li:first-child div.registration-actions button', 0)
  await waitFor(() => evaluate(`document.querySelector('.registration-review [role="alert"]')?.textContent.includes('未能确认结果')`), 5000)
  const errorText = await evaluate(`document.querySelector('.registration-review').innerText`)
  assert.doesNotMatch(errorText, /secret\.example\.test|super-secret|upstream/)
  assert.equal(await evaluate(`window.__ui09.state.pending.length`), 1)
  await waitFor(() => evaluate(`!document.querySelector('.registration-review [role="status"]')?.textContent?.includes('读取中')`), 5000)

  // Reject confirmation succeeds with explicit confirm; pending clears and history records rejection.
  await evaluate(`window.__ui09.state.decisionMode = 'ok'; true`)
  const rejectConfirmOpen = await evaluate(`Boolean(document.querySelector('.registration-list > li:first-child div.registration-actions'))`)
  if (!rejectConfirmOpen) await click('.registration-list > li:first-child form.registration-actions button[type="button"]')
  await waitFor(() => evaluate(`Boolean(document.querySelector('.registration-list > li:first-child div.registration-actions'))`), 5000)
  await click('.registration-list > li:first-child div.registration-actions button', 0)
  await waitFor(() => evaluate(`!document.querySelector('.registration-review')?.innerText.includes('applicant.two@example.test')`), 5000)
  assert.match(await evaluate(`document.querySelector('.registration-review').innerText`), /暂无待审申请/)
  assert.equal(await evaluate(`window.__ui09.state.pending.length`), 0)

  // Locking while a decision is in flight fences the late 401/result and clears the old page.
  await reload()
  await openQueue()
  await evaluate(`window.__ui09.state.holdDecision = true; true`)
  await evaluate(`document.querySelector('.registration-list > li:first-child form input[name="code"]').focus(); true`)
  await cdp.send('Input.insertText', { text: 'code-lock' })
  await click('.registration-list > li:first-child form.registration-actions button[type="submit"]')
  await waitFor(() => evaluate(`window.__ui09.pendingDeferred() === 1`), 5000)
  await click('.registration-review .registration-actions button', 1)
  await waitFor(() => evaluate(`Boolean(document.querySelector('.registration-review input[type="password"]'))`), 5000)
  await evaluate(`window.__ui09.finishDecision('unauthorized'); true`)
  await new Promise((resolve) => setTimeout(resolve, 250))
  assert.equal(await evaluate(`Boolean(document.querySelector('.registration-review [role="alert"]'))`), false, 'late response after lock must not surface feedback')
  assert.equal(await evaluate(`Boolean(document.querySelector('.registration-review .registration-list'))`), false, 'latched queue must stay cleared')

  // Reviewer revocation: 401 on refresh locks the panel and clears previously displayed applications.
  await openQueue()
  await evaluate(`window.__ui09.state.reviewerExpired = true; true`)
  await click('.registration-review .registration-actions button', 0)
  await waitFor(() => evaluate(`document.querySelector('.registration-review [role="alert"]')?.textContent.includes('审批令牌无效')`), 5000)
  assert.equal(await evaluate(`Boolean(document.querySelector('.registration-review .registration-list'))`), false)
  assert.equal((await evaluate(`document.querySelector('.registration-review').innerText`)).includes('applicant.one@example.test'), false)
  assert.equal(await evaluate(`Boolean(document.querySelector('.registration-review input[type="password"]'))`), true)

  // Admin session expiry: a 401 from the read API clears cached pages and returns to login.
  await evaluate(`window.__ui09.state.reviewerExpired = false; true`)
  await openQueue()
  await evaluate(`window.__ui09.state.adminExpired = true; true`)
  await evaluate(`document.querySelector('button[aria-label="刷新数据"]')?.click(); true`)
  await waitFor(() => evaluate(`document.body.innerText.includes('登录控制台')`), 5000)
  const expiredText = await evaluate(`document.body.innerText`)
  assert.doesNotMatch(expiredText, /acct-alice|applicant\.one|registration-review/)
  assert.equal(await evaluate(`Boolean(document.querySelector('.data-table tbody tr[data-row-id="acct-alice-1"]'))`), false)

  // Responsive 1280x800 / 390x844 in both locales; screenshots only to the external directory.
  for (const locale of ['zh-CN', 'en-US']) {
    await reload()
    await evaluate(`window.__ui09.setLocale(${JSON.stringify(locale)}); true`)
    await openQueue()
    for (const [width, height] of [[1280, 800], [390, 844]]) {
      await setViewport(width, height)
      await new Promise((resolve) => setTimeout(resolve, 350))
      await waitFor(async () => (await evaluate(`document.documentElement.scrollWidth - window.innerWidth`)) <= 1, 5000)
      const reviewText = await evaluate(`document.querySelector('.registration-review').innerText`)
      assert.match(reviewText, locale === 'en-US' ? /Registration review/ : /注册审批/)
      assert.match(reviewText, locale === 'en-US' ? /Approve/ : /批准/)
      assert.match(reviewText, locale === 'en-US' ? /Reject/ : /拒绝/)
      await capture(`registration-${locale.toLowerCase()}-${width}`, width, height)
    }
  }
  await reload()
  await evaluate(`window.__ui09.setLocale('zh-CN'); true`)

  // UI10: reject trigger refs stay bounded across row replacement, lock, and reopen; focus follows current rows.
  await reload()
  await openQueue()
  let refs = await rejectRefState()
  assert.deepEqual(refs?.keys, ['req-pending-1', 'req-pending-2'])
  await evaluate(`window.__ui09.state.pending = [
    { id: 'req-next-1', email: 'next.one@example.test', expires_at: 1800004000 },
    { id: 'req-next-2', email: 'next.two@example.test', expires_at: 1800005000 },
  ]; true`)
  await click('.registration-review .registration-actions button', 0)
  await waitFor(() => evaluate(`document.querySelector('.registration-list')?.textContent.includes('req-next-1')`), 5000)
  refs = await rejectRefState()
  assert.deepEqual(refs?.keys, ['req-next-1', 'req-next-2'], 'detached rows must not accumulate in reject refs')
  await click('.registration-list > li:nth-child(2) form.registration-actions button[type="button"]')
  await waitFor(() => evaluate(`Boolean(document.querySelector('.registration-list > li:nth-child(2) div.registration-actions'))`), 5000)
  assert.equal(await evaluate(`Boolean(document.activeElement?.closest('.registration-list > li:nth-child(2) div.registration-actions'))`), true, 'focus moves to replacement-row confirmation')
  await pressKey('Escape', 'Escape', 27)
  await waitFor(() => evaluate(`!document.querySelector('.registration-list > li:nth-child(2) div.registration-actions')`), 5000)
  assert.equal(await evaluate(`Boolean(document.activeElement?.closest('.registration-list > li:nth-child(2) form.registration-actions'))`), true, 'focus returns to current replacement-row trigger')
  await click('.registration-review .registration-actions button', 1)
  await waitFor(() => evaluate(`Boolean(document.querySelector('.registration-review input[type="password"]'))`), 5000)
  refs = await rejectRefState()
  assert.deepEqual(refs?.keys, [], 'lock must release all reject trigger refs')
  await evaluate(`window.__ui09.state.pending = [{ id: 'req-third-1', email: 'third@example.test', expires_at: 1800006000 }]; true`)
  await openQueue()
  refs = await rejectRefState()
  assert.deepEqual(refs?.keys, ['req-third-1'])
  await click('.registration-list > li:first-child form.registration-actions button[type="button"]')
  await waitFor(() => evaluate(`Boolean(document.querySelector('.registration-list > li:first-child div.registration-actions'))`), 5000)
  assert.equal(await evaluate(`Boolean(document.activeElement?.closest('.registration-list > li:first-child div.registration-actions'))`), true)
  await pressKey('Escape', 'Escape', 27)
  await waitFor(() => evaluate(`!document.querySelector('.registration-list > li:first-child div.registration-actions')`), 5000)
  assert.equal(await evaluate(`Boolean(document.activeElement?.closest('.registration-list > li:first-child form.registration-actions'))`), true)

  // Refresh while a rejection confirmation is open clears the stale confirmation without submitting.
  await reload()
  await openQueue()
  await click('.registration-list > li:first-child form.registration-actions button[type="button"]')
  await waitFor(() => evaluate(`Boolean(document.querySelector('.registration-list > li:first-child div.registration-actions'))`), 5000)
  await click('.registration-review .registration-actions button', 0)
  await waitFor(() => evaluate(`!document.querySelector('.registration-list > li:first-child div.registration-actions')`), 5000)
  assert.equal(await evaluate(`window.__ui09.calls.decisions.length`), 0)

  // POST success followed by queue GET failure must state that the decision was saved and not prompt blind retry.
  await reload()
  await openQueue()
  await evaluate(`window.__ui09.state.queueMode = 'serverError'; true`)
  await evaluate(`document.querySelector('.registration-list > li:first-child form input[name="code"]').focus(); true`)
  await cdp.send('Input.insertText', { text: 'code-saved' })
  await click('.registration-list > li:first-child form.registration-actions button[type="submit"]')
  await waitFor(() => evaluate(`Boolean(document.querySelector('.registration-review [role="alert"]'))`), 5000)
  const savedAlert = await evaluate(`document.querySelector('.registration-review [role="alert"]').textContent`)
  assert.match(savedAlert, /审批结果已保存/)
  assert.match(savedAlert, /不要重复提交/)
  assert.doesNotMatch(savedAlert, /未能确认结果/)
  assert.doesNotMatch(await evaluate(`document.body.innerText`), /secret\.example\.test|super-secret|upstream/)
  assert.equal(await evaluate(`window.__ui09.state.pending.length`), 1)
  assert.equal(await evaluate(`window.__ui09.calls.decisions.length`), 1)
  await evaluate(`window.__ui09.setLocale('en-US'); true`)
  await waitFor(() => evaluate(`document.querySelector('.registration-review [role="alert"]')?.textContent.includes('Decision saved')`), 5000)
  assert.match(await evaluate(`document.querySelector('.registration-review [role="alert"]').textContent`), /do not submit/i)
  await evaluate(`window.__ui09.setLocale('zh-CN'); true`)
  await evaluate(`window.__ui09.state.queueMode = 'ok'; true`)
  await click('.registration-review .registration-actions button', 0)
  await waitFor(() => evaluate(`document.querySelector('.registration-list')?.textContent.includes('req-pending-2')`), 5000)
  assert.equal(await evaluate(`window.__ui09.calls.decisions.length`), 1, 'manual refresh must not resend the decision POST')
  assert.match(await evaluate(`document.querySelector('.registration-review').innerText`), /审批结果已保存/)
  assert.equal(await evaluate(`Boolean(document.querySelector('.registration-review [role="alert"]'))`), false)

  // POST success followed by queue GET 401 locks, but still reports that the decision was saved.
  await reload()
  await openQueue()
  await evaluate(`window.__ui09.state.queueMode = 'unauthorized'; true`)
  await evaluate(`document.querySelector('.registration-list > li:first-child form input[name="code"]').focus(); true`)
  await cdp.send('Input.insertText', { text: 'code-saved-401' })
  await click('.registration-list > li:first-child form.registration-actions button[type="submit"]')
  await waitFor(() => evaluate(`Boolean(document.querySelector('.registration-review input[type="password"]')) && Boolean(document.querySelector('.registration-review [role="alert"]'))`), 5000)
  const savedLocked = await evaluate(`document.querySelector('.registration-review [role="alert"]').textContent`)
  assert.match(savedLocked, /审批结果已保存/)
  assert.match(savedLocked, /不要重复提交/)
  assert.equal(await evaluate(`Boolean(document.querySelector('.registration-review .registration-list'))`), false)
  assert.equal(await evaluate(`window.__ui09.state.pending.length`), 1)

  // 409 expired/no-code error and POST 401 lock paths stay explicit and never mutate the queue as success.
  await reload()
  await openQueue()
  await evaluate(`window.__ui09.state.decisionMode = 'expired'; true`)
  await evaluate(`document.querySelector('.registration-list > li:first-child form input[name="code"]').focus(); true`)
  await cdp.send('Input.insertText', { text: 'code-expired' })
  await click('.registration-list > li:first-child form.registration-actions button[type="submit"]')
  await waitFor(() => evaluate(`Boolean(document.querySelector('.registration-review [role="alert"]'))`), 5000)
  assert.match(await evaluate(`document.querySelector('.registration-review [role="alert"]').textContent`), /申请已过期、已处理，或账号已存在/)
  assert.equal(await evaluate(`window.__ui09.state.pending.length`), 2)
  assert.equal(await evaluate(`document.querySelector('.registration-list')?.textContent.includes('applicant.one@example.test')`), true)
  await evaluate(`window.__ui09.state.decisionMode = 'unauthorized'; true`)
  await evaluate(`document.querySelector('.registration-list > li:first-child form input[name="code"]').focus(); true`)
  await cdp.send('Input.insertText', { text: 'code-unauthorized' })
  await click('.registration-list > li:first-child form.registration-actions button[type="submit"]')
  await waitFor(() => evaluate(`Boolean(document.querySelector('.registration-review input[type="password"]')) && Boolean(document.querySelector('.registration-review [role="alert"]'))`), 5000)
  assert.match(await evaluate(`document.querySelector('.registration-review [role="alert"]').textContent`), /审批令牌无效/)
  assert.equal(await evaluate(`window.__ui09.state.pending.length`), 2)
  assert.equal(await evaluate(`Boolean(document.querySelector('.registration-review .registration-list'))`), false)

  // A late queue GET resolving after lock must not reopen the locked panel.
  await reload()
  await openQueue()
  await evaluate(`window.__ui09.state.holdQueue = true; true`)
  await click('.registration-review .registration-actions button', 0)
  await waitFor(() => evaluate(`window.__ui09.pendingQueueDeferred() === 1`), 5000)
  await click('.registration-review .registration-actions button', 1)
  await waitFor(() => evaluate(`Boolean(document.querySelector('.registration-review input[type="password"]'))`), 5000)
  await evaluate(`window.__ui09.finishQueue('ok'); true`)
  await new Promise((resolve) => setTimeout(resolve, 250))
  assert.equal(await evaluate(`Boolean(document.querySelector('.registration-review .registration-list'))`), false, 'late GET must not reopen locked queue')
  assert.equal(await evaluate(`Boolean(document.querySelector('.registration-review [role="alert"]'))`), false)
  assert.equal(await evaluate(`Boolean(document.querySelector('.registration-review input[type="password"]'))`), true)

  // UI20 high-risk visual acceptance: dark theme narrow 390 and 200% browser zoom
  // (640x800 CSS at 2x device scale) in both locales, with real action controls.
  for (const locale of ['zh-CN', 'en-US']) {
    for (const theme of ['light', 'dark']) {
      await evaluate(`localStorage.setItem('p2wlan-admin-theme', ${JSON.stringify(theme)}); localStorage.setItem('p2wlan-admin-locale', ${JSON.stringify(locale)}); true`)
      await reload()
      await openQueue()
      assert.equal(await evaluate(`document.documentElement.dataset.theme`), theme)
      if (theme === 'dark') {
        await setViewport(390, 844)
        await new Promise((resolve) => setTimeout(resolve, 350))
        await waitFor(async () => (await evaluate(`document.documentElement.scrollWidth - window.innerWidth`)) <= 1, 5000)
        await capture(`registration-${locale.toLowerCase()}-390-dark`, 390, 844)
      }
      await cdp.send('Emulation.setDeviceMetricsOverride', { width: 640, height: 800, deviceScaleFactor: 2, mobile: false })
      await new Promise((resolve) => setTimeout(resolve, 350))
      await waitFor(async () => (await evaluate(`document.documentElement.scrollWidth - window.innerWidth`)) <= 1, 5000)
      const actionsFit = await evaluate(`(() => {
        const buttons = [...document.querySelectorAll('.registration-list form.registration-actions button')]
        return buttons.length > 0 && buttons.every((button) => {
          const rect = button.getBoundingClientRect()
          return rect.width > 0 && rect.left >= 0 && rect.right <= window.innerWidth + 1
        })
      })()`)
      assert.equal(actionsFit, true, 'zoom 200% must keep registration actions inside the viewport')
      const reviewText = await evaluate(`document.querySelector('.registration-review').innerText`)
      assert.match(reviewText, locale === 'en-US' ? /Registration review/ : /注册审批/)
      assert.match(reviewText, locale === 'en-US' ? /Approve/ : /批准/)
      assert.match(reviewText, locale === 'en-US' ? /Reject/ : /拒绝/)
      await evaluate(`document.querySelector('.registration-review').scrollIntoView({ block: 'start' }); true`)
      await new Promise((resolve) => setTimeout(resolve, 100))
      await capture(`registration-${locale.toLowerCase()}-200zoom-${theme}`, 1280, 1600)
    }
  }
  await cdp.send('Emulation.setDeviceMetricsOverride', { width: 1280, height: 800, deviceScaleFactor: 1, mobile: false })
  await evaluate(`localStorage.setItem('p2wlan-admin-theme', 'light'); true`)
})
