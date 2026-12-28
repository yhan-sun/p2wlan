import assert from 'node:assert/strict'
import { readFileSync, readdirSync, statSync } from 'node:fs'
import path from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'
import {
  ACCOUNT_COLORS,
  ACCOUNT_INK_MIX,
  ACCOUNT_THEME_TEXT,
  accountInkColor,
  mixSrgb,
} from '../src/colors.ts'
import { eventFromInteractiveDescendant, shouldActivateRow } from '../src/rowActivation.ts'

const root = fileURLToPath(new URL('..', import.meta.url))
const read = (file) => readFileSync(path.join(root, file), 'utf8')

function color(hex) {
  const clean = hex.replace('#', '')
  const full = clean.length === 3 ? clean.split('').map((value) => value + value).join('') : clean
  return [0, 2, 4].map((offset) => Number.parseInt(full.slice(offset, offset + 2), 16))
}

function luminance(rgb) {
  const linear = rgb.map((value) => {
    const channel = value / 255
    return channel <= 0.04045 ? channel / 12.92 : ((channel + 0.055) / 1.055) ** 2.4
  })
  return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
}

function contrast(left, right) {
  const a = luminance(color(left))
  const b = luminance(color(right))
  return (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05)
}

function tint(hex, surface, alpha) {
  const foreground = color(hex)
  const background = color(surface)
  return `#${foreground.map((value, index) => Math.round(value * alpha + background[index] * (1 - alpha)).toString(16).padStart(2, '0')).join('')}`
}

function parseThemeBlock(css, selector) {
  const escaped = selector.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
  const match = css.match(new RegExp(`${escaped}\\s*\\{([\\s\\S]*?)\\n\\}`))
  assert.ok(match, `missing ${selector} block`)
  return Object.fromEntries([...match[1].matchAll(/(--[a-z0-9-]+)\s*:\s*([^;]+);/g)].map((entry) => [entry[1], entry[2].trim()]))
}

const foundation = read('src/styles/design-system.css')
const lightTokens = parseThemeBlock(foundation, ':root')
const darkTokens = parseThemeBlock(foundation, ":root[data-theme='dark']")
const legacyTokens = parseThemeBlock(read('src/styles/integration.css'), ":root, :root[data-theme='dark']")

test('account ink keeps all 24 decoration colors AA-readable in both themes', () => {
  assert.equal(ACCOUNT_COLORS.length, 24)
  assert.equal(ACCOUNT_INK_MIX, 0.45)
  assert.match(foundation, /--account-ink: color-mix\(in srgb, var\(--account-mark-color, var\(--console-text\)\) 45%, var\(--console-text\)\)/)
  for (const [theme, surface, text, softSurface] of [
    ['light', lightTokens['--console-surface-solid'], ACCOUNT_THEME_TEXT.light, lightTokens['--console-surface-subtle']],
    ['dark', darkTokens['--console-surface-solid'], ACCOUNT_THEME_TEXT.dark, darkTokens['--console-surface-raised']],
  ]) {
    assert.equal(text, theme === 'light' ? lightTokens['--console-text'] : darkTokens['--console-text'])
    for (const decoration of ACCOUNT_COLORS) {
      const ink = accountInkColor(decoration, theme)
      assert.equal(ink, mixSrgb(decoration, text, 0.45))
      assert.ok(contrast(ink, surface) >= 4.5, `${theme} ${decoration} on surface ${contrast(ink, surface).toFixed(2)}`)
      assert.ok(contrast(ink, softSurface) >= 4.5, `${theme} ${decoration} on subtle surface ${contrast(ink, softSurface).toFixed(2)}`)
      const tinted = tint(decoration, surface, 0.08)
      assert.ok(contrast(ink, tinted) >= 4.5, `${theme} ${decoration} on 8% tint ${contrast(ink, tinted).toFixed(2)}`)
    }
  }
})

test('console brand and status tokens align with the shared Flutter semantics', () => {
  for (const [tokens, theme] of [[lightTokens, 'light'], [darkTokens, 'dark']]) {
    const expected = theme === 'light'
      ? {
          '--console-accent': '#196c57',
          '--console-success': '#21644e',
          '--console-warning': '#81531e',
          '--console-danger': '#9a3c31',
        }
      : {
          '--console-accent': '#65c5a6',
          '--console-success': '#81d7b8',
          '--console-warning': '#f0c180',
          '--console-danger': '#f0a399',
        }
    for (const [token, value] of Object.entries(expected)) {
      assert.equal(tokens[token], value, `${theme} ${token}`)
    }
    for (const [surfaceToken, surface] of [
      ['--console-surface-solid', tokens['--console-surface-solid']],
      ['--console-bg', tokens['--console-bg']],
      ['--console-surface-subtle', tokens['--console-surface-subtle']],
    ]) {
      for (const ink of ['--console-text', '--console-text-soft', '--console-text-muted', '--console-accent', '--console-success', '--console-warning', '--console-danger']) {
        assert.ok(contrast(tokens[ink], surface) >= 4.5, `${theme} ${ink} on ${surfaceToken}: ${contrast(tokens[ink], surface).toFixed(2)}`)
      }
    }
    for (const [ink, soft] of [
      ['--console-accent', '--console-accent-soft'],
      ['--console-success', '--console-success-soft'],
      ['--console-warning', '--console-warning-soft'],
      ['--console-danger', '--console-danger-soft'],
    ]) {
      assert.ok(contrast(tokens[ink], tokens[soft]) >= 4.5, `${theme} ${ink} on ${soft}: ${contrast(tokens[ink], tokens[soft]).toFixed(2)}`)
    }
  }
})

test('design-system owns raw tokens; legacy sheets only alias them', () => {
  const styles = read('src/styles/styles.css')
  const theme = read('src/styles/theme.css')
  assert.doesNotMatch(styles, /--bg\s*:/, 'styles.css must not redeclare foundation tokens')
  assert.doesNotMatch(styles, /--text\s*:/, 'styles.css must not redeclare foundation tokens')
  assert.doesNotMatch(theme, /--bg\s*:/, 'theme.css must not redeclare foundation tokens')
  assert.doesNotMatch(theme, /--text\s*:/, 'theme.css must not redeclare foundation tokens')
  assert.equal(legacyTokens['--bg'], 'var(--console-bg)')
  assert.equal(legacyTokens['--text'], 'var(--console-text)')
  assert.equal(legacyTokens['--accent'], 'var(--console-accent)')
  assert.equal(legacyTokens['--surface-hover'], 'var(--console-surface-subtle)')
  assert.equal(legacyTokens['--green'], 'var(--success-text)')
  const cssFiles = readdirSync(path.join(root, 'src/styles')).filter((name) => name.endsWith('.css'))
  const allCss = cssFiles.map((name) => read(`src/styles/${name}`)).join('\n')
  const definitions = new Set([...allCss.matchAll(/(--[a-z0-9-]+)\s*:/g)].map((match) => match[1]))
  const used = new Set([...allCss.matchAll(/var\((--[a-z0-9-]+)/g)].map((match) => match[1]))
  const dynamic = new Set(['--account-mark-color', '--topology-mobile-height', '--sidebar-width', '--sidebar-collapsed-width'])
  const missing = [...used].filter((name) => !definitions.has(name) && !dynamic.has(name))
  assert.deepEqual(missing, [], `undefined CSS variables: ${missing.join(', ')}`)
})

test('topology geometry shadows and motion come from dedicated tokens', () => {
  assert.equal(lightTokens['--topology-node-radius'], '12px')
  assert.equal(lightTokens['--topology-node-transition'], 'opacity 150ms ease, box-shadow 150ms ease')
  assert.ok(lightTokens['--topology-node-shadow'])
  assert.ok(darkTokens['--topology-node-shadow'])
  assert.equal(darkTokens['--topology-node-text'], 'var(--console-text)')
  const source = read('src/features/relationships/TopologyCanvas.tsx')
  assert.match(source, /borderRadius: 'var\(--topology-node-radius/)
  assert.match(source, /boxShadow: node\.focus[\s\S]*--topology-node-shadow-focus/)
  assert.match(source, /transition: 'var\(--topology-node-transition\)'/)
  assert.doesNotMatch(source, /transition: 'opacity 150ms ease, box-shadow 150ms ease'/)
  assert.doesNotMatch(source, /borderRadius: 12,/)
})

test('row activation ignores controls nested in a row or cell', () => {
  const target = (tag) => ({ closest: () => (tag === 'row' ? null : { tag }) })
  assert.equal(eventFromInteractiveDescendant(target('row')), false)
  assert.equal(eventFromInteractiveDescendant(target('button')), true)
  assert.equal(eventFromInteractiveDescendant(null), false)
  assert.equal(shouldActivateRow({ target: target('row') }), true)
  assert.equal(shouldActivateRow({ target: target('button') }), false)
  assert.equal(shouldActivateRow({ target: target('row'), defaultPrevented: true }), false)
  for (const file of ['src/shared/console.tsx', 'src/features/connections/ConnectionsPage.tsx']) {
    assert.match(read(file), /shouldActivateRow\(event\)/, `${file} must guard row activation`)
  }
  assert.match(read('src/features/connections/ConnectionsPage.tsx'), /onKeyDown=\{\(event\) => \{\s*if \(\(event\.key === 'Enter' \|\| event\.key === ' '\) && shouldActivateRow\(event\)\)/)
  assert.match(read('src/shared/console.tsx'), /role="button" tabIndex=\{0\} className="data-mobile-card clickable"/)
})
