export const ACCOUNT_COLORS = [
  '#2563eb', '#7c3aed', '#0891b2', '#059669', '#d97706', '#db2777',
  '#4f46e5', '#0f766e', '#9333ea', '#c2410c', '#0369a1', '#be123c',
  '#1d4ed8', '#6d28d9', '#0e7490', '#047857', '#b45309', '#be185d',
  '#4338ca', '#115e59', '#7e22ce', '#9a3412', '#075985', '#9f1239',
]

/**
 * Returns a stable, high-contrast account color. The palette is intentionally
 * bounded instead of generating arbitrary RGB values so labels remain legible
 * on both the topology canvas and white table surfaces.
 */
function accountHash(id?: string): number {
  if (!id) return 0
  let hash = 2166136261
  for (let i = 0; i < id.length; i += 1) {
    hash ^= id.charCodeAt(i)
    hash = Math.imul(hash, 16777619)
  }
  return hash >>> 0
}

export function accountColor(id?: string): string {
  if (!id) return '#64748b'
  return ACCOUNT_COLORS[accountHash(id) % ACCOUNT_COLORS.length]
}

export function accountIdentity(id?: string): { color: string; code: string } {
  if (!id) return { color: '#64748b', code: '--' }
  const hash = accountHash(id)
  // Color is intentionally bounded for contrast. The independent six-character base36 code
  // is the second visual channel, so two accounts that share one of the 24
  // colors are still distinguishable in the graph and legend.
  const code = (hash % 2176782336).toString(36).toUpperCase().padStart(6, '0')
  return { color: ACCOUNT_COLORS[hash % ACCOUNT_COLORS.length], code }
}

/**
 * Text/icon color derived from an account's decorative color.
 *
 * The 24 decoration colors are chosen for marks and map geometry; several are
 * too light for 10–12 px labels on a white surface (or too dark on the dark
 * console). Mixing 45% of the account color with the resolved console text
 * color keeps the hue signal while reaching AA contrast in both themes.
 * Keep this ratio in sync with `--account-ink` in design-system.css; tests
 * verify every palette entry against the real theme surfaces.
 */
export const ACCOUNT_INK_MIX = 0.45
export const ACCOUNT_THEME_TEXT = { light: '#182e30', dark: '#ecf5f3' } as const

export function mixSrgb(hex: string, other: string, amount: number): string {
  const normalize = (value: string) => {
    const clean = value.replace('#', '')
    return [Number.parseInt(clean.slice(0, 2), 16), Number.parseInt(clean.slice(2, 4), 16), Number.parseInt(clean.slice(4, 6), 16)]
  }
  const a = normalize(hex)
  const b = normalize(other)
  const channel = (index: number) => Math.round(a[index] * amount + b[index] * (1 - amount))
  return `#${[0, 1, 2].map((index) => channel(index).toString(16).padStart(2, '0')).join('')}`
}

export function accountInkColor(color: string, theme: 'light' | 'dark'): string {
  return mixSrgb(color, ACCOUNT_THEME_TEXT[theme], ACCOUNT_INK_MIX)
}

export function colorWithAlpha(hex: string, alpha: number): string {
  const normalized = hex.replace('#', '')
  if (normalized.length !== 6) return hex
  const value = Number.parseInt(normalized, 16)
  const r = (value >> 16) & 255
  const g = (value >> 8) & 255
  const b = value & 255
  return `rgba(${r}, ${g}, ${b}, ${alpha})`
}
