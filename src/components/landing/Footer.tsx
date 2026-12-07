/** One quiet line under the projects. */
export function Footer() {
  return (
    <footer className="home-footer">
      <a href="https://github.com/HeyPortal/open-scrl" target="_blank" rel="noreferrer">Open source</a>
      <span aria-hidden>·</span>
      <span>MIT licensed</span>
      <span aria-hidden>·</span>
      <a href={`${import.meta.env.BASE_URL}licenses/hdr-codecs.txt`} target="_blank" rel="noreferrer">Third-party licenses</a>
      <span aria-hidden>·</span>
      <span>Your files never leave this device</span>
    </footer>
  );
}
