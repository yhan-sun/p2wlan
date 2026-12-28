import { useEffect, useId, useRef, useState } from 'react'

/**
 * UI-29..37 group-D private admin brand adapter.
 * Gradually replaces the placeholder mark once group A publishes the shared
 * vector API; keeps the double-loop ribbon, fine strands and end nodes from
 * the approved direction and animates once, never as a permanent loop.
 * Offscreen/hidden instances stop and settle; returning never auto-replays.
 */
export function DualLoopRibbon({ className = '', compact = false }: { className?: string; compact?: boolean }) {
  const rawId = useId().replace(/[^a-zA-Z0-9_-]/g, '')
  const gradientId = `ui29d-ribbon-${rawId}`
  const svgRef = useRef<SVGSVGElement>(null)
  const [animate, setAnimate] = useState(false)
  const strands = compact ? 7 : 12
  const loop = 'M230 95 C 166 24, 88 12, 39 95 C 88 178, 166 166, 230 95 C 294 24, 372 12, 421 95 C 372 178, 294 166, 230 95'

  useEffect(() => {
    const node = svgRef.current
    if (!node) return
    if (window.matchMedia('(prefers-reduced-motion: reduce)').matches) return
    const rect = node.getBoundingClientRect()
    const viewportWidth = window.innerWidth || document.documentElement.clientWidth
    const viewportHeight = window.innerHeight || document.documentElement.clientHeight
    const visible = rect.width > 0 && rect.height > 0 && rect.bottom > 0 && rect.top < viewportHeight && rect.right > 0 && rect.left < viewportWidth
    if (!visible) return
    setAnimate(true)
    let observer: IntersectionObserver | undefined
    if (typeof IntersectionObserver !== 'undefined') {
      observer = new IntersectionObserver((entries) => {
        for (const entry of entries) {
          if (!entry.isIntersecting) {
            setAnimate(false)
            observer?.disconnect()
          }
        }
      }, { threshold: 0.01 })
      observer.observe(node)
    }
    return () => observer?.disconnect()
  }, [])

  if (compact) {
    const compactLoop = 'M60 24 C50 10, 26 6, 12 24 C26 42, 50 38, 60 24 C70 10, 94 6, 108 24 C94 42, 70 38, 60 24'
    return <svg ref={svgRef} className={`ui29d-ribbon ui29d-ribbon-compact ${className}`.trim()}
      viewBox="0 0 120 48" fill="none" aria-hidden="true" focusable="false">
      <defs>
        <linearGradient id={gradientId} x1="12" y1="24" x2="108" y2="24" gradientUnits="userSpaceOnUse">
          <stop offset="0" className="ui29d-stop-start" />
          <stop offset=".52" className="ui29d-stop-mid" />
          <stop offset="1" className="ui29d-stop-end" />
        </linearGradient>
      </defs>
      <g>
        {[0, 1, 2].map((index) => {
          const spread = index - 1
          const d = `M60 24 C${50 - spread * 2.5} ${13 - spread * 3}, ${26 - spread * 2.5} ${6 - spread * 3}, 12 24 C${26 - spread * 2.5} ${42 + spread * 3}, ${50 - spread * 2.5} ${35 + spread * 3}, 60 24 C${70 + spread * 2.5} ${13 - spread * 3}, ${94 + spread * 2.5} ${6 - spread * 3}, 108 24 C${94 + spread * 2.5} ${42 + spread * 3}, ${70 + spread * 2.5} ${35 + spread * 3}, 60 24`
          return <path key={index} d={d} stroke={`url(#${gradientId})`} strokeWidth={1.9}
            strokeLinecap="round" strokeLinejoin="round" opacity={index === 1 ? 0.96 : 0.78} />
        })}
      </g>
      <path d={compactLoop} stroke={`url(#${gradientId})`} strokeWidth={3.2} strokeLinecap="round" strokeLinejoin="round" />
      <path className={`ui29d-ribbon-trail${animate ? ' is-animating' : ''}`} d={compactLoop}
        strokeWidth={4.2} strokeLinecap="round" strokeLinejoin="round" onAnimationEnd={() => setAnimate(false)} />
      {[12, 108].map((x) => <g key={x} className="ui29d-node">
        <circle className="ui29d-node-glow" cx={x} cy="24" r="8" opacity=".3" />
        <circle className="ui29d-node-fill" cx={x} cy="24" r="2.9" />
        <circle className="ui29d-node-ring" cx={x} cy="24" r="4.4" strokeWidth={2.2} />
      </g>)}
      <circle className="ui29d-center-dot" cx="60" cy="24" r="2.2" />
      <circle className="ui29d-center-ring" cx="60" cy="24" r="4" strokeWidth="1.2" opacity=".85" />
    </svg>
  }

  return <svg ref={svgRef} className={`ui29d-ribbon ${compact ? 'ui29d-ribbon-compact' : ''} ${className}`.trim()}
    viewBox="0 0 460 190" fill="none" aria-hidden="true" focusable="false">
    <defs>
      <linearGradient id={gradientId} x1="0" y1="0" x2="460" y2="190" gradientUnits="userSpaceOnUse">
        <stop offset="0" className="ui29d-stop-start" />
        <stop offset=".52" className="ui29d-stop-mid" />
        <stop offset="1" className="ui29d-stop-end" />
      </linearGradient>
    </defs>
    <g>
      {Array.from({ length: strands }, (_, index) => {
        const spread = (index / Math.max(1, strands - 1) - 0.5) * 2
        const amp = 70 - Math.abs(spread) * 8
        const d = `M230 95 C ${166 - spread * 12} ${95 - amp}, ${88 - spread * 8} ${95 - amp * 1.12}, 39 95 C ${88 - spread * 8} ${95 + amp * 1.12}, ${166 - spread * 12} ${95 + amp}, 230 95 C ${294 + spread * 12} ${95 - amp}, ${372 + spread * 8} ${95 - amp * 1.12}, 421 95 C ${372 + spread * 8} ${95 + amp * 1.12}, ${294 + spread * 12} ${95 + amp}, 230 95`
        return <path key={index} d={d} stroke={`url(#${gradientId})`} strokeWidth={compact ? 1.15 : 1.3}
          strokeLinecap="round" strokeLinejoin="round" opacity={0.82 - index * 0.045} />
      })}
    </g>
    <path d={loop} stroke={`url(#${gradientId})`} strokeWidth={compact ? 1.7 : 2.1} strokeLinecap="round" strokeLinejoin="round" />
    <path className={`ui29d-ribbon-trail${animate ? ' is-animating' : ''}`} d={loop}
      strokeWidth={compact ? 4.2 : 4.8} strokeLinecap="round" strokeLinejoin="round" onAnimationEnd={() => setAnimate(false)} />
    {[39, 421].map((x) => <g key={x} className="ui29d-node">
      <circle className="ui29d-node-glow" cx={x} cy="95" r={compact ? 9 : 11} opacity=".14" />
      <circle className="ui29d-node-fill" cx={x} cy="95" r={compact ? 3.2 : 3.8} />
      <circle className="ui29d-node-ring" cx={x} cy="95" r={compact ? 6.2 : 7.4} strokeWidth={compact ? 1.8 : 2.2} />
    </g>)}
    <circle className="ui29d-center-dot" cx="230" cy="95" r={compact ? 2.8 : 3.4} />
    <circle className="ui29d-center-ring" cx="230" cy="95" r={compact ? 6 : 7.5} strokeWidth="1" opacity=".7" />
  </svg>
}
