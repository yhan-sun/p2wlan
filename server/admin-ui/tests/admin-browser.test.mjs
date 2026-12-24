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
  const candidates = [
    process.env.CHROME_PATH,
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    '/Applications/Chromium.app/Contents/MacOS/Chromium',
    '/usr/bin/google-chrome',
    '/usr/bin/google-chrome-stable',
    '/usr/bin/chromium',
    '/usr/bin/chromium-browser',
    'C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe',
  ].filter(Boolean)
  for (const candidate of candidates) {
    if (existsSync(candidate)) return candidate
  }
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

function pngDimensions(buffer) {
  assert.equal(buffer.subarray(0, 8).toString('hex'), '89504e470d0a1a0a')
  return { width: buffer.readUInt32BE(16), height: buffer.readUInt32BE(20) }
}

function connectCdp(wsUrl) {
  const ws = new WebSocket(wsUrl)
  let nextId = 1
  const pending = new Map()
  const listeners = new Map()
  ws.addEventListener('message', (event) => {
    const raw = typeof event.data === 'string' ? event.data : Buffer.from(event.data).toString('utf8')
    const message = JSON.parse(raw)
    if (message.id) {
      const entry = pending.get(message.id)
      if (!entry) return
      pending.delete(message.id)
      if (message.error) entry.reject(new Error(`${message.error.message} (${entry.method})`))
      else entry.resolve(message.result)
      return
    }
    for (const listener of listeners.get(message.method) ?? []) listener(message.params)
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
    on(method, listener) {
      const list = listeners.get(method) ?? []
      list.push(listener)
      listeners.set(method, list)
    },
    close() { ws.close() },
  }
}

test('admin console browser regression: contrast, keyboard, nested actions, responsive layout', { timeout: 120000 }, async (t) => {
  const chrome = findChrome()
  assert.ok(chrome, 'Chrome/Chromium is required for admin browser regression tests (set CHROME_PATH to override)')

  const work = mkdtempSync(path.join(tmpdir(), 'p2wlan-admin-browser-'))
  const profile = path.join(work, 'profile')
  mkdirSync(profile)
  const screenshotDir = process.env.P2WLAN_ADMIN_SCREENSHOT_DIR
  if (screenshotDir) mkdirSync(screenshotDir, { recursive: true })

  const bundleDir = path.join(work, 'bundle')
  await build({
    absWorkingDir: root,
    entryPoints: ['tests/browser/fixture.tsx'],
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
<title>P2WLAN admin browser fixture</title>
<script>try { if (!localStorage.getItem('p2wlan-admin-locale')) localStorage.setItem('p2wlan-admin-locale', 'zh-CN') } catch {}</script>
<link rel="stylesheet" href="/fixture.css">
</head><body><div id="root"></div><script src="/fixture.js"></script></body></html>`)

  const mime = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8' }
  const server = createServer((request, response) => {
    const pathname = new URL(request.url ?? '/', 'http://127.0.0.1').pathname
    const relative = pathname === '/' ? 'index.html' : pathname.slice(1)
    const file = path.join(bundleDir, relative)
    if (!file.startsWith(bundleDir) || !existsSync(file)) {
      response.writeHead(404).statusCode = 404
      response.end('not found')
      return
    }
    response.writeHead(200, { 'content-type': mime[path.extname(file)] ?? 'application/octet-stream' })
    response.end(readFileSync(file))
  })
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve))
  const origin = `http://127.0.0.1:${server.address().port}`

  const chromeProcess = spawn(chrome, [
    '--headless=new',
    '--disable-gpu',
    '--no-sandbox',
    '--disable-dev-shm-usage',
    '--hide-scrollbars',
    '--disable-extensions',
    '--no-first-run',
    '--remote-debugging-port=0',
    `--user-data-dir=${profile}`,
    '--window-size=1280,800',
    'about:blank',
  ], { stdio: 'ignore' })

  let cdp
  t.after(async () => {
    try { cdp?.close() } catch { /* Already closed. */ }
    chromeProcess.kill('SIGKILL')
    await new Promise((resolve) => server.close(resolve))
    rmSync(work, { recursive: true, force: true })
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
    if (result.exceptionDetails) {
      throw new Error(result.exceptionDetails.exception?.description ?? result.exceptionDetails.text)
    }
    return result.result.value
  }
  const setViewport = (width, height) => cdp.send('Emulation.setDeviceMetricsOverride', {
    width, height, deviceScaleFactor: 1, mobile: false,
  })
  const pressKey = async (key, code, windowsVirtualKeyCode, modifiers = 0) => {
    const text = key === 'Enter' ? '\r' : key === ' ' ? ' ' : undefined
    for (const type of ['keyDown', 'keyUp']) {
      await cdp.send('Input.dispatchKeyEvent', {
        type, key, code, windowsVirtualKeyCode, nativeVirtualKeyCode: windowsVirtualKeyCode, modifiers,
        ...(type === 'keyDown' && text ? { text } : {}),
      })
    }
  }
  const clickSelector = async (selector, index = 0) => {
    const rect = await evaluate(`(() => {
      const element = document.querySelectorAll(${JSON.stringify(selector)})[${index}]
      if (!element) return null
      const box = element.getBoundingClientRect()
      return { x: box.left + box.width / 2, y: box.top + box.height / 2 }
    })()`)
    assert.ok(rect, `missing click target ${selector}`)
    await cdp.send('Input.dispatchMouseEvent', { type: 'mousePressed', x: rect.x, y: rect.y, button: 'left', clickCount: 1 })
    await cdp.send('Input.dispatchMouseEvent', { type: 'mouseReleased', x: rect.x, y: rect.y, button: 'left', clickCount: 1 })
  }
  const capture = async (name, expectedWidth, expectedHeight) => {
    const shot = await cdp.send('Page.captureScreenshot', { format: 'png', captureBeyondViewport: false })
    const buffer = Buffer.from(shot.data, 'base64')
    const size = pngDimensions(buffer)
    assert.deepEqual(size, { width: expectedWidth, height: expectedHeight })
    assert.ok(buffer.length > 5000, 'screenshot must not be blank')
    if (screenshotDir) writeFileSync(path.join(screenshotDir, `admin-${name}.png`), buffer)
  }

  const contrastExpression = `(() => {
    const parseAlpha = (value) => {
      if (!value) return null
      const match = value.match(/rgba?\\(\\s*([\\d.]+)[,\\s]+([\\d.]+)[,\\s]+([\\d.]+)(?:[,\\s/]+([\\d.]+))?/)
      if (match) return { rgb: [Number(match[1]), Number(match[2]), Number(match[3])], alpha: match[4] === undefined ? 1 : Number(match[4]) }
      const srgb = value.match(/color\\(srgb\\s+([\\d.]+)\\s+([\\d.]+)\\s+([\\d.]+)/)
      if (srgb) return { rgb: [Number(srgb[1]) * 255, Number(srgb[2]) * 255, Number(srgb[3]) * 255], alpha: 1 }
      const hex = value.trim().replace('#', '')
      if (/^[0-9a-f]{6}$/i.test(hex)) return { rgb: [0, 2, 4].map((offset) => Number.parseInt(hex.slice(offset, offset + 2), 16)), alpha: 1 }
      return null
    }
    const parse = (value) => parseAlpha(value)?.rgb ?? null
    const luminance = (rgb) => {
      const linear = rgb.map((v) => { const c = v / 255; return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4 })
      return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }
    const contrast = (a, b) => { const l1 = luminance(a), l2 = luminance(b); return (Math.max(l1, l2) + 0.05) / (Math.min(l1, l2) + 0.05) }
    const probe = document.createElement('span')
    probe.style.color = 'var(--topology-node-surface)'
    probe.style.position = 'fixed'
    probe.style.visibility = 'hidden'
    document.body.append(probe)
    const surface = parse(getComputedStyle(probe).color)
    probe.remove()
    return [...document.querySelectorAll('.account-identity-code')].map((element) => {
      const computed = getComputedStyle(element)
      const ink = parse(computed.color)
      const decoration = parse(computed.getPropertyValue('--account-mark-color').trim())
      const backgroundValue = parseAlpha(computed.backgroundColor)
      const background = backgroundValue
        ? backgroundValue.rgb.map((value, index) => Math.round(value * backgroundValue.alpha + surface[index] * (1 - backgroundValue.alpha)))
        : surface
      if (!ink || !surface) throw new Error('unparsed color: ink=' + computed.color + ' surface=' + getComputedStyle(document.documentElement).getPropertyValue('--topology-node-surface'))
      return {
        code: element.textContent,
        ink: computed.color,
        decoration: computed.getPropertyValue('--account-mark-color').trim(),
        separate: computed.color !== computed.getPropertyValue('--account-mark-color').trim(),
        surfaceContrast: contrast(ink, surface),
        tintedContrast: contrast(ink, background),
        inkRgb: ink,
        decorationRgb: decoration,
      }
    })
  })()`

  await setViewport(1280, 800)
  await cdp.send('Page.navigate', { url: origin })
  await waitFor(() => evaluate(`document.querySelectorAll('.react-flow__node').length`), 20000)
  await waitFor(() => evaluate(`document.querySelectorAll('.account-identity-code').length`), 10000)
  await evaluate('document.fonts.ready.then(() => true)')

  // 1. Topology nodes expose kind, presence and network context in the accessible name.
  const ariaLabels = await evaluate(`[...document.querySelectorAll('.react-flow__node')].map((node) => node.getAttribute('aria-label') || node.textContent)`)
  assert.ok(ariaLabels.some((label) => /设备/.test(label) && /Office laptop/.test(label) && /在线/.test(label) && /10\.20\.0\.2/.test(label) && /Alice/.test(label)), JSON.stringify(ariaLabels))
  assert.ok(ariaLabels.some((label) => /Backup NAS/.test(label) && /离线/.test(label)), JSON.stringify(ariaLabels))
  assert.ok(ariaLabels.some((label) => /^账号/.test(label) && /Alice Academy/.test(label)), JSON.stringify(ariaLabels))

  // 2. Account identity-code text is a separate theme-aware ink with AA contrast.
  const lightInk = await evaluate(contrastExpression)
  assert.ok(lightInk.length >= 2)
  for (const entry of lightInk) {
    assert.equal(entry.separate, true, `${entry.code} must not color code text with decoration color`)
    assert.ok(entry.surfaceContrast >= 4.5, `light ${entry.code} surface contrast ${entry.surfaceContrast}`)
    assert.ok(entry.tintedContrast >= 4.5, `light ${entry.code} tinted contrast ${entry.tintedContrast}`)
  }
  await capture('topology-desktop-light', 1280, 800)
  await evaluate(`document.documentElement.dataset.theme = 'dark'; true`)
  const darkInk = await evaluate(contrastExpression)
  for (const entry of darkInk) {
    assert.equal(entry.separate, true)
    assert.ok(entry.surfaceContrast >= 4.5, `dark ${entry.code} surface contrast ${entry.surfaceContrast}`)
    assert.ok(entry.tintedContrast >= 4.5, `dark ${entry.code} tinted contrast ${entry.tintedContrast}`)
  }
  assert.notDeepEqual(darkInk.map((entry) => entry.inkRgb), lightInk.map((entry) => entry.inkRgb), 'dark theme must lighten account ink')
  await capture('topology-desktop-dark', 1280, 800)
  await evaluate(`document.documentElement.dataset.theme = 'light'; true`)

  // 3. Keyboard node activation opens details and Escape returns focus.
  await evaluate(`document.querySelector('[data-id="device:offline"]').focus(); true`)
  assert.equal(await evaluate(`document.activeElement?.getAttribute('data-id')`), 'device:offline')
  await pressKey('Enter', 'Enter', 13)
  await waitFor(() => evaluate(`Boolean(document.querySelector('.topology-detail'))`), 5000)
  assert.match(await evaluate(`document.querySelector('.topology-detail')?.textContent || ''`), /Backup NAS/)
  await pressKey('Escape', 'Escape', 27)
  await waitFor(() => evaluate(`!document.querySelector('.topology-detail')`), 5000)

  // 4. Fullscreen surface owns Tab focus, isolates the page, and restores focus on Escape.
  await clickSelector('[data-fullscreen-toggle]')
  await waitFor(() => evaluate(`Boolean(document.querySelector('.topology-canvas[role="dialog"]'))`), 5000)
  assert.equal(await evaluate(`document.querySelector('#page-bg').inert`), true)
  assert.equal(await evaluate(`document.activeElement?.hasAttribute('data-fullscreen-toggle')`), true)
  await pressKey('Tab', 'Tab', 9)
  assert.equal(await evaluate(`Boolean(document.activeElement?.closest('.topology-canvas'))`), true, 'Tab must stay inside fullscreen topology')
  await pressKey('Escape', 'Escape', 27)
  await waitFor(() => evaluate(`!document.querySelector('.topology-canvas[role="dialog"]')`), 5000)
  assert.equal(await evaluate(`document.querySelector('#page-bg').inert`), false)
  assert.equal(await evaluate(`document.activeElement?.hasAttribute('data-fullscreen-toggle')`), true, 'focus returns to the fullscreen trigger')

  // 5. Nested cell controls do not trigger the row action; the row itself still does.
  await clickSelector('[data-testid="table-host"] [data-row-id="row-1"] [data-cell-action]')
  assert.deepEqual(await evaluate('window.__fixture'), { rowClicks: 0, cellClicks: 1 })
  await clickSelector('[data-testid="table-host"] [data-row-id="row-1"] td')
  assert.deepEqual(await evaluate('window.__fixture'), { rowClicks: 1, cellClicks: 1 })
  await evaluate(`document.querySelector('[data-cell-action="row-2"]').focus(); true`)
  await pressKey('Enter', 'Enter', 13)
  await waitFor(async () => (await evaluate('window.__fixture.cellClicks')) === 2, 3000)
  assert.deepEqual(await evaluate('window.__fixture'), { rowClicks: 1, cellClicks: 2 })
  await evaluate(`document.querySelector('[data-row-id="row-2"]').focus(); true`)
  await pressKey('Enter', 'Enter', 13)
  await waitFor(async () => (await evaluate('window.__fixture.rowClicks')) === 2, 3000)
  assert.deepEqual(await evaluate('window.__fixture'), { rowClicks: 2, cellClicks: 2 })

  // 6. Narrow layout switches tables to cards and never overflows horizontally.
  await setViewport(390, 844)
  await waitFor(async () => (await evaluate(`getComputedStyle(document.querySelector('.data-table-wrap')).display`)) === 'none', 5000)
  const mobile = await evaluate(`(() => {
    const wrap = document.querySelector('[data-testid="table-host"] .data-table-wrap')
    const list = document.querySelector('[data-testid="table-host"] .data-mobile-list')
    const card = document.querySelector('[data-testid="table-host"] .data-mobile-card')
    const canvas = document.querySelector('.topology-canvas')
    return {
      wrapDisplay: getComputedStyle(wrap).display,
      listDisplay: getComputedStyle(list).display,
      cardRole: card?.getAttribute('role'),
      canvasHeight: canvas?.getBoundingClientRect().height ?? 0,
      overflow: document.documentElement.scrollWidth - window.innerWidth,
    }
  })()`)
  assert.equal(mobile.wrapDisplay, 'none')
  assert.equal(mobile.listDisplay, 'grid')
  assert.equal(mobile.cardRole, 'button')
  assert.ok(mobile.canvasHeight > 0)
  assert.ok(mobile.overflow <= 1, `mobile horizontal overflow ${mobile.overflow}px`)
  await evaluate(`document.documentElement.dataset.theme = 'dark'; true`)
  await capture('table-mobile-dark', 390, 844)
  await evaluate(`document.documentElement.dataset.theme = 'light'; true`)
  await capture('table-mobile-light', 390, 844)

  // 7. Desktop table stays available at the documented console width.
  await setViewport(1280, 800)
  await waitFor(async () => (await evaluate(`getComputedStyle(document.querySelector('.data-table-wrap')).display`)) !== 'none', 5000)
  assert.equal(await evaluate(`document.querySelector('[data-testid="table-host"] .data-mobile-list') && getComputedStyle(document.querySelector('[data-testid="table-host"] .data-mobile-list')).display`), 'none')

  // 8. Full browser matrix: 390x844 / 1280x800, light/dark, zh-CN/en-US.
  for (const locale of ['zh-CN', 'en-US']) {
    await evaluate(`localStorage.setItem('p2wlan-admin-locale', ${JSON.stringify(locale)}); true`)
    for (const theme of ['light', 'dark']) {
      for (const [width, height] of [[1280, 800], [390, 844]]) {
        await setViewport(width, height)
        await cdp.send('Page.reload')
        await waitFor(() => evaluate(`document.querySelectorAll('.react-flow__node').length`), 20000)
        await waitFor(() => evaluate(`document.querySelectorAll('.account-identity-code').length`), 10000)
        await evaluate('document.fonts.ready.then(() => true)')
        await evaluate(`document.documentElement.dataset.theme = ${JSON.stringify(theme)}; true`)
        const labels = await evaluate(`[...document.querySelectorAll('.react-flow__node')].map((node) => node.getAttribute('aria-label') || '')`)
        if (locale === 'en-US') {
          assert.ok(labels.some((label) => /Devices?/.test(label) && /Office laptop/.test(label) && /Online/.test(label)), JSON.stringify(labels))
          assert.ok(labels.some((label) => /Offline/.test(label) && /Backup NAS/.test(label)), JSON.stringify(labels))
          assert.ok(labels.some((label) => /Accounts?/.test(label) && /Alice Academy/.test(label)), JSON.stringify(labels))
        } else {
          assert.ok(labels.some((label) => /设备/.test(label) && /在线/.test(label)), JSON.stringify(labels))
          assert.ok(labels.some((label) => /离线/.test(label) && /Backup NAS/.test(label)), JSON.stringify(labels))
        }
        const contrast = await evaluate(contrastExpression)
        assert.ok(contrast.length >= 2, `${locale} ${theme} ${width}px identity codes`)
        for (const entry of contrast) {
          assert.ok(entry.surfaceContrast >= 4.5, `${locale} ${theme} ${width}px ${entry.code} surface contrast ${entry.surfaceContrast}`)
          assert.ok(entry.tintedContrast >= 4.5, `${locale} ${theme} ${width}px ${entry.code} tinted contrast ${entry.tintedContrast}`)
        }
        const overflow = await evaluate(`document.documentElement.scrollWidth - window.innerWidth`)
        assert.ok(overflow <= 1, `${locale} ${theme} ${width}px horizontal overflow ${overflow}px`)
        await capture(`matrix-${locale.toLowerCase()}-${width}-${theme}`, width, height)
      }
    }
  }
})
