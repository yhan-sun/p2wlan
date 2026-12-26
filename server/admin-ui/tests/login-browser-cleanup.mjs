import { existsSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'

const WORK_PREFIX = 'p2wlan-admin-login-'
const CONTENTION_CODES = new Set(['ENOTEMPTY', 'EBUSY', 'EPERM'])

export function isManagedAdminLoginWork(work) {
  if (typeof work !== 'string' || work === '') return false
  const resolved = path.resolve(work)
  return path.dirname(resolved) === path.resolve(tmpdir())
    && path.basename(resolved).startsWith(WORK_PREFIX)
}

function waitForChildExit(child, timeoutMs) {
  if (child.exitCode !== null || child.signalCode !== null) return Promise.resolve(true)
  return new Promise((resolve) => {
    let settled = false
    let timer
    const finish = (exited) => {
      if (settled) return
      settled = true
      if (timer) clearTimeout(timer)
      child.removeListener('exit', onExit)
      resolve(exited)
    }
    const onExit = () => finish(true)
    child.once('exit', onExit)
    timer = setTimeout(
      () => finish(child.exitCode !== null || child.signalCode !== null),
      timeoutMs,
    )
  })
}

async function stopManagedChild(child, { termTimeoutMs, killTimeoutMs }) {
  if (!child) return
  if (child.exitCode !== null || child.signalCode !== null) return
  let lastKillError
  try {
    child.kill('SIGTERM')
  } catch (error) {
    lastKillError = error
  }
  if (await waitForChildExit(child, termTimeoutMs)) return
  if (child.exitCode !== null || child.signalCode !== null) return
  try {
    child.kill('SIGKILL')
  } catch (error) {
    lastKillError = error
  }
  if (await waitForChildExit(child, killTimeoutMs)) return
  const error = new Error(
    `managed browser child did not exit within ${termTimeoutMs + killTimeoutMs}ms after SIGTERM/SIGKILL`,
  )
  if (lastKillError) error.cause = lastKillError
  throw error
}

function closeServer(server, timeoutMs) {
  if (!server || server.listening === false) return Promise.resolve()
  return new Promise((resolve, reject) => {
    let settled = false
    let timer
    const finish = (error) => {
      if (settled) return
      settled = true
      clearTimeout(timer)
      if (error) reject(error)
      else resolve()
    }
    timer = setTimeout(() => {
      try {
        server.closeAllConnections?.()
      } catch (error) {
        finish(error)
        return
      }
      finish(new Error(`HTTP test server did not close within ${timeoutMs}ms`))
    }, timeoutMs)
    try {
      server.close((error) => {
        if (error && error.code !== 'ERR_SERVER_NOT_RUNNING') finish(error)
        else finish()
      })
    } catch (error) {
      finish(error)
    }
  })
}

async function removeManagedWork(work, { rm, attempts, delayMs }) {
  if (!isManagedAdminLoginWork(work)) {
    throw new Error('refusing to clean an unmanaged admin login test work directory')
  }
  let used = 0
  let lastError
  while (used < attempts) {
    used += 1
    try {
      rm(work, { recursive: true, force: true, maxRetries: 0 })
      if (existsSync(work)) {
        lastError = new Error('admin login test work directory remains after removal')
        break
      }
      return
    } catch (error) {
      lastError = error
      const retryable = error && typeof error === 'object'
        && CONTENTION_CODES.has(error.code)
      if (!retryable || used >= attempts) break
      await new Promise((resolve) => setTimeout(resolve, delayMs))
    }
  }
  const code = lastError && typeof lastError === 'object' && lastError.code
    ? ` (${lastError.code})`
    : ''
  const error = new Error(
    `admin login browser work cleanup failed after ${used} attempt(s)${code}`,
  )
  if (lastError) error.cause = lastError
  throw error
}

export async function cleanupBrowserTestWork({
  child,
  server,
  cdp,
  work,
  childError,
  termTimeoutMs = 1000,
  killTimeoutMs = 3000,
  serverTimeoutMs = 3000,
  rmAttempts = 20,
  rmDelayMs = 100,
  rm = rmSync,
} = {}) {
  const errors = []
  if (childError) {
    errors.push(new Error(
      `managed browser child error: ${childError.message ?? String(childError)}`,
      { cause: childError },
    ))
  }
  if (cdp) {
    try {
      cdp.close()
    } catch (error) {
      errors.push(new Error('CDP connection close failed', { cause: error }))
    }
  }
  try {
    await stopManagedChild(child, { termTimeoutMs, killTimeoutMs })
  } catch (error) {
    errors.push(error)
  }
  try {
    await closeServer(server, serverTimeoutMs)
  } catch (error) {
    errors.push(error)
  }
  if (work != null) {
    try {
      await removeManagedWork(work, { rm, attempts: rmAttempts, delayMs: rmDelayMs })
    } catch (error) {
      errors.push(error)
    }
  }
  if (errors.length === 1) throw errors[0]
  if (errors.length > 1) {
    throw new AggregateError(errors, 'admin login browser cleanup failed')
  }
}
