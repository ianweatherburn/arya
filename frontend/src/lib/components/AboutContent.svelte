<script>
  // Version, what's new, and credits. Shown by AboutModal (tap the version
  // in the title bar) and by the About tab in Settings.
  import { RELEASES, SERVICES, SOURCE_URL } from '../about.js';
  const appVersion = __APP_VERSION__;
  const [latest, ...earlier] = RELEASES;
</script>

<div class="about">
  <div class="hero">
    <img src="/favicon.svg" alt="" width="52" height="52" />
    <div>
      <div class="name">Arya</div>
      <div class="tagline">Media server artwork manager</div>
      <div class="muted">Version {appVersion}</div>
    </div>
  </div>

  <h3>What's new in {latest.version}</h3>
  <ul>
    {#each latest.changes as c}<li>{c}</li>{/each}
  </ul>
  {#if earlier.length}
    <details>
      <summary>Earlier releases</summary>
      {#each earlier as r (r.version)}
        <div class="rel">{r.version} <span class="tertiary">{r.date}</span></div>
        <ul>
          {#each r.changes as c}<li>{c}</li>{/each}
        </ul>
      {/each}
    </details>
  {/if}

  <h3>Credits</h3>
  <div class="tmdb-credit">
    <a href="https://www.themoviedb.org" target="_blank" rel="noopener noreferrer">
      <img src="/tmdb-logo.svg" alt="TMDB" width="180" height="15" />
    </a>
    <p>This product uses the TMDB API but is not endorsed or certified by TMDB.</p>
  </div>
  <div class="services">
    {#each SERVICES as s (s.name)}
      <a class="service" href={s.url} target="_blank" rel="noopener noreferrer">
        <span class="source-badge {s.badge}">{s.name}</span>
        <span class="text">{s.text}</span>
        <span class="host tertiary">{s.url.replace(/^https:\/\/(www\.)?/, '')}</span>
      </a>
    {/each}
  </div>
  <h3>Licence</h3>
  <p class="licence">Free software under the AGPL-3.0 licence.
    <a href={SOURCE_URL} target="_blank" rel="noopener noreferrer">Source code</a></p>
  <p class="note tertiary">Independent project, not affiliated with any of these services. Names, logos and artwork
    belong to their owners.</p>
</div>

<style>
  .hero { display: flex; align-items: center; gap: 14px; }
  .hero img { display: block; border-radius: 12px; }
  .tagline { font-size: 13px; }
  .name { font-size: 18px; font-weight: 600; }
  h3 {
    font-size: 12px; text-transform: uppercase; letter-spacing: 0.05em;
    color: var(--text-secondary); margin: 22px 0 8px; font-weight: 600;
  }
  ul { margin: 0; padding-left: 18px; font-size: 13px; line-height: 1.5; }
  li { margin: 5px 0; }
  details { margin-top: 10px; font-size: 13px; }
  summary { cursor: pointer; color: var(--text-secondary); }
  .rel { font-weight: 600; margin: 12px 0 2px; }
  .rel span { font-weight: 400; margin-left: 4px; }
  .tmdb-credit { background: var(--bg); border: 1px solid var(--border-subtle); border-radius: var(--radius); padding: 14px; }
  .tmdb-credit a { display: inline-flex; }
  .tmdb-credit img { display: block; max-width: 100%; height: auto; }
  .tmdb-credit p { margin: 10px 0 0; font-size: 13px; }
  .services { display: flex; flex-direction: column; margin-top: 6px; }
  .service {
    display: grid; grid-template-columns: 112px minmax(0, 1fr) auto; align-items: center; gap: 12px;
    padding: 10px 4px; border-bottom: 1px solid var(--border-subtle);
    color: var(--text); text-decoration: none; font-size: 13px;
  }
  .service:last-child { border-bottom: none; }
  .service .source-badge { justify-self: start; }
  .host { font-size: 12px; }
  @media (hover: hover) { .service:hover .host { color: var(--text); text-decoration: underline; } }
  .licence { font-size: 13px; margin: 0; }
  .licence a { color: var(--accent-text); margin-left: 4px; }
  .note { font-size: 12px; margin: 10px 0 4px; line-height: 1.45; }
  @media (max-width: 640px) {
    .service { grid-template-columns: minmax(0, 1fr) auto; row-gap: 4px; }
    .service .text { grid-column: 1 / -1; grid-row: 2; }
  }
</style>
