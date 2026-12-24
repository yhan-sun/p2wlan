const interactiveSelector = 'button, a[href], input, select, textarea, [role="button"], [contenteditable="true"]'

/**
 * Row-level activation must not fire when the user operates a control inside a
 * cell. Clicks and key presses that originate from an interactive descendant
 * belong to that descendant; only the row itself (or its non-interactive text)
 * starts the row action.
 */
export function eventFromInteractiveDescendant(target: EventTarget | null): boolean {
  const element = target as { closest?: (selector: string) => unknown } | null
  return Boolean(element && typeof element.closest === 'function' && element.closest(interactiveSelector))
}

export function shouldActivateRow(event: {
  target: EventTarget | null
  defaultPrevented?: boolean
}): boolean {
  return !event.defaultPrevented && !eventFromInteractiveDescendant(event.target)
}
