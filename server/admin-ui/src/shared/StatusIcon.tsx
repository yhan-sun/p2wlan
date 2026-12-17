import type { SVGProps } from 'react'

// Outline paths adapted from @icon-park/svg 1.4.2 (Apache-2.0).
// License and attribution: assets/iconpark/ at the repository root.
const paths = {
  "arrow-right": [
    "M41.9999 24H5.99994",
    "M30 12L42 24L30 36"
  ],
  "attention": [
    "M24 44C29.5228 44 34.5228 41.7614 38.1421 38.1421C41.7614 34.5228 44 29.5228 44 24C44 18.4772 41.7614 13.4772 38.1421 9.85786C34.5228 6.23858 29.5228 4 24 4C18.4772 4 13.4772 6.23858 9.85786 9.85786C6.23858 13.4772 4 18.4772 4 24C4 29.5228 6.23858 34.5228 9.85786 38.1421C13.4772 41.7614 18.4772 44 24 44Z",
    "M24 37C25.3807 37 26.5 35.8807 26.5 34.5C26.5 33.1193 25.3807 32 24 32C22.6193 32 21.5 33.1193 21.5 34.5C21.5 35.8807 22.6193 37 24 37Z",
    "M24 12V28"
  ],
  "path-direct": [
    "M24.7073 9.56521L9.85801 24.4145C6.34329 27.9292 6.34329 33.6277 9.85801 37.1424V37.1424C13.3727 40.6571 19.0712 40.6571 22.5859 37.1424L40.2636 19.4647C42.6067 17.1216 42.6067 13.3226 40.2636 10.9794V10.9794C37.9205 8.63628 34.1215 8.63628 31.7783 10.9794L14.1007 28.6571C12.9291 29.8287 12.9291 31.7282 14.1007 32.8997V32.8997C15.2722 34.0713 17.1717 34.0713 18.3433 32.8997L33.1925 18.0505"
  ],
  "path-relay": [
    "M39 34L44 39L39 44",
    "M8 12C10.2091 12 12 10.2091 12 8C12 5.79086 10.2091 4 8 4C5.79086 4 4 5.79086 4 8C4 10.2091 5.79086 12 8 12Z",
    "M12 8L20 8C22.2091 8 24 9.79086 24 12V35C24 37.2091 25.7909 39 28 39H44"
  ],
  "path-unavailable": [
    "M32 15H42C43.1046 15 44 15.8954 44 17V31C44 32.1046 43.1046 33 42 33H32",
    "M17 15H6C4.89543 15 4 15.8954 4 17V31C4 32.1046 4.89543 33 6 33H17",
    "M24 6V42",
    "M12 24H16",
    "M32 24H36"
  ],
  "path-probing": [
    "M4 24C4 35.0457 12.9543 44 24 44V44C35.0457 44 44 35.0457 44 24C44 12.9543 35.0457 4 24 4",
    "M36 24C36 17.3726 30.6274 12 24 12C17.3726 12 12 17.3726 12 24C12 30.6274 17.3726 36 24 36V36"
  ]
} as const
type StatusIconName = keyof typeof paths

export function StatusIcon({ name, size = 14, ...props }: SVGProps<SVGSVGElement> & { name: StatusIconName; size?: number }) {
  return <svg width={size} height={size} viewBox="0 0 48 48" fill="none" stroke="currentColor" strokeWidth={4} strokeLinecap="round" strokeLinejoin="round" aria-hidden="true" focusable="false" {...props}>
    {paths[name].map((path, index) => name === 'attention' && index === 1
      ? <path key={path} d={path} fill="currentColor" stroke="none" />
      : <path key={path} d={path} />)}
  </svg>
}

export function DirectionIcon({ size }: { size?: number }) {
  return <><StatusIcon name="arrow-right" size={size} className="direction-icon" /><span className="sr-only"> → </span></>
}
