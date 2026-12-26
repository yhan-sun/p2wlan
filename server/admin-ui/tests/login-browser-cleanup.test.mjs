import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { EventEmitter } from 'node:events'
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import test from 'node:test'
import { pathToFileURL } from 'node:url'
import {
  cleanupBrowserTestWork,
  isManagedAdminLoginWork,
} from './login-browser-cleanup.mjs'

const helperUrl = pathToFileURL(
  path.resolve('tests/login-browser-cleanup.mjs'),
).href

function createWork(t) {
  const work = mkdtempSync(path.join(tmpdir(), 'p2wlan-admin-login-regression-'))
  const profile = path.join(work, 'profile', 'Default')
  mkdirSync(profile, { recursive: true })
  writeFileSync(path.join(profile, 'Preferences'), '{}')
  t.after(() => rmSync(work, { recursive: true, force: true }))
  return work
}

function fakeChild({ exitOn = ['SIGKILL'], delayMs = 20 } = {}) {
  const child = new EventEmitter()
  child.exitCode = null
  child.signalCode = null
  child.signals = []
  child.kill = (signal) => {
    child.signals.push(signal)
    if (!exitOn.includes(signal)) return true
    setTimeout(() => {
      if (child.signalCode !== null) return
      child.signalCode = signal
      child.emit('exit', signal, 0)
    }, delayMs)
    return true
  }
  return child
}

test('cleanup waits for actual child exit and retries transient profile contention', async (t) => {
  const work = createWork(t)
  const events = []
  const child = fakeChild({ exitOn: ['SIGKILL'], delayMs: 30 })
  const kill = child.kill
  child.kill = (signal) => {
    events.push(`kill:${signal}`)
    return kill(signal)
  }
  child.on('exit', () => events.push('exit'))
  let attempts = 0
  const rm = (target, options) => {
    attempts += 1
    events.push(`rm:${attempts}`)
    assert.equal(child.signalCode, 'SIGKILL', 'profile cleanup must wait for Chrome to exit')
    if (attempts <= 2) {
      throw Object.assign(new Error('ENOTEMPTY: synthetic profile contention'), { code: 'ENOTEMPTY' })
    }
    rmSync(target, options)
  }

  await cleanupBrowserTestWork({
    work,
    child,
    rm,
    termTimeoutMs: 10,
    killTimeoutMs: 300,
    rmAttempts: 5,
    rmDelayMs: 1,
  })

  assert.deepEqual(child.signals, ['SIGTERM', 'SIGKILL'])
  assert.equal(attempts, 3)
  assert.equal(existsSync(work), false)
  assert.ok(events.indexOf('exit') < events.findIndex((event) => event.startsWith('rm:')))
})

test('cleanup retries a bounded number of times then fails explicitly instead of swallowing', async (t) => {
  const work = createWork(t)
  let attempts = 0
  await assert.rejects(
    cleanupBrowserTestWork({
      work,
      rmAttempts: 3,
      rmDelayMs: 1,
      rm() {
        attempts += 1
        throw Object.assign(new Error('ENOTEMPTY: synthetic profile contention'), { code: 'ENOTEMPTY' })
      },
    }),
    (error) => {
      assert.match(error.message, /cleanup failed after 3 attempt\(s\) \(ENOTEMPTY\)/)
      assert.equal(error.cause?.code, 'ENOTEMPTY')
      return true
    },
  )
  assert.equal(attempts, 3)
  assert.equal(existsSync(work), true)

  let nonRetryableAttempts = 0
  await assert.rejects(
    cleanupBrowserTestWork({
      work,
      rmAttempts: 4,
      rmDelayMs: 1,
      rm() {
        nonRetryableAttempts += 1
        throw Object.assign(new Error('EACCES: synthetic failure'), { code: 'EACCES' })
      },
    }),
    (error) => {
      assert.match(error.message, /cleanup failed after 1 attempt\(s\) \(EACCES\)/)
      assert.equal(error.cause?.code, 'EACCES')
      return true
    },
  )
  assert.equal(nonRetryableAttempts, 1)
  assert.equal(existsSync(work), true)
})

test('cleanup bounds the child exit wait and still reports the failure explicitly', async (t) => {
  const work = createWork(t)
  const child = fakeChild({ exitOn: [] })
  const started = Date.now()
  await assert.rejects(
    cleanupBrowserTestWork({
      work,
      child,
      termTimeoutMs: 15,
      killTimeoutMs: 20,
      rmAttempts: 1,
      rmDelayMs: 1,
    }),
    (error) => {
      assert.match(error.message, /managed browser child did not exit within 35ms/)
      return true
    },
  )
  assert.deepEqual(child.signals, ['SIGTERM', 'SIGKILL'])
  assert.ok(Date.now() - started < 1000, 'bounded cleanup must not hang')
  assert.equal(existsSync(work), false, 'cleanup still removes the work directory after child timeout')
})

test('cleanup handles early failure resources and refuses unmanaged work paths', async (t) => {
  const work = createWork(t)
  await cleanupBrowserTestWork({ work })
  assert.equal(existsSync(work), false)

  const unmanaged = mkdtempSync(path.join(tmpdir(), 'not-managed-admin-login-'))
  t.after(() => rmSync(unmanaged, { recursive: true, force: true }))
  await assert.rejects(
    cleanupBrowserTestWork({ work: unmanaged }),
    /refusing to clean an unmanaged admin login test work directory/,
  )
  assert.equal(existsSync(unmanaged), true)
  assert.equal(isManagedAdminLoginWork(work), true)
  assert.equal(isManagedAdminLoginWork(unmanaged), false)
})

test('t.after cleanup runs after an early setup failure before browser start', async (t) => {
  const outer = mkdtempSync(path.join(tmpdir(), 'p2wlan-admin-login-harness-'))
  t.after(() => rmSync(outer, { recursive: true, force: true }))
  const marker = `p2wlan-admin-login-early-${process.pid}-${Date.now()}`
  const work = path.join(tmpdir(), marker)
  const testFile = path.join(outer, 'early.test.mjs')
  writeFileSync(testFile, `import { mkdtempSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import test from 'node:test'
import { cleanupBrowserTestWork } from ${JSON.stringify(helperUrl)}
let work
test('early failure', async (t) => {
  t.after(async () => { await cleanupBrowserTestWork({ work }) })
  work = mkdtempSync(path.join(tmpdir(), ${JSON.stringify(marker)}))
  throw new Error('early setup failure')
})
`)
  const childEnv = { ...process.env }
  delete childEnv.NODE_TEST_CONTEXT
  const result = spawnSync(process.execPath, ['--test', testFile], {
    encoding: 'utf8',
    timeout: 10000,
    env: childEnv,
  })
  assert.notEqual(result.status, 0, 'the synthetic early failure must fail')
  assert.match(result.stdout + result.stderr, /early setup failure/)
  assert.equal(existsSync(work), false, 't.after must remove work left by an early setup failure')
})

test('cleanup aggregates explicit child, CDP and filesystem errors without swallowing them', async (t) => {
  const work = createWork(t)
  await assert.rejects(
    cleanupBrowserTestWork({
      work,
      cdp: { close() { throw new Error('socket close failed') } },
      childError: new Error('spawn ENOENT'),
      rmAttempts: 2,
      rmDelayMs: 1,
      rm() {
        throw Object.assign(new Error('EBUSY: synthetic contention'), { code: 'EBUSY' })
      },
    }),
    (error) => {
      assert.ok(error instanceof AggregateError)
      const messages = error.errors.map((entry) => entry.message).join('\n')
      assert.match(messages, /managed browser child error: spawn ENOENT/)
      assert.match(messages, /CDP connection close failed/)
      assert.match(messages, /cleanup failed after 2 attempt\(s\) \(EBUSY\)/)
      return true
    },
  )
  assert.equal(existsSync(work), true)
})
