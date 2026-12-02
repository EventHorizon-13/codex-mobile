# Liquid Glass Web UI

Glisse 1.0.2 and React are bundled locally by `npm ci`. To rebuild after editing the UI source, run `npm run build:ui`. The server delivers the bundle from the existing origin and uses the existing Content Security Policy. A missing or stalled bundle leaves the original controls available. The build fails explicitly on errors and publishes the bundle only after it has been written in full.

The browser app owns Socket.IO, approvals, the transcript, attachment selection, drafts and settings. One React root adds Glisse controls to the existing shell. The toolbar and sidebar use their Glisse counterparts, the composer uses Glisse Glass and Buttons, and session settings uses Select, SegmentedControl and Switch. The workspace uses a Modal and segmented navigation. Existing delayed actions and native content appear inside Glisse Sheet, Modal or Dialog. Each overlay tracks its own visibility. No observer watches the transcript or its streaming updates.

The transcript scrolls under the navigation while insets keep the first and last messages clear. Chromium can refract the live backdrop under the glass. WebKit samples a same-origin decorative image for the effect. Message text, code, and tool results stay on regular reading surfaces. System reduced transparency and reduced motion preferences are respected. The visual viewport drives the shell height and the composer maintains a 16 px input size for Safari.

```sh
npm ci
npm run build:ui
npx playwright install chromium webkit
npm run test:ci
npm audit --omit=dev
```

Playwright uses `scripts/mock-server.js`. Use iPhone Safari and an installed PWA to verify the real keyboard, safe areas, installation and push notifications. Playwright WebKit exercises the browser engine and does not emulate the iOS keyboard or home-screen integration.

## iOS conversation refinement

The follow-up adopts the classic ChatGPT iOS conversation layout: black/white canvas, individual menu and grouped new/more controls, title and project in two lines, round user bubbles and send/stop controls, plus at the left of the composer, and a circular jump button. Navigation and composer have independent normal-flow layout boxes to prevent the overlapping transcript text seen in the previous UI. Real Codex controls remain; no fake microphone or voice functionality is introduced. This is a visual target, not a verified pixel-perfect recreation. Validate against a screenshot of the specific target ChatGPT build on iPhone before release.
