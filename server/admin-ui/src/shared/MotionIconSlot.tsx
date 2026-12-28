import type { ReactNode } from 'react'

/** Persistent decoration only. The containing control supplies its accessible name. */
export function MotionIconSlot({ active, icons }: { active: string; icons: Record<string, ReactNode> }) {
  return <span className="motion-icon-slot" aria-hidden="true">
    {Object.entries(icons).map(([name, icon]) => <span key={name} data-visible={active === name}>{icon}</span>)}
  </span>
}
