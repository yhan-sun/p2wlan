import { createRoot } from 'react-dom/client'
import '../../src/styles/app.css'
import { LoginPage } from '../../src/features/auth/LoginPage'
import { setLocale } from '../../src/i18n'
import { setTheme } from '../../src/theme'

declare global {
  interface Window {
    __loginFixture: { success: number }
  }
}

window.__loginFixture = { success: 0 }

const params = new URLSearchParams(location.search)
const mode = params.get('mode') ?? 'token'
const locale = params.get('locale') === 'en-US' ? 'en-US' : 'zh-CN'
const theme = params.get('theme') === 'dark' ? 'dark' : 'light'
setLocale(locale)
setTheme(theme)
document.documentElement.lang = locale

const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })

const abortable = <T,>(promise: Promise<T>, signal?: AbortSignal | null) =>
  new Promise<T>((resolve, reject) => {
    if (signal?.aborted) {
      reject(new DOMException('Aborted', 'AbortError'))
      return
    }
    signal?.addEventListener(
      'abort',
      () => reject(new DOMException('Aborted', 'AbortError')),
      { once: true },
    )
    promise.then(resolve, reject)
  })

let attempts = 0
window.fetch = async (input, init) => {
  const raw = typeof input === 'string'
    ? input
    : input instanceof Request
      ? input.url
      : input.toString()
  const url = new URL(raw, location.origin)
  const signal = init?.signal
  if (url.pathname === '/admin/api/v1/login-methods') {
    if (mode === 'loading') {
      // Keep the login-method check pending until the page's own five-second
      // abort timeout, so the loading state is observable.
      return abortable(new Promise<never>(() => {}), signal)
    }
    return json(200, {
      password: mode === 'password' || mode === 'session-500' || mode === 'session-recover',
    })
  }
  if (url.pathname === '/admin/api/v1/runtime') {
    if (mode === 'token-403') {
      return json(403, { error: 'admin authentication required', code: 'permission_denied' })
    }
    if (mode === 'token-recover') {
      attempts += 1
      if (attempts === 1) {
        return json(403, { error: 'admin authentication required', code: 'permission_denied' })
      }
      return json(200, {})
    }
    return json(200, {})
  }
  if (url.pathname === '/admin/api/v1/session') {
    if (mode === 'session-500') {
      return json(500, { error: 'unable to start admin session' })
    }
    if (mode === 'session-recover') {
      attempts += 1
      if (attempts === 1) return json(500, { error: 'unable to start admin session' })
      return json(200, { access_token: 'fixture-session-token' })
    }
    return json(200, { access_token: 'fixture-session-token' })
  }
  return json(404, { error: 'not found' })
}

createRoot(document.getElementById('root')!).render(
  <LoginPage onSuccess={() => { window.__loginFixture.success += 1 }} />,
)
