// Matches the real site's Footer.tsx structure (border-top, header-width container, mono
// copyright text) — no legal-page links since those pages don't exist in this prototype.
export function Footer() {
  return (
    <footer className="alana-footer">
      <div className="alana-footer-inner">
        <span className="alana-footer-copyright">
          © 2026{' '}
          <a href="https://the-alana-project.xyz/" target="_blank" rel="noopener noreferrer">
            The ALANA Project
          </a>
        </span>
      </div>
    </footer>
  )
}
