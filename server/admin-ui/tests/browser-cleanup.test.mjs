import assert from 'node:assert/strict'
import { tmpdir } from 'node:os'
import path from 'node:path'
import test from 'node:test'
import { cleanupBrowserWork } from './browser-cleanup.mjs'

const managedWork = () => path.join(tmpdir(), 'p2wlan-admin-browser-r3d-test')

test('browser cleanup waits for the killed child before removing the temporary profile', async () => {
  const events = []
  let exitCallback
  const child = {
    exitCode: null,
    signalCode: null,
    once(event, callback) {
      if (event === 'exit') exitCallback = callback
    },
    kill(signal) {
      events.push(`kill:${signal}`)
      setTimeout(() => {
        events.push('exit')
        child.signalCode = 'SIGKILL'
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
  const work = managedWork()
  await cleanupBrowserWork({
    child,
    server,
    work,
    warn() {},
    rm(rmWork, options) {
      events.push(`rm:${rmWork}`)
      assert.equal(child.exitCode !== null || child.signalCode !== null, true, 'profile cleanup must wait for Chrome to exit')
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

test('browser cleanup reports only redacted known contention diagnostics after rm retries are exhausted', async () => {
  for (const code of ['ENOTEMPTY', 'EBUSY']) {
    let attempts = 0
    let rmOptions
    const warnings = []
    const work = managedWork()
    await cleanupBrowserWork({
      child: null,
      server: null,
      work,
      warn(message) { warnings.push(message) },
      rm(rmWork, options) {
        attempts++
        rmOptions = options
        throw Object.assign(new Error(`${code}: private path ${rmWork}`), { code })
      },
    })
    assert.equal(attempts, 1)
    assert.equal(rmOptions.recursive, true)
    assert.equal(rmOptions.force, true)
    assert.equal(rmOptions.maxRetries, 5)
    assert.equal(rmOptions.retryDelay, 100)
    assert.equal(warnings.length, 1)
    assert.match(warnings[0], new RegExp(code))
    assert.equal(warnings[0].includes(work), false, 'diagnostic must not expose the filesystem path')
    assert.equal(warnings[0].includes('private path'), false, 'diagnostic must not include the raw rm error')
  }
})

test('browser cleanup rethrows unknown rm errors and does not suppress non-profile path errors', async () => {
  for (const code of ['EACCES', 'EPERM', 'ENOSPC', 'ENOENT']) {
    const warnings = []
    const work = managedWork()
    await assert.rejects(
      cleanupBrowserWork({
        child: null,
        server: null,
        work,
        warn(message) { warnings.push(message) },
        rm() {
          throw Object.assign(new Error(`${code}: synthetic failure at ${work}`), { code })
        },
      }),
      (error) => error.code === code,
    )
    assert.deepEqual(warnings, [])
  }
  const warnings = []
  const unmanaged = path.join(tmpdir(), 'not-a-managed-browser-profile')
  await assert.rejects(
    cleanupBrowserWork({
      child: null,
      server: null,
      work: unmanaged,
      warn(message) { warnings.push(message) },
      rm() {
        throw Object.assign(new Error('ENOTEMPTY: directory not empty'), { code: 'ENOTEMPTY' })
      },
    }),
    (error) => error.code === 'ENOTEMPTY',
  )
  assert.deepEqual(warnings, [])
})

test('browser cleanup does not wait for an already exited child', async () => {
  for (const child of [
    { exitCode: 0, signalCode: null },
    { exitCode: null, signalCode: 'SIGKILL' },
  ]) {
    let waited = false
    let killed = false
    const fakeChild = {
      ...child,
      once() {
        waited = true
        throw new Error('cleanup must not wait for an already exited child')
      },
      kill() {
        killed = true
        throw new Error('cleanup must not signal an already exited child')
      },
    }
    await cleanupBrowserWork({
      child: fakeChild,
      server: null,
      work: managedWork(),
      exitTimeoutMs: 5000,
      warn() {},
      rm() {},
    })
    assert.equal(waited, false)
    assert.equal(killed, false)
  }
})
