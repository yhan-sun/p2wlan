import { useId } from 'react'

/**
 * Refined P2WLAN double-ring brand glyph for compact 24–32px slots.
 * Uses the shared A light/dark brand stops through CSS variables so the
 * original sidebar icon slot carries the brand without overlaying text.
 */
export function P2WlanBrandIcon({ size = 24 }: { size?: number }) {
  const rawId = useId().replace(/[^a-zA-Z0-9_-]/g, '')
  const gradientId = `ui29d-brand-icon-${rawId}`
  return <svg className="ui29d-brand-icon" viewBox="0 0 24 24" width={size} height={size}
    fill="none" aria-hidden="true" focusable="false">
    <defs>
      <linearGradient id={gradientId} x1="2.5" y1="12" x2="21.5" y2="12" gradientUnits="userSpaceOnUse">
        <stop offset="0" className="ui29d-stop-start" />
        <stop offset=".52" className="ui29d-stop-mid" />
        <stop offset="1" className="ui29d-stop-end" />
      </linearGradient>
    </defs>
    <path d="M12 12 C10.1 6.6 5.4 4.1 3.1 8.3 C2.4 9.5 2.4 14.5 3.1 15.7 C5.4 19.9 10.1 17.4 12 12 C13.9 6.6 18.6 4.1 20.9 8.3 C21.6 9.5 21.6 14.5 20.9 15.7 C18.6 19.9 13.9 17.4 12 12 Z"
      stroke={`url(#${gradientId})`} strokeWidth="1.9" strokeLinecap="round" strokeLinejoin="round" />
    {[3.2, 20.8].map((x) => <circle key={x} cx={x} cy="12" r="1.55" className="ui29d-brand-node-fill" />)}
    <circle cx="12" cy="12" r="1.15" className="ui29d-center-dot" />
  </svg>
}
