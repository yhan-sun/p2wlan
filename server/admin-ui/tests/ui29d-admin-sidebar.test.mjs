import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { createHash } from 'node:crypto'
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

async function waitFor(check, timeoutMs = 15000, intervalMs = 10) {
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

const overlap = (a, b) => Boolean(a && b && a.width > 0 && a.height > 0 && b.width > 0 && b.height > 0 &&
  a.left < b.right - 0.5 && a.right > b.left + 0.5 && a.top < b.bottom - 0.5 && a.bottom > b.top + 0.5)

const inside = (inner, outer) => Boolean(inner && outer &&
  inner.left >= outer.left - 0.5 && inner.right <= outer.right + 0.5 &&
  inner.top >= outer.top - 0.5 && inner.bottom <= outer.bottom + 0.5)

function assertNoOverlap(boxes, label) {
  const entries = Object.entries(boxes).filter(([, box]) => box && box.width > 0 && box.height > 0)
  for (let i = 0; i < entries.length; i++) {
    for (let j = i + 1; j < entries.length; j++) {
      const [nameA, boxA] = entries[i]
      const [nameB, boxB] = entries[j]
      assert.ok(!overlap(boxA, boxB), `${label}: ${nameA} overlaps ${nameB} (${JSON.stringify(boxA)} vs ${JSON.stringify(boxB)})`)
    }
  }
}

function assertBrandState(state, label) {
  assert.equal(state.overlayRibbons, 0, `${label}: no decorative ribbon may overlay the sidebar brand row`)
  assert.equal(state.brandIcons, 1, `${label}: exactly one refined brand icon occupies the original slot`)
  assert.ok(state.iconBox && state.iconBox.width >= 20 && state.iconBox.height >= 20, `${label}: brand icon is visible and optically sized`)
  assertNoOverlap({ icon: state.iconBox, text: state.textBox, collapse: state.collapseBox, mobileClose: state.mobileCloseBox }, label)
  assert.ok(inside(state.iconBox, state.sidebarBox), `${label}: brand icon stays within the sidebar`)
  if (state.textBox) assert.ok(inside(state.textBox, state.sidebarBox), `${label}: brand text stays within the sidebar`)
  if (state.collapseBox) assert.ok(inside(state.collapseBox, state.sidebarBox), `${label}: collapse button stays within the sidebar`)
  if (state.mobileCloseBox) assert.ok(inside(state.mobileCloseBox, state.sidebarBox), `${label}: close button stays within the sidebar`)
}

test('UI-36 admin sidebar single refined brand icon, collapse/focus, critical widths, and 200% layout', { timeout: 120000 }, async (t) => {
  const chrome = findChrome()
  assert.ok(chrome, 'Chrome/Chromium is required')
  const work = mkdtempSync(path.join(tmpdir(), 'p2wlan-admin-browser-ui29d-sidebar-'))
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
  }, 15000, 50)
  const target = await waitFor(async () => {
    const list = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json()
    return list.find((entry) => entry.type === 'page' && entry.webSocketDebuggerUrl)
  }, 15000, 50)
  cdp = connectCdp(target.webSocketDebuggerUrl)
  await cdp.ready
  await cdp.send('Page.enable')
  await cdp.send('Runtime.enable')
  const evaluate = async (expression) => {
    const result = await cdp.send('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true })
    if (result.exceptionDetails) throw new Error(result.exceptionDetails.exception?.description ?? result.exceptionDetails.text)
    return result.result.value
  }
  const setViewport = async (width, height, deviceScaleFactor = 1) => {
    await cdp.send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor, mobile: width <= 500 })
  }
  const waitPaint = async () => {
    await evaluate(`new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(() => resolve(true))))`)
  }
  const pressEnter = async () => {
    await cdp.send('Input.dispatchKeyEvent', { type: 'keyDown', key: 'Enter', code: 'Enter', windowsVirtualKeyCode: 13, nativeVirtualKeyCode: 13, text: '\r' })
    await cdp.send('Input.dispatchKeyEvent', { type: 'keyUp', key: 'Enter', code: 'Enter', windowsVirtualKeyCode: 13, nativeVirtualKeyCode: 13 })
  }
  const pressEscape = async () => {
    await cdp.send('Input.dispatchKeyEvent', { type: 'keyDown', key: 'Escape', code: 'Escape', windowsVirtualKeyCode: 27, nativeVirtualKeyCode: 27 })
    await cdp.send('Input.dispatchKeyEvent', { type: 'keyUp', key: 'Escape', code: 'Escape', windowsVirtualKeyCode: 27, nativeVirtualKeyCode: 27 })
  }
  const captures = []
  const capture = async (name, width, height) => {
    await evaluate(`document.fonts.ready.then(() => true)`)
    await waitPaint()
    const shot = await cdp.send('Page.captureScreenshot', { format: 'png', fromSurface: true, clip: { x: 0, y: 0, width, height, scale: 1 } })
    const bytes = Buffer.from(shot.data, 'base64')
    if (outputDir) writeFileSync(path.join(outputDir, `${name}.png`), bytes)
    captures.push({ frame: name, sha256: createHash('sha256').update(bytes).digest('hex') })
  }
  const readBrand = () => evaluate(`(() => {
    const rect = (el) => { if (!el) return null; const r = el.getBoundingClientRect(); return { left: r.left, right: r.right, top: r.top, bottom: r.bottom, width: r.width, height: r.height } }
    const visible = (el) => Boolean(el) && getComputedStyle(el).display !== 'none' && getComputedStyle(el).visibility !== 'hidden' && el.getBoundingClientRect().width > 0 && el.getBoundingClientRect().height > 0
    const sidebar = document.querySelector('.sidebar-v2')
    const icon = document.querySelector('.brand-lockup .brand-symbol svg')
    const textEl = document.querySelector('.brand-lockup > div:last-child')
    const collapse = document.querySelector('.sidebar-collapse')
    const mobileClose = document.querySelector('.sidebar-mobile-close')
    return {
      overlayRibbons: document.querySelectorAll('.ui29d-sidebar-ribbon').length,
      brandIcons: document.querySelectorAll('.brand-lockup .brand-symbol svg').length,
      sidebarVisible: visible(sidebar),
      sidebarBox: rect(sidebar),
      iconBox: visible(icon) ? rect(icon) : null,
      textBox: visible(textEl) ? rect(textEl) : null,
      collapseBox: visible(collapse) ? rect(collapse) : null,
      mobileCloseBox: visible(mobileClose) ? rect(mobileClose) : null,
      collapsed: document.querySelector('.app-layout').classList.contains('sidebar-collapsed'),
      mobileOpen: document.querySelector('.app-layout').classList.contains('mobile-nav-open'),
      collapseExpanded: collapse ? collapse.getAttribute('aria-expanded') : null,
      collapseVisible: visible(collapse),
      activeClass: document.activeElement && typeof document.activeElement.className === 'string' ? document.activeElement.className : '',
      activeLabel: document.activeElement ? document.activeElement.getAttribute('aria-label') : null,
      overflow: document.documentElement.scrollWidth - window.innerWidth,
    }
  })()`)

  await setViewport(1280, 800)
  await cdp.send('Page.navigate', { url: origin })
  await waitFor(() => evaluate(`Boolean(document.querySelector('.overview-page'))`), 15000, 10)
  await waitFor(() => evaluate(`document.querySelectorAll('.overview-metric').length === 4`), 10000, 10)

  const waitSidebarWidth = (width) => waitFor(async () => {
    const actual = await evaluate(`document.querySelector('.sidebar-v2').getBoundingClientRect().width`)
    return Math.abs(actual - width) < 1
  }, 3000, 20)
  const waitDrawerOpenSettled = () => waitFor(() => evaluate(`(() => {
    const sidebar = document.querySelector('.sidebar-v2')
    const style = getComputedStyle(sidebar)
    const rect = sidebar.getBoundingClientRect()
    return style.visibility === 'visible' && rect.left >= -1 && (style.transform === 'none' || style.transform === 'matrix(1, 0, 0, 1, 0, 0)')
  })()`), 3000, 20)

  const waitDrawerClosed = () => waitFor(() => evaluate(`(() => {
    const sidebar = document.querySelector('.sidebar-v2')
    const style = getComputedStyle(sidebar)
    const rect = sidebar.getBoundingClientRect()
    return !document.querySelector('.app-layout').classList.contains('mobile-nav-open') && style.visibility === 'hidden' && rect.right <= 0.5
  })()`), 3000, 20)

  const states = []
  for (const [locale, language] of [['zh-cn', 'zh-CN'], ['en-us', 'en-US']]) {
    for (const theme of ['light', 'dark']) {
      const prefix = `${locale}-${theme}`
      await evaluate(`localStorage.setItem('p2wlan-admin-locale', ${JSON.stringify(language)}); true`)
      await setViewport(1280, 800)
      await cdp.send('Page.reload')
      await waitFor(() => evaluate(`Boolean(document.querySelector('.overview-page'))`), 15000, 10)
      await waitFor(() => evaluate(`document.querySelectorAll('.overview-metric').length === 4`), 10000, 10)
      await evaluate(`document.documentElement.dataset.theme = ${JSON.stringify(theme)}; true`)
      await evaluate(`document.fonts.ready.then(() => true)`)
      await waitPaint()

      // Expanded desktop: one refined icon in the original slot; no overlay.
      let state = await readBrand()
      assert.equal(state.sidebarVisible, true, `${prefix}: desktop sidebar is visible`)
      assert.ok(state.collapseVisible, `${prefix}: desktop collapse button is visible`)
      assertBrandState(state, `${prefix} expanded 1280`)
      assert.ok(state.textBox, `${prefix} expanded: brand text is visible`)
      assert.ok(state.overflow <= 1, `${prefix} expanded: no horizontal overflow (${state.overflow})`)
      await capture(`sidebar-expanded-${prefix}-1280`, 1280, 800)
      states.push({ state: 'expanded-1280', prefix, ...state })

      // Collapse via keyboard; focus remains on the same control.
      await evaluate(`document.querySelector('.sidebar-collapse').focus(); true`)
      assert.ok((await evaluate(`document.activeElement === document.querySelector('.sidebar-collapse')`)), `${prefix}: collapse control receives focus`)
      await pressEnter()
      await waitFor(() => evaluate(`document.querySelector('.app-layout').classList.contains('sidebar-collapsed')`), 3000, 10)
      await waitSidebarWidth(76)
      await waitPaint()
      state = await readBrand()
      assert.equal(state.collapseExpanded, 'false', `${prefix}: collapse button reports aria-expanded=false`)
      assert.equal(state.activeClass.includes('sidebar-collapse'), true, `${prefix}: focus stays on collapse control after collapsing`)
      assertBrandState(state, `${prefix} collapsed 1280`)
      assert.equal(state.textBox, null, `${prefix} collapsed: brand text is hidden`)
      assert.ok(state.overflow <= 1, `${prefix} collapsed: no horizontal overflow (${state.overflow})`)
      await capture(`sidebar-collapsed-${prefix}-1280`, 1280, 800)
      states.push({ state: 'collapsed-1280', prefix, ...state })

      // Expand again via keyboard from the same focused control.
      await pressEnter()
      await waitFor(() => evaluate(`!document.querySelector('.app-layout').classList.contains('sidebar-collapsed')`), 3000, 10)
      await waitSidebarWidth(232)
      await waitPaint()
      state = await readBrand()
      assert.equal(state.collapseExpanded, 'true', `${prefix}: collapse button reports aria-expanded=true`)
      assert.equal(state.activeClass.includes('sidebar-collapse'), true, `${prefix}: focus stays on expand control after expanding`)
      assert.ok(state.textBox, `${prefix}: brand text returns after expanding`)
      assertBrandState(state, `${prefix} re-expanded 1280`)

      // Critical widths: 901 is still desktop; 900 becomes the mobile drawer.
      await setViewport(901, 800)
      await waitPaint()
      state = await readBrand()
      assert.equal(state.sidebarVisible, true, `${prefix} 901px: desktop sidebar remains visible`)
      assert.ok(state.collapseVisible, `${prefix} 901px: collapse control remains available`)
      assertBrandState(state, `${prefix} critical 901`)
      assert.ok(state.overflow <= 1, `${prefix} 901px: no overflow (${state.overflow})`)
      await capture(`sidebar-critical-901-${prefix}`, 901, 800)

      await setViewport(900, 800)
      await waitPaint()
      await waitDrawerClosed()
      state = await readBrand()
      assert.equal(state.sidebarVisible, false, `${prefix} 900px: sidebar is hidden until the menu is opened`)
      await evaluate(`document.querySelector('.topbar-mobile-menu').focus(); true`)
      await pressEnter()
      await waitFor(() => evaluate(`document.querySelector('.app-layout').classList.contains('mobile-nav-open')`), 3000, 10)
      await waitDrawerOpenSettled()
      await waitPaint()
      state = await readBrand()
      assert.equal(state.mobileOpen, true, `${prefix} 900px: mobile drawer opened from the menu button`)
      assert.equal(state.sidebarVisible, true, `${prefix} 900px: opened drawer is visible`)
      assertBrandState(state, `${prefix} mobile open 900`)
      assert.ok(state.mobileCloseBox, `${prefix} 900px: mobile close button is visible`)
      assert.ok(state.overflow <= 1, `${prefix} mobile 900px: no horizontal overflow (${state.overflow})`)
      await capture(`sidebar-mobile-open-${prefix}-900`, 900, 800)
      await pressEscape()
      await waitDrawerClosed()
      await waitPaint()
      state = await readBrand()
      assert.equal(state.activeLabel, locale === 'en-us' ? 'Open navigation' : '打开导航', `${prefix} 900px: Escape returns focus to the menu trigger`)
      assert.ok(state.activeClass.includes('topbar-mobile-menu'), `${prefix} 900px: focus stays on the header menu trigger`)

      // 200% layout: 640 CSS viewport at DPR 2 (1280 design width at 200% CSS scale).
      await setViewport(640, 480, 2)
      await waitPaint()
      await evaluate(`document.querySelector('.topbar-mobile-menu').focus(); true`)
      await pressEnter()
      await waitFor(() => evaluate(`document.querySelector('.app-layout').classList.contains('mobile-nav-open')`), 3000, 10)
      await waitDrawerOpenSettled()
      await waitPaint()
      state = await readBrand()
      assert.equal(state.sidebarVisible, true, `${prefix} 200% layout: drawer is visible`)
      assertBrandState(state, `${prefix} 200% layout`)
      assert.ok(state.overflow <= 1, `${prefix} 200% layout: no horizontal overflow (${state.overflow})`)
      await capture(`sidebar-mobile-open-${prefix}-200pct-640`, 640, 480)
      await pressEscape()
      await waitDrawerClosed()
      await waitPaint()
    }
  }

  if (outputDir) {
    writeFileSync(path.join(outputDir, 'sidebar-manifest.json'), JSON.stringify({
      method: 'Real Chrome + built React components with same synthetic fixture; keyboard Enter/Escape and real focus preservation checks; screenshot frames are actual browser captures.',
      zoom_note: '200% check uses 640×480 CSS viewport at DPR 2 as a 1280 design-width 200% layout approximation; headless Chrome does not expose real browser zoom shortcuts or true zoom observation (consistent with UI21).',
      states,
      captures,
    }, null, 2))
  }
})
