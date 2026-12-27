import assert from 'node:assert/strict'
import { spawn, spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { inflateSync } from 'node:zlib'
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

function decodePng(buffer) {
  assert.deepEqual([...buffer.subarray(0, 8)], [137, 80, 78, 71, 13, 10, 26, 10])
  let offset = 8
  let width = 0
  let height = 0
  let colorType = 0
  const idat = []
  while (offset < buffer.length) {
    const length = buffer.readUInt32BE(offset)
    const type = buffer.toString('ascii', offset + 4, offset + 8)
    const data = buffer.subarray(offset + 8, offset + 8 + length)
    offset += 12 + length
    if (type === 'IHDR') {
      width = data.readUInt32BE(0)
      height = data.readUInt32BE(4)
      assert.equal(data[8], 8, '8-bit PNG expected')
      colorType = data[9]
      assert.ok(colorType === 2 || colorType === 6, `unsupported PNG color type ${colorType}`)
    } else if (type === 'IDAT') idat.push(data)
    else if (type === 'IEND') break
  }
  const channels = colorType === 6 ? 4 : 3
  const stride = width * channels
  const raw = inflateSync(Buffer.concat(idat))
  const out = Buffer.alloc(stride * height)
  let prev = Buffer.alloc(stride)
  let pos = 0
  for (let y = 0; y < height; y++) {
    const filter = raw[pos++]
    const row = raw.subarray(pos, pos + stride)
    pos += stride
    const cur = Buffer.alloc(stride)
    for (let x = 0; x < stride; x++) {
      const a = x >= channels ? cur[x - channels] : 0
      const b = prev[x]
      const c = x >= channels ? prev[x - channels] : 0
      let value = row[x]
      if (filter === 1) value = (value + a) & 255
      else if (filter === 2) value = (value + b) & 255
      else if (filter === 3) value = (value + Math.floor((a + b) / 2)) & 255
      else if (filter === 4) {
        const p = a + b - c
        const pa = Math.abs(p - a)
        const pb = Math.abs(p - b)
        const pc = Math.abs(p - c)
        value = (value + (pa <= pb && pa <= pc ? a : pb <= pc ? b : c)) & 255
      } else assert.equal(filter, 0, `unsupported PNG filter ${filter}`)
      cur[x] = value
    }
    cur.copy(out, y * stride)
    prev = cur
  }
  return { width, height, channels, data: out }
}

function diffRegion(before, after, rect, threshold = 18) {
  assert.equal(before.width, after.width)
  assert.equal(before.height, after.height)
  const x0 = Math.max(0, Math.floor(rect.left))
  const y0 = Math.max(0, Math.floor(rect.top))
  const x1 = Math.min(before.width, Math.ceil(rect.right))
  const y1 = Math.min(before.height, Math.ceil(rect.bottom))
  let changed = 0
  let maxDelta = 0
  for (let y = y0; y < y1; y++) {
    for (let x = x0; x < x1; x++) {
      let delta = 0
      for (let c = 0; c < Math.min(before.channels, after.channels); c++) {
        const index = (y * before.width + x) * before.channels + c
        const other = (y * after.width + x) * after.channels + c
        delta = Math.max(delta, Math.abs(before.data[index] - after.data[other]))
      }
      if (delta > maxDelta) maxDelta = delta
      if (delta >= threshold) changed++
    }
  }
  return { changed_pixels: changed, max_channel_delta: maxDelta, region_pixels: (x1 - x0) * (y1 - y0) }
}

test('UI-36 admin real-browser ribbon motion frames, reduced-motion contrast, and offscreen non-replay', { timeout: 120000 }, async (t) => {
  const chrome = findChrome()
  assert.ok(chrome, 'Chrome/Chromium is required')
  const work = mkdtempSync(path.join(tmpdir(), 'p2wlan-admin-browser-ui29d-motion-'))
  const profile = path.join(work, 'profile')
  mkdirSync(profile)
  const outputDir = process.env.P2WLAN_UI29D_ADMIN_MOTION_DIR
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
  const setViewport = async (width, height) => {
    await cdp.send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: width <= 500 })
  }
  const waitPaint = async () => {
    await evaluate(`new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(() => resolve(true))))`)
  }
  const captured = new Map()
  const capture = async (name, width, height) => {
    const shot = await cdp.send('Page.captureScreenshot', { format: 'png', fromSurface: true, clip: { x: 0, y: 0, width, height, scale: 1 } })
    const bytes = Buffer.from(shot.data, 'base64')
    captured.set(name, bytes)
    if (outputDir) writeFileSync(path.join(outputDir, `${name}.png`), bytes)
    return createHash('sha256').update(bytes).digest('hex')
  }
  const readTrailState = () => evaluate(`(() => {
    const trail = document.querySelector('.ui29d-overview-hero .ui29d-ribbon-trail')
    return {
      trailCount: document.querySelectorAll('.ui29d-ribbon-trail').length,
      animatingCount: document.querySelectorAll('.ui29d-ribbon-trail.is-animating').length,
      animationName: trail ? getComputedStyle(trail).animationName : 'missing',
      animationDuration: trail ? getComputedStyle(trail).animationDuration : 'missing',
      trailWidth: trail ? getComputedStyle(trail).strokeWidth : 'missing',
      animations: document.getAnimations().filter((a) => a.animationName === 'ui29d-ribbon-trace' || a.animationName === 'ui29d-ribbon-trace-compact').map((a) => ({ name: a.animationName, currentTime: a.currentTime, playState: a.playState })),
    }
  })()`)

  await setViewport(1280, 800)
  await cdp.send('Page.navigate', { url: origin })
  await waitFor(() => evaluate(`Boolean(document.querySelector('.overview-page'))`), 15000, 10)
  await waitFor(() => evaluate(`document.querySelectorAll('.overview-metric').length === 4`), 10000, 10)
  await waitFor(() => evaluate(`document.querySelectorAll('.ui29d-ribbon-trail.is-animating').length > 0`), 3000, 10)
  await evaluate(`document.fonts.ready.then(() => true)`)
  const heroRect = await evaluate(`(() => {
    const r = document.querySelector('.ui29d-overview-hero .ui29d-hero-ribbon').getBoundingClientRect()
    return { left: r.left, top: r.top, right: r.right, bottom: r.bottom }
  })()`)
  const clockBefore = await evaluate(`(() => {
    const a = document.getAnimations().find((item) => item.animationName === 'ui29d-ribbon-trace')
    return a ? { t: Number(a.currentTime), state: a.playState, duration: a.effect.getComputedTiming().duration } : null
  })()`)
  await new Promise((resolve) => setTimeout(resolve, 60))
  const clockAfter = await evaluate(`(() => {
    const a = document.getAnimations().find((item) => item.animationName === 'ui29d-ribbon-trace')
    return a ? { t: Number(a.currentTime), state: a.playState } : null
  })()`)
  assert.ok(clockBefore && clockAfter, 'real hero ribbon animation exists')
  assert.equal(clockBefore.duration, 760, 'hero ribbon runs one 760ms timeline')
  assert.ok(clockAfter.t > clockBefore.t + 10 || clockAfter.state === 'finished', `real animation clock advances (${clockBefore.t} -> ${clockAfter.t})`)
  await evaluate(`(() => {
    for (const animation of document.getAnimations()) {
      if (animation.animationName === 'ui29d-ribbon-trace' || animation.animationName === 'ui29d-ribbon-trace-compact') animation.pause()
    }
    return true
  })()`)
  const normalState = await readTrailState()
  assert.ok(normalState.animatingCount > 0, 'visible hero ribbon autoplays once')
  assert.equal(normalState.animationName, 'ui29d-ribbon-trace')
  assert.equal(normalState.animationDuration, '0.76s')
  assert.ok(parseFloat(normalState.trailWidth) >= 4.5, `hero trail stroke is visibly thick (${normalState.trailWidth})`)
  assert.ok(normalState.animations.length > 0, 'real Web Animations present for the ribbon')

  const frames = []
  const timestamps = [0, 95, 190, 285, 380, 475, 570, 665, 760]
  for (const ms of timestamps) {
    await evaluate(`(() => {
      for (const animation of document.getAnimations()) {
        if (animation.animationName === 'ui29d-ribbon-trace') animation.currentTime = ${ms}
      }
      return true
    })()`)
    await waitPaint()
    const name = `wide-light-${String(ms).padStart(3, '0')}ms`
    const hash = await capture(name, 1280, 800)
    frames.push({ frame: name, virtual_time_ms: ms, sha256: hash })
  }
  assert.ok(new Set(frames.map((frame) => frame.sha256)).size >= 4, 'handshake frames change across the one-shot timeline')
  const trailDiff = diffRegion(decodePng(captured.get('wide-light-000ms')), decodePng(captured.get('wide-light-380ms')), heroRect, 18)
  assert.ok(trailDiff.changed_pixels >= 180 && trailDiff.max_channel_delta >= 24, `hero trail must be visibly different at 380ms (${JSON.stringify(trailDiff)})`)

  // Finish naturally, then hide (narrow) and restore (wide): the one-shot must not replay.
  await evaluate(`(() => {
    for (const animation of document.getAnimations()) {
      if (animation.animationName === 'ui29d-ribbon-trace') animation.play()
    }
    return true
  })()`)
  await waitFor(() => evaluate(`document.querySelectorAll('.ui29d-ribbon-trail.is-animating').length === 0`), 3000, 20)
  const afterEnd = await readTrailState()
  assert.equal(afterEnd.animatingCount, 0, 'animation ends and removes active class')
  assert.equal(afterEnd.animations.length, 0, 'no permanent animation remains after settle')
  await setViewport(390, 844)
  await waitPaint()
  assert.equal(await evaluate(`getComputedStyle(document.querySelector('.ui29d-overview-hero')).display`), 'none')
  assert.notEqual(await evaluate(`getComputedStyle(document.querySelector('.topbar-location .ui29d-topbar-ribbon')).display`), 'none')
  await waitPaint()
  await setViewport(1280, 800)
  await waitPaint()
  const restored = await readTrailState()
  assert.equal(restored.animatingCount, 0, 'restoring wide does not auto-replay the ribbon')
  assert.equal(restored.animations.length, 0, 'no animation is re-created on offscreen restore')

  // Reduced motion: no ribbon animation, identical frames, and topbar ring still available on narrow.
  await cdp.send('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-reduced-motion', value: 'reduce' }] })
  await cdp.send('Page.reload')
  await waitFor(() => evaluate(`Boolean(document.querySelector('.overview-page'))`), 15000, 10)
  await waitFor(() => evaluate(`document.querySelectorAll('.overview-metric').length === 4`), 10000, 10)
  await evaluate(`document.fonts.ready.then(() => true)`)
  const reducedState = await readTrailState()
  assert.equal(reducedState.animatingCount, 0, 'reduced motion does not start the ribbon animation')
  assert.equal(reducedState.animationName, 'none', 'reduced motion removes the CSS animation')
  assert.equal(reducedState.animations.length, 0, 'reduced motion creates no Web Animation')
  const reducedFrames = []
  for (const ms of [0, 380, 760]) {
    await waitPaint()
    const name = `wide-light-reduced-${String(ms).padStart(3, '0')}ms`
    const hash = await capture(name, 1280, 800)
    reducedFrames.push({ frame: name, virtual_time_ms: ms, sha256: hash })
  }
  assert.equal(new Set(reducedFrames.map((frame) => frame.sha256)).size, 1, 'reduced motion frames are identical static renders')
  await evaluate(`document.documentElement.dataset.theme = 'dark'; true`)
  await setViewport(390, 844)
  await waitPaint()
  await evaluate(`document.fonts.ready.then(() => true)`)
  const narrowHash = await capture('narrow-dark-reduced', 390, 844)
  const narrowState = await evaluate(`(() => ({
    heroDisplay: getComputedStyle(document.querySelector('.ui29d-overview-hero')).display,
    topbarRibbonDisplay: getComputedStyle(document.querySelector('.topbar-location .ui29d-topbar-ribbon')).display,
    alertTop: document.querySelector('.overview-attention-panel').getBoundingClientRect().top,
    alertBottom: document.querySelector('.overview-attention-panel').getBoundingClientRect().bottom,
    overflow: document.documentElement.scrollWidth - window.innerWidth,
  }))()`)
  assert.equal(narrowState.heroDisplay, 'none')
  assert.notEqual(narrowState.topbarRibbonDisplay, 'none')
  assert.ok(narrowState.alertTop <= 150, `narrow alert top ${narrowState.alertTop}`)
  assert.ok(narrowState.overflow <= 1, `narrow reduced overflow ${narrowState.overflow}`)

  if (outputDir) {
    writeFileSync(path.join(outputDir, 'manifest.json'), JSON.stringify({
      method: 'Real Chrome + built React components; live 760ms timeline verified then Web Animations API paused and seeked to deterministic virtual times; same synthetic fixture',
      style_alignment: 'A palette #47F9DA/#7BCEFF/#AC92FF dark and #006C61/#2458A6/#5642B8 light; 760ms; white flowing core with teal/blue glow; cubic-bezier(.35,0,.25,1) for legible mid-flow',
      timeline_verification: {
        duration_ms: 760,
        real_clock_before_ms: clockBefore.t,
        real_clock_after_ms: clockAfter.t,
        hero_rect: heroRect,
        hero_trail_diff_0_vs_380: trailDiff,
      },
      normal_frames: frames,
      reduced_frames: reducedFrames,
      narrow_dark_reduced: { frame: 'narrow-dark-reduced', sha256: narrowHash, ...narrowState },
    }, null, 2))
  }
})
