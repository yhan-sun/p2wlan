import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import path from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'
import { build } from 'esbuild'
import { cleanupBrowserTestWork } from './login-browser-cleanup.mjs'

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

test('admin login browser regression: loading, localized denial/recovery, accessibility, focus and touch', { timeout: 120000 }, async (t) => {
  const chrome = findChrome()
  assert.ok(chrome, 'Chrome/Chromium is required for admin browser regression tests (set CHROME_PATH to override)')

  let work
  let server
  let chromeProcess
  let cdp
  let spawnError
  // Register before creating any resource so setup failures also clean up.
  t.after(async () => {
    await cleanupBrowserTestWork({
      child: chromeProcess,
      server,
      cdp,
      work,
      childError: spawnError,
    })
  })

  work = mkdtempSync(path.join(tmpdir(), 'p2wlan-admin-login-'))
  const profile = path.join(work, 'profile')
  mkdirSync(profile)
  const screenshotDir = process.env.P2WLAN_ADMIN_SCREENSHOT_DIR
  if (screenshotDir) mkdirSync(screenshotDir, { recursive: true })
  const bundleDir = path.join(work, 'bundle')
  await build({
    absWorkingDir: root,
    entryPoints: ['tests/browser/login-fixture.tsx'],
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
<title>P2WLAN admin login fixture</title>
<link rel="stylesheet" href="/fixture.css">
</head><body><div id="root"></div><script src="/fixture.js"></script></body></html>`)

  const mime = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8' }
  server = createServer((request, response) => {
    const pathname = new URL(request.url ?? '/', 'http://127.0.0.1').pathname
    const relative = pathname === '/' ? 'index.html' : pathname.slice(1)
    const file = path.join(bundleDir, relative)
    if (!file.startsWith(bundleDir) || !existsSync(file)) {
      response.writeHead(404)
      response.end('not found')
      return
    }
    response.writeHead(200, { 'content-type': mime[path.extname(file)] ?? 'application/octet-stream' })
    response.end(readFileSync(file))
  })
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve))
  const origin = `http://127.0.0.1:${server.address().port}`

  chromeProcess = spawn(chrome, [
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
  chromeProcess.once('error', (error) => { spawnError = error })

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
  await cdp.send('Accessibility.enable')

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
  const pressKey = async (key, code, virtualKeyCode, modifiers = 0) => {
    for (const type of ['keyDown', 'keyUp']) {
      await cdp.send('Input.dispatchKeyEvent', {
        type, key, code, windowsVirtualKeyCode: virtualKeyCode, nativeVirtualKeyCode: virtualKeyCode, modifiers,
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
  const typeInto = async (selector, text) => {
    await evaluate(`document.querySelector(${JSON.stringify(selector)}).focus(); true`)
    await cdp.send('Input.insertText', { text })
  }
  const screenshot = async (name) => {
    if (!screenshotDir) return
    const shot = await cdp.send('Page.captureScreenshot', { format: 'png', fromSurface: true })
    writeFileSync(path.join(screenshotDir, `${name}.png`), Buffer.from(shot.data, 'base64'))
  }
  const waitSelector = (selector, timeout = 10000) =>
    waitFor(() => evaluate(`Boolean(document.querySelector(${JSON.stringify(selector)}))`), timeout)
  const visit = async ({ mode, locale, theme, width = 1280, height = 800, touch = false }) => {
    await cdp.send('Emulation.setTouchEmulationEnabled', { enabled: touch, maxTouchPoints: touch ? 5 : 1 })
    await cdp.send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: touch })
    const query = new URLSearchParams({ mode, locale, theme })
    await cdp.send('Page.navigate', { url: `${origin}/?${query}` })
    await waitSelector('.login-card-v2')
    await evaluate('document.fonts.ready.then(() => true)')
  }
  const innerText = () => evaluate(`document.querySelector('.login-card-v2')?.innerText || ''`)
  const errorText = () => evaluate(`document.querySelector('#admin-token-error')?.textContent || ''`)

  // Real-browser review matrix for the normal token/password forms across
  // locale, theme and width; also saves evidence before any assertion fails.
  for (const mode of ['token', 'password']) {
    for (const locale of ['zh-CN', 'en-US']) {
      for (const theme of ['light', 'dark']) {
        for (const width of [1280, 390]) {
          await visit({ mode, locale, theme, width, height: width === 1280 ? 800 : 844 })
          await screenshot(`admin-login-normal-${mode}-${locale === 'zh-CN' ? 'zh' : 'en'}-${theme}-${width}`)
        }
      }
    }
  }

  // 1. Loading state while /login-methods is pending (up to the page's 5s timeout).
  await visit({ mode: 'loading', locale: 'zh-CN', theme: 'light', width: 1280, height: 800 })
  await screenshot('admin-login-loading-zh-light-1280')
  const loadingZh = await evaluate(`(() => {
    const form = document.querySelector('form.login-card-v2')
    const button = form?.querySelector('button[type="submit"]')
    return {
      busy: form?.getAttribute('aria-busy'),
      disabled: button?.disabled,
      text: form?.innerText || '',
      spinner: Boolean(form?.querySelector('.spinner, [role="progressbar"]')),
    }
  })()`)
  await visit({ mode: 'loading', locale: 'en-US', theme: 'dark', width: 390, height: 844 })
  await screenshot('admin-login-loading-en-dark-390')
  const loadingEn = await evaluate(`(() => {
    const form = document.querySelector('form.login-card-v2')
    const button = form?.querySelector('button[type="submit"]')
    return {
      busy: form?.getAttribute('aria-busy'),
      disabled: button?.disabled,
      text: form?.innerText || '',
      spinner: Boolean(form?.querySelector('.spinner, [role="progressbar"]')),
    }
  })()`)

  // 2. Permission denial (403) and internal failure (500) must be localized,
  // keep a usable retry path, and never show raw server strings.
  await visit({ mode: 'token-403', locale: 'zh-CN', theme: 'light', width: 390, height: 844 })
  await typeInto('#admin-token', '1234567890123456789012345678901234567890')
  await clickSelector('button[type="submit"]')
  await waitSelector('.login-error.visible')
  await screenshot('admin-login-permission-denied-zh-light-390')
  const deniedZh = await errorText()
  const deniedZhRecovery = await evaluate(`(() => {
    const button = document.querySelector('button[type="submit"]')
    const input = document.getElementById('admin-token')
    return { disabled: button?.disabled, invalid: input?.getAttribute('aria-invalid'), value: input?.value?.length }
  })()`)

  await visit({ mode: 'token-403', locale: 'en-US', theme: 'dark', width: 1280, height: 800 })
  await typeInto('#admin-token', '1234567890123456789012345678901234567890')
  await clickSelector('button[type="submit"]')
  await waitSelector('.login-error.visible')
  await screenshot('admin-login-permission-denied-en-dark-1280')
  const deniedEn = await errorText()

  await visit({ mode: 'session-500', locale: 'zh-CN', theme: 'light', width: 1280, height: 800 })
  await typeInto('#admin-username', 'admin')
  await typeInto('#admin-token', 'fixture-password')
  await clickSelector('button[type="submit"]')
  await waitSelector('.login-error.visible')
  await screenshot('admin-login-server-error-zh-light-1280')
  const serverErrorZh = await errorText()

  await visit({ mode: 'session-500', locale: 'en-US', theme: 'dark', width: 390, height: 844 })
  await typeInto('#admin-username', 'admin')
  await typeInto('#admin-token', 'fixture-password')
  await clickSelector('button[type="submit"]')
  await waitSelector('.login-error.visible')
  await screenshot('admin-login-server-error-en-dark-390')
  const serverErrorEn = await errorText()

  // Error recovery: retry after a transient failure reaches the console.
  await visit({ mode: 'token-recover', locale: 'zh-CN', theme: 'light', width: 390, height: 844 })
  await typeInto('#admin-token', '1234567890123456789012345678901234567890')
  await clickSelector('button[type="submit"]')
  await waitSelector('.login-error.visible')
  await screenshot('admin-login-recovery-before-retry-zh-light-390')
  await clickSelector('button[type="submit"]')
  await waitFor(() => evaluate('window.__loginFixture.success === 1'), 5000)
  await screenshot('admin-login-recovery-after-retry-zh-light-390')

  // 3. Keyboard order, autofocus, accessible names, and touch geometry.
  await visit({ mode: 'token', locale: 'en-US', theme: 'light', width: 1280, height: 800 })
  const initialFocus = await evaluate('document.activeElement?.id || document.activeElement?.getAttribute("aria-label") || document.activeElement?.tagName')
  await evaluate(`document.querySelector('#admin-token').focus(); true`)
  await pressKey('Tab', 'Tab', 9)
  const afterTab = await evaluate('document.activeElement?.className || document.activeElement?.id')
  await pressKey('Tab', 'Tab', 9)
  const afterSecondTab = await evaluate('document.activeElement?.className || document.activeElement?.id')
  const ax = await cdp.send('Accessibility.getFullAXTree')
  const buttonNames = ax.nodes
    .filter((node) => node.role?.value === 'button' && !node.ignored)
    .map((node) => node.name?.value ?? '')
  const groupNames = ax.nodes
    .filter((node) => node.role?.value === 'group' && !node.ignored)
    .map((node) => node.name?.value ?? '')

  await visit({ mode: 'token', locale: 'zh-CN', theme: 'light', width: 390, height: 844, touch: true })
  const touchCoarse = await evaluate('matchMedia("(pointer: coarse)").matches')
  const touchTargets = await evaluate(`[...document.querySelectorAll('.theme-switch, .locale-switch button, .token-visibility-button, .login-button')].map((el) => {
    const r = el.getBoundingClientRect()
    return { selector: el.className || el.getAttribute('aria-label'), width: Math.round(r.width), height: Math.round(r.height), label: el.getAttribute('aria-label') || el.title || el.textContent?.trim() }
  })`)
  await screenshot('admin-login-touch-zh-light-390')

  const noHorizontalOverflow = await evaluate('document.documentElement.scrollWidth <= window.innerWidth')

  assert.equal(loadingZh.busy, 'true', 'loading form must expose aria-busy')
  assert.equal(loadingEn.busy, 'true', 'loading form must expose aria-busy in English')
  assert.match(loadingZh.text, /正在检查登录方式/, 'loading state needs visible Chinese progress copy')
  assert.match(loadingEn.text, /Checking sign-in options/, 'loading state needs visible English progress copy')
  assert.ok(loadingZh.spinner && loadingEn.spinner, 'loading state needs a progress indicator')
  assert.ok(loadingZh.disabled && loadingEn.disabled, 'submit stays disabled while login method is loading')

  assert.match(deniedZh, /没有管理控制台权限/, `Chinese 403 must be localized, got ${deniedZh}`)
  assert.doesNotMatch(deniedZh, /admin authentication required|forbidden|permission_denied/i)
  assert.match(deniedEn, /does not have permission to use the admin console/i, `English 403 must be localized, got ${deniedEn}`)
  assert.equal(deniedZhRecovery.disabled, false, 'failed login must re-enable the submit button')
  assert.equal(deniedZhRecovery.invalid, 'false', 'permission denial is not an invalid credential value')
  assert.equal(deniedZhRecovery.value, 40, 'failed login keeps the entered credential for correction/retry')

  assert.match(serverErrorZh, /无法完成登录，请稍后重试/, `Chinese 500 must be localized, got ${serverErrorZh}`)
  assert.match(serverErrorEn, /Sign-in could not be completed. Try again later/, `English 500 must be localized, got ${serverErrorEn}`)
  assert.doesNotMatch(serverErrorZh + serverErrorEn, /unable to start admin session|HTTP 500/i)

  assert.equal(initialFocus, 'admin-token', 'resolved token form must focus its credential field')
  assert.match(afterTab, /token-visibility-button/, 'Tab from the credential field reaches the visibility control')
  assert.ok(afterSecondTab.includes('login-button'), 'Tab then reaches the submit control')
  assert.deepEqual(groupNames, ['Interface language'], `language switch group name: ${JSON.stringify(groupNames)}`)
  assert.ok(buttonNames.includes('Simplified Chinese'), `language switch must expose full Chinese name: ${JSON.stringify(buttonNames)}`)
  assert.ok(buttonNames.includes('English'), `language switch must expose full English name: ${JSON.stringify(buttonNames)}`)
  assert.ok(buttonNames.includes('Show credential'), `credential visibility control name: ${JSON.stringify(buttonNames)}`)
  assert.ok(buttonNames.includes('Open console'), `submit button name: ${JSON.stringify(buttonNames)}`)
  assert.ok(touchCoarse, 'headless touch emulation must expose coarse pointer media query')
  for (const target of touchTargets) {
    assert.ok(target.width >= 44 && target.height >= 44, `touch target ${target.selector} ${target.width}x${target.height}`)
  }
  assert.equal(noHorizontalOverflow, true, 'login page must not overflow horizontally')
})
