import { useEffect, useRef, useState, type CSSProperties } from 'react'

export type DropdownOption = {
  value: string
  label: string
  disabled?: boolean
}

export function Dropdown({
  value,
  options,
  onChange,
  style,
  id,
}: {
  value: string
  options: DropdownOption[]
  onChange: (value: string) => void
  style?: CSSProperties
  id?: string
}) {
  const [open, setOpen] = useState(false)
  const rootRef = useRef<HTMLDivElement>(null)

  useEffect(() => {
    function handleClickOutside(e: MouseEvent) {
      if (rootRef.current && !rootRef.current.contains(e.target as Node)) {
        setOpen(false)
      }
    }
    function handleEscape(e: KeyboardEvent) {
      if (e.key === 'Escape') setOpen(false)
    }
    document.addEventListener('mousedown', handleClickOutside)
    document.addEventListener('keydown', handleEscape)
    return () => {
      document.removeEventListener('mousedown', handleClickOutside)
      document.removeEventListener('keydown', handleEscape)
    }
  }, [])

  const selected = options.find((o) => o.value === value)

  return (
    <div className="alana-dropdown" style={style} ref={rootRef}>
      <button
        type="button"
        id={id}
        className="alana-dropdown-trigger"
        aria-haspopup="listbox"
        aria-expanded={open}
        onClick={() => setOpen((o) => !o)}
      >
        <span>{selected?.label ?? 'Select…'}</span>
        <svg className="alana-dropdown-chevron" width="12" height="8" viewBox="0 0 12 8" fill="none" aria-hidden="true">
          <path d="M1 1l5 5 5-5" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round" />
        </svg>
      </button>
      {open && (
        <div className="alana-dropdown-panel" role="listbox">
          {options.map((opt) => (
            <button
              type="button"
              key={opt.value}
              role="option"
              aria-selected={opt.value === value}
              disabled={opt.disabled}
              className="alana-dropdown-option"
              onClick={() => {
                if (opt.disabled) return
                onChange(opt.value)
                setOpen(false)
              }}
            >
              {opt.label}
            </button>
          ))}
        </div>
      )}
    </div>
  )
}
