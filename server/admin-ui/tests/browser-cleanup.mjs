import { rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'

const TEMP_PROFILE_PREFIX = 'p2wlan-admin-browser-'
const CONTENTION_CODES = new Set(['ENOTEMPTY', 'EBUSY'])

function isManagedTemporaryProfile(work) {
  if (typeof work !== 'string' || work === '') return false
  const resolved = path.resolve(work)
  return path.dirname(resolved) === path.resolve(tmpdir())
    && path.basename(resolved).startsWith(TEMP_PROFILE_PREFIX)
}

function contentionCode(work, error) {
  if (!isManagedTemporaryProfile(work) || !error || typeof error !== 'object') return null
  return typeof error.code === 'string' && CONTENTION_CODES.has(error.code) ? error.code : null
}

export async function cleanupBrowserWork({
  child,
  server,
  work,
  rm = rmSync,
  exitTimeoutMs = 1000,
  warn = console.warn,
} = {}) {
  if (child && child.exitCode == null && child.signalCode == null) {
    const exited = new Promise((resolve) => child.once('exit', resolve))
    try { child.kill('SIGKILL') } catch { /* Already exited. */ }
    let timer
    try {
      await Promise.race([
        exited,
        new Promise((resolve) => { timer = setTimeout(resolve, exitTimeoutMs) }),
      ])
    } finally {
      clearTimeout(timer)
    }
  }
  if (server) await new Promise((resolve) => server.close(resolve))
  try {
    rm(work, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 })
  } catch (error) {
    const code = contentionCode(work, error)
    if (code) {
      warn(`browser cleanup: temporary profile contention after bounded retries (${code})`)
      return
    }
    throw error
  }
}
