# Liquid Glass Web shell (feature branch)

Glisse 1.0.2 supplies the real optical material through React islands. Existing native DOM elements, listeners, accessibility, authentication, approvals, transcript rendering, PWA push, and backend protocol are retained. The first pass covers the header, composer, drawer and sheets. Native controls are deliberately retained rather than replaced wholesale with React controls.

```sh
npm install --package-lock-only --ignore-scripts
npm ci
npm run build:ui
npm run test:e2e -- e2e/liquid-glass.spec.js
```

The first command resolves registry integrity metadata for the new pinned dependencies; the lockfile additions in this development branch have not yet been verified against the registry. Commit the npm-generated lock before merging.

The bundle is served from the same origin, built during postinstall, and never loaded from a CDN. The decorative background is a local SVG, not a copy of messages or files. Glisse respects the platform reduced-transparency preference and renders its opaque fallback. The old native shell stays usable if the generated bundle cannot load. Test Chromium and WebKit light and dark themes, keyboard layout, drawer and sheets, and reduced transparency before merging.

No real Codex invocation is needed: use the existing mock-backed Playwright configuration. Do not deploy to production until npm installation and browser regression tests have passed.
