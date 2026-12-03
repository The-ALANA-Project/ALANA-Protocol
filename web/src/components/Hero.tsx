import { Link } from 'react-router-dom'

// Matches the real site's photo-hero pattern (e.g. the About page): full-bleed background image,
// a left-to-right dark gradient for text legibility, content in the same max-width container as
// the header/footer. Their homepage hero uses an abstract animated gradient instead of a photo —
// this is modeled on their photo-hero variant since we're using an actual image.
export function Hero({
  imageUrl,
  heading,
  subtext,
  buttonLabel,
  buttonTo,
}: {
  imageUrl: string
  heading: string
  subtext: string
  buttonLabel?: string
  buttonTo?: string
}) {
  return (
    <section className="alana-hero">
      <img src={imageUrl} alt="" className="alana-hero-image" />
      <div className="alana-hero-overlay" />
      <div className="alana-hero-content">
        <div className="alana-hero-inner">
          <div className="alana-hero-text">
            <h1 className="alana-hero-heading">{heading}</h1>
            <p className="alana-hero-subtext">{subtext}</p>
            {buttonLabel && buttonTo && (
              <Link className="alana-button" style={{ width: 'auto', textDecoration: 'none' }} to={buttonTo}>
                {buttonLabel}
              </Link>
            )}
          </div>
        </div>
      </div>
    </section>
  )
}
