import { useState, type ReactNode } from 'react'

export function Accordion({
  title,
  children,
  defaultOpen = false,
}: {
  title: string
  children: ReactNode
  defaultOpen?: boolean
}) {
  const [open, setOpen] = useState(defaultOpen)

  return (
    <div className="alana-accordion">
      <button
        type="button"
        className="alana-accordion-trigger"
        onClick={() => setOpen((o) => !o)}
        aria-expanded={open}
      >
        <span>{title}</span>
        <span className="alana-accordion-icon">{open ? '−' : '+'}</span>
      </button>
      {open && <div className="alana-accordion-content">{children}</div>}
    </div>
  )
}
