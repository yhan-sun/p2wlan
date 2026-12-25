import { rmSync } from 'node:fs'

export async function cleanupBrowserWork({ child, server, work, rm = rmSync, exitTimeoutMs = 1000 } = {}) {
  if (child && child.exitCode === null) {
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
  } catch { /* Temporary browser profile cleanup is best effort. */ }
}
