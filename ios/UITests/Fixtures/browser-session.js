// Served only by the disposable loopback gateway. No automatic enrollment.
(() => {
  'use strict';
  const phase = document.querySelector('#phase');
  const form = document.querySelector('form');
  const pair = form.querySelector('button');
  const main = document.querySelector('main');
  const setPhase = label => { phase.textContent = label; };
  const mark = stage => {
    // Only fixed phase names, never an exception, URL, device ID or request body.
    fetch('/fixture/' + stage, { method: 'POST', credentials: 'omit' }).catch(() => {});
  };
  mark('script-ready');

  const drawer = document.querySelector('#drawer');
  const overlay = document.querySelector('#drawer-overlay');
  const appearanceCheck = document.querySelector('#appearance-check');
  const setDrawer = open => {
    for (const element of [drawer, overlay]) element.classList.toggle('open', open);
    if (!open) return;
    setTimeout(() => {
      const backdrop = getComputedStyle(overlay).backdropFilter;
      const present = document.documentElement.dataset.codexMobileAppearance === 'v1'
        && drawer.getBoundingClientRect().left >= 8
        && /blur\((?:[1-9]\d?)(?:\.\d+)?px\)/.test(backdrop);
      appearanceCheck.textContent = present ? 'App glass stylesheet active' : 'App glass stylesheet missing';
    }, 420);
  };
  document.querySelector('#menu-btn').onclick = () => setDrawer(true);
  document.querySelector('#drawer-close').onclick = () => setDrawer(false);
  overlay.onclick = () => setDrawer(false);

  function connect(deviceToken) {
    setPhase('Checking model catalog');
    form.hidden = true;
    const socket = new WebSocket('ws://' + location.host + '/socket.io/?EIO=4&transport=websocket');
    socket.onmessage = ({ data }) => {
      if (data.startsWith('0')) socket.send('40' + JSON.stringify({ deviceToken }));
      if (data.startsWith('44')) setPhase('Session not authorized');
      if (data.startsWith('42')) {
        const [event, message] = JSON.parse(data.slice(2));
        if (event === 'agent:event' && message.type === 'init') socket.send('421["models:read",{}]');
      }
      if (data.startsWith('431')) {
        const [result] = JSON.parse(data.slice(3));
        if (!result.ok || !result.models.some(model => model.id === 'go:model-a')) {
          setPhase('Invalid catalog');
          return;
        }
        setPhase('Authenticated model catalog');
        main.hidden = false;
        mark('catalog-ready');
      }
    };
    socket.onerror = () => setPhase('WebSocket failed');
  }

  async function checkSession() {
    setPhase('Checking browser session');
    // Do not let a failure to open WebKit storage mask /health diagnostics.
    const health = await fetch('/health', { cache: 'no-store', credentials: 'same-origin' });
    if (!health.ok && health.status !== 401) throw new Error();
    setPhase('Checking device storage');
    let deviceToken;
    try {
      deviceToken = localStorage.getItem('fixture-device');
    } catch {
      setPhase('Device storage unavailable');
      mark('storage-failed');
      return;
    }
    if (!health.ok || !deviceToken) {
      pair.disabled = false;
      setPhase(health.ok ? 'Missing device storage' : deviceToken ? 'Missing session cookie' : 'No stored session');
      mark('pair-ready');
      return;
    }
    connect(deviceToken);
  }

  form.onsubmit = async event => {
    event.preventDefault();
    if (pair.disabled) return;
    pair.disabled = true;
    setPhase('Pairing browser');
    const deviceToken = 'fixture-web-device';
    try {
      const response = await fetch('/auth/session', {
        method: 'POST', credentials: 'same-origin',
        headers: { 'X-Device-Token': deviceToken, 'X-Auth-Token': 'test-enrollment' },
      });
      if (!response.ok) throw new Error();
    } catch {
      setPhase('Enrollment failed');
      return;
    }
    try {
      localStorage.setItem('fixture-device', deviceToken);
    } catch {
      setPhase('Device storage unavailable');
      mark('storage-failed');
      return;
    }
    // As on Web, connect only after explicit sign-in; no extra document navigation.
    connect(deviceToken);
  };
  checkSession().catch(() => { setPhase('Browser check failed'); mark('health-failed'); });
})();
