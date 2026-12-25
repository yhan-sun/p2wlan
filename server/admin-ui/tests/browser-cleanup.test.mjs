import assert from 'node:assert/strict'
import test from 'node:test'
import { cleanupBrowserWork } from './browser-cleanup.mjs'

test('browser cleanup waits for the killed child before removing the temporary profile', async () => {
  const events = []
  let exitCallback
  const child = {
    exitCode: null,
    once(event, callback) {
      if (event === 'exit') exitCallback = callback
    },
    kill(signal) {
      events.push(`kill:${signal}`)
      setTimeout(() => {
        events.push('exit')
        child.exitCode = 0
        exitCallback?.()
      }, 20)
    },
  }
  let closed = false
  const server = {
    close(callback) {
      events.push('server.close')
      closed = true
      callback()
    },
  }
  let rmOptions
  await cleanupBrowserWork({
    child,
    server,
    work: '/tmp/r3d-browser-profile',
    rm(work, options) {
      events.push(`rm:${work}`)
      assert.equal(child.exitCode !== null, true, 'profile cleanup must wait for Chrome to exit')
      rmOptions = options
    },
  })
  assert.equal(closed, true)
  assert.equal(events.includes('kill:SIGKILL'), true)
  assert.ok(events.indexOf('exit') < events.findIndex((event) => event.startsWith('rm:')))
  assert.equal(rmOptions.recursive, true)
  assert.equal(rmOptions.force, true)
  assert.equal(rmOptions.maxRetries, 5)
  assert.equal(rmOptions.retryDelay, 100)
})

test('browser cleanup handles a transient ENOTEMPTY profile cleanup failure without failing the test hook', async () => {
  let attempts = 0
  const work = '/tmp/r3d-browser-profile'
  await cleanupBrowserWork({
    child: null,
    server: null,
    work,
    rm() {
      attempts++
      throw Object.assign(new Error('ENOTEMPTY: directory not empty'), { code: 'ENOTEMPTY' })
    },
  })
  assert.equal(attempts, 1)
})
