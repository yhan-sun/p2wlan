import assert from 'node:assert/strict'
import { createRequire } from 'node:module'
import test from 'node:test'
import { build } from 'esbuild'
import { createElement } from 'react'
import { renderToStaticMarkup } from 'react-dom/server'

const require = createRequire(import.meta.url)
const compiled = await build({
  entryPoints: ['src/shared/MotionIconSlot.tsx'], bundle: true, write: false,
  platform: 'node', format: 'cjs', external: ['react', 'react-dom'],
})
const exported = { exports: {} }
new Function('module', 'exports', 'require', compiled.outputFiles[0].text)(exported, exported.exports, require)
const { MotionIconSlot } = exported.exports

test('icon transitions retain every decorative glyph but mark only the current one visible', () => {
  const icons = { system: 'Monitor', light: 'Sun', dark: 'Moon' }
  for (const active of Object.keys(icons)) {
    const html = renderToStaticMarkup(createElement(MotionIconSlot, { active, icons }))
    assert.match(html, /class="motion-icon-slot" aria-hidden="true"/)
    assert.equal((html.match(/data-visible="true"/g) || []).length, 1)
    assert.equal((html.match(/data-visible="false"/g) || []).length, 2)
    assert.match(html, new RegExp(`data-visible="true">${icons[active]}</span>`))
    for (const icon of Object.values(icons)) assert.ok(html.includes(icon))
  }
})
