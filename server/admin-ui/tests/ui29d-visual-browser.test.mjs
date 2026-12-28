import assert from 'node:assert/strict'
import { spawn, spawnSync } from 'node:child_process'
import { existsSync, mkdtempSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import path from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'
import { build } from 'esbuild'
import { cleanupBrowserWork } from './browser-cleanup.mjs'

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
  ].filter(Boolean)
  for (const candidate of candidates) if (existsSync(candidate)) return candidate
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

const boxesOverlap = (a, b) => Boolean(a && b && a.width > 0 && a.height > 0 && b.width > 0 && b.height > 0 &&
  a.left < b.right - 0.5 && a.right > b.left + 0.5 && a.top < b.bottom - 0.5 && a.bottom > b.top + 0.5)
const boxInside = (inner, outer) => Boolean(inner && outer &&
  inner.left >= outer.left - 0.5 && inner.right <= outer.right + 0.5 && inner.top >= outer.top - 0.5 && inner.bottom <= outer.bottom + 0.5)

test('UI-36 admin console real-browser overview captures desktop/mobile light/dark zh/en', { timeout: 120000 }, async (t) => {
  const chrome = findChrome()
  assert.ok(chrome, 'Chrome/Chromium is required')
  const work = mkdtempSync(path.join(tmpdir(), 'p2wlan-admin-browser-ui29d-'))
  const profile = path.join(work, 'profile')
  mkdirSync(profile)
  const outputDir = process.env.P2WLAN_UI29D_ADMIN_SCREENSHOT_DIR
  if (outputDir) mkdirSync(outputDir, { recursive: true })
  const bundleDir = path.join(work, 'bundle')
  await build({
    absWorkingDir: root,
    entryPoints: ['tests/browser/ui29d-visual-fixture.tsx'],
    bundle: true,
    format: 'iife',
    jsx: 'automatic',
    outdir: bundleDir,
    entryNames: 'fixture',
    assetNames: 'asset-[hash]',
    loader: { '.css': 'css' },
    define: { 'process.env.NODE_ENV': '"production"' },
  })
  const cssFiles = [path.join(bundleDir, 'fixture.css')]
  const html = `<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><link rel="stylesheet" href="/fixture.css"><title>P2WLAN Control</title></head><body><div id="root"></div><script src="/fixture.js"></script></body></html>`
  writeFileSync(path.join(bundleDir, 'index.html'), html)
  const server = createServer((req, res) => {
    const file = path.join(bundleDir, req.url === '/' ? 'index.html' : req.url)
    if (!file.startsWith(bundleDir) || !existsSync(file)) {
      res.writeHead(404)
      res.end('not found')
      return
    }
    const mime = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8' }
    res.writeHead(200, { 'content-type': mime[path.extname(file)] ?? 'application/octet-stream' })
    res.end(readFileSync(file))
  })
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve))
  const origin = `http://127.0.0.1:${server.address().port}`
  const chromeProcess = spawn(chrome, [
    '--headless=new', '--disable-gpu', '--no-sandbox', '--disable-dev-shm-usage',
    '--hide-scrollbars', '--disable-extensions', '--no-first-run',
    '--remote-debugging-port=0', `--user-data-dir=${profile}`, '--window-size=1280,800', 'about:blank',
  ], { stdio: 'ignore' })
  let cdp
  t.after(async () => {
    try { cdp?.close() } catch { /* Already closed. */ }
    await cleanupBrowserWork({ child: chromeProcess, server, work })
  })
  const port = await waitFor(() => {
    const file = path.join(profile, 'DevToolsActivePort')
    if (!existsSync(file)) return null
    return Number(readFileSync(file, 'utf8').split('\n')[0]) || null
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
  const setViewport = async (width, height) => {
    await cdp.send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: width <= 500 })
  }
  const capture = async (name, width, height) => {
    if (!outputDir) return
    await evaluate(`document.fonts.ready.then(() => true)`)
    await new Promise((resolve) => setTimeout(resolve, 80))
    const shot = await cdp.send('Page.captureScreenshot', { format: 'png', fromSurface: true, clip: { x: 0, y: 0, width, height, scale: 1 } })
    writeFileSync(path.join(outputDir, `${name}.png`), Buffer.from(shot.data, 'base64'))
  }
  await setViewport(1280, 800)
  await cdp.send('Page.navigate', { url: origin })
  await waitFor(() => evaluate(`Boolean(document.querySelector('.overview-page'))`), 15000)
  await waitFor(() => evaluate(`document.querySelectorAll('.overview-metric').length === 4`), 10000)
  await evaluate(`document.fonts.ready.then(() => true)`)
  for (const locale of ['zh-CN', 'en-US']) {
    await evaluate(`localStorage.setItem('p2wlan-admin-locale', ${JSON.stringify(locale)}); true`)
    for (const theme of ['light', 'dark']) {
      for (const [width, height] of [[1280, 800], [390, 844]]) {
        await setViewport(width, height)
        await cdp.send('Page.reload')
        await waitFor(() => evaluate(`Boolean(document.querySelector('.overview-page'))`), 15000)
        await waitFor(() => evaluate(`document.querySelectorAll('.overview-metric').length === 4`), 10000)
        await evaluate(`document.documentElement.dataset.theme = ${JSON.stringify(theme)}; true`)
        await evaluate(`document.fonts.ready.then(() => true)`)
        const state = await evaluate(`(() => ({
          overflow: document.documentElement.scrollWidth - window.innerWidth,
          sidebar: Boolean(document.querySelector('.sidebar-v2')),
          hero: Boolean(document.querySelector('.ui29d-overview-hero .ui29d-ribbon')),
          heroDisplay: document.querySelector('.ui29d-overview-hero') ? getComputedStyle(document.querySelector('.ui29d-overview-hero')).display : 'missing',
          topbarRibbon: Boolean(document.querySelector('.topbar-location .ui29d-topbar-ribbon .ui29d-ribbon')),
          topbarRibbonDisplay: document.querySelector('.topbar-location .ui29d-topbar-ribbon') ? getComputedStyle(document.querySelector('.topbar-location .ui29d-topbar-ribbon')).display : 'missing',
          readonlyVisible: Boolean(document.querySelector('.topbar-readonly')) && getComputedStyle(document.querySelector('.topbar-readonly')).display !== 'none',
          readonlyBox: (() => { const el = document.querySelector('.topbar-readonly'); if (!el) return null; const r = el.getBoundingClientRect(); return { left: r.left, right: r.right, top: r.top, bottom: r.bottom, width: r.width, height: r.height } })(),
          refreshBox: (() => { const el = [...document.querySelectorAll('.topbar-v2 button')].find((button) => !button.classList.contains('topbar-mobile-menu') && button.getAttribute('aria-label')); if (!el) return null; const r = el.getBoundingClientRect(); return { left: r.left, right: r.right, top: r.top, bottom: r.bottom, width: r.width, height: r.height, visible: getComputedStyle(el).display !== 'none' } })(),
          compactRibbonBox: (() => { const el = document.querySelector('.topbar-location .ui29d-topbar-ribbon .ui29d-ribbon'); if (!el) return null; const r = el.getBoundingClientRect(); return { left: r.left, right: r.right, top: r.top, bottom: r.bottom, width: r.width, height: r.height } })(),
          topbarTitleBox: (() => { const el = document.querySelector('.topbar-location strong'); if (!el) return null; const r = el.getBoundingClientRect(); return { left: r.left, right: r.right, top: r.top, bottom: r.bottom, width: r.width, height: r.height } })(),
          sidebarRibbonOverlays: document.querySelectorAll('.ui29d-sidebar-ribbon').length,
          sidebarVisible: (() => { const el = document.querySelector('.sidebar-v2'); if (!el) return false; const s = getComputedStyle(el); return s.visibility !== 'hidden' && s.display !== 'none' && el.getBoundingClientRect().width > 0 })(),
          sidebarBox: (() => { const el = document.querySelector('.sidebar-v2'); if (!el) return null; const r = el.getBoundingClientRect(); return { left: r.left, right: r.right, top: r.top, bottom: r.bottom, width: r.width, height: r.height } })(),
          brandIconBox: (() => { const el = document.querySelector('.brand-lockup .brand-symbol svg'); if (!el) return null; const r = el.getBoundingClientRect(); return { left: r.left, right: r.right, top: r.top, bottom: r.bottom, width: r.width, height: r.height } })(),
          brandTextBox: (() => { const el = document.querySelector('.brand-lockup > div:last-child'); if (!el || getComputedStyle(el).display === 'none') return null; const r = el.getBoundingClientRect(); return { left: r.left, right: r.right, top: r.top, bottom: r.bottom, width: r.width, height: r.height } })(),
          brandCollapseBox: (() => { const el = document.querySelector('.sidebar-collapse'); if (!el || getComputedStyle(el).display === 'none') return null; const r = el.getBoundingClientRect(); return { left: r.left, right: r.right, top: r.top, bottom: r.bottom, width: r.width, height: r.height } })(),
          heroCopyBox: (() => { const el = document.querySelector('.ui29d-hero-copy'); if (!el) return null; const r = el.getBoundingClientRect(); return { left: r.left, right: r.right, top: r.top, bottom: r.bottom, width: r.width, height: r.height } })(),
          heroRibbonBox: (() => { const el = document.querySelector('.ui29d-hero-ribbon'); if (!el) return null; const r = el.getBoundingClientRect(); return { left: r.left, right: r.right, top: r.top, bottom: r.bottom, width: r.width, height: r.height } })(),
          firstAlertTop: (() => { const heading = [...document.querySelectorAll('.overview-page .panel-v2')].find((panel) => panel.querySelector('.overview-attention-row') || panel.querySelector('.overview-alert-header')); return heading ? heading.getBoundingClientRect().top : null })(),
          primary: Boolean(document.querySelector('.overview-primary')),
          actions: document.querySelectorAll('.overview-metric').length,
        }))()`)
        assert.ok(state.sidebar, 'shell sidebar must render')
        assert.ok(state.hero, 'brand double-loop artwork must stay mounted')
        assert.equal(state.sidebarRibbonOverlays, 0, 'no decorative sidebar ribbon may overlay the brand text')
        if (width <= 900) {
          assert.equal(state.heroDisplay, 'none', `${width}px narrow hides the overview brand banner so alerts stay first-screen`)
          assert.ok(state.topbarRibbon && state.topbarRibbonDisplay !== 'none', `${width}px narrow integrates the double ring into the topbar`)
          assert.ok(state.compactRibbonBox && !boxesOverlap(state.compactRibbonBox, state.topbarTitleBox), `${width}px topbar ribbon must not overlap the page title`)
          assert.ok(!boxesOverlap(state.compactRibbonBox, state.readonlyBox) && !boxesOverlap(state.compactRibbonBox, state.refreshBox), `${width}px topbar ribbon must not overlap readonly/refresh`)
          assert.ok(state.compactRibbonBox.left >= 0 && state.compactRibbonBox.right <= state.readonlyBox.left, `${width}px compact ribbon stays before the header controls`)
          assert.ok(state.firstAlertTop !== null && state.firstAlertTop <= 150, `${width}px first alert panel starts near the top (${state.firstAlertTop})`)
        } else {
          assert.notEqual(state.heroDisplay, 'none', `${width}px wide keeps the full brand hero`)
          assert.equal(state.topbarRibbonDisplay, 'none', `${width}px wide hides the compact topbar duplicate`)
          assert.ok(state.heroCopyBox && state.heroRibbonBox && !boxesOverlap(state.heroCopyBox, state.heroRibbonBox), `${width}px hero ribbon must not overlap hero copy`)
          assert.equal(state.brandIconBox !== null, true, `${width}px sidebar brand icon stays visible without overlay`)
          assert.ok(state.brandTextBox, `${width}px sidebar brand text stays visible`)
          assert.ok(!boxesOverlap(state.brandIconBox, state.brandTextBox), `${width}px sidebar brand icon must not overlap the P2WLAN Control text`)
          assert.ok(!boxesOverlap(state.brandIconBox, state.brandCollapseBox) && !boxesOverlap(state.brandTextBox, state.brandCollapseBox), `${width}px sidebar brand row must not overlap the collapse control`)
          assert.ok(boxInside(state.brandIconBox, state.sidebarBox) && boxInside(state.brandTextBox, state.sidebarBox), `${width}px sidebar brand content stays inside the sidebar`)
        }
        assert.ok(state.readonlyVisible && state.readonlyBox && state.readonlyBox.height >= 44, 'read-only indicator keeps a >=44px touch-height area')
        assert.ok(state.refreshBox && state.refreshBox.visible && state.refreshBox.width >= 44 && state.refreshBox.height >= 44, 'refresh action keeps a >=44px hit box')
        assert.ok(state.readonlyBox.left >= 0 && state.refreshBox.right <= width && state.readonlyBox.top >= 0 && state.refreshBox.bottom <= height, 'header touch targets stay inside the viewport')
        assert.ok(state.readonlyBox.right <= state.refreshBox.left, `read-only and refresh touch boxes must not overlap (${state.readonlyBox.right} > ${state.refreshBox.left})`)
        assert.ok(state.primary, 'overview primary region must render')
        assert.equal(state.actions, 4, 'all four overview metrics render')
        assert.ok(state.overflow <= 1, `${locale} ${theme} ${width}px horizontal overflow ${state.overflow}px`)
        await capture(`overview-${locale.toLowerCase()}-${theme}-${width}`, width, height)
      }
    }
  }
})
