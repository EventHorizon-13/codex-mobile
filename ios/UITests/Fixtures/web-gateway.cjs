'use strict';
const { createServer } = require('node:http');
const { WebSocketServer } = require('ws');

const visualReview = process.env.CODEX_VISUAL_REVIEW === '1';
const id = 'test-web-thread';
const instance = 'test-instance';
const cwd = visualReview ? '/fixture/Notes' : '/fixture/project';
const thread = { id, title: visualReview ? '改进笔记搜索' : 'Existing conversation', cwd, model: 'go:model-a', status: { type: 'idle' } };
const user = (key, text) => ({ id: key, type: 'userMessage', content: [{ type: 'text', text }] });
const assistant = (key, text) => ({ id: key, type: 'agentMessage', text });
const turns = [{
  id: 'recent', status: 'completed', items: [user('question', 'Previous question'),
    assistant('answer', 'The Web history is shared.\n\n## Complete reply\n\nFinal paragraph from the previous reply.')],
}];
// Opt-in synthetic content for the visual check. Keep other fixture data unchanged.
if (visualReview) {
  turns[0].items = [
    user('question', '如何让搜索忽略大小写和重音符号？'),
    assistant('answer', [
      '可以直接用 Foundation 的本地化搜索，不用先把整段文字转成小写。',
      '## 筛选笔记',
      '```swift\nlet matches = notes.filter {\n    $0.title.localizedStandardContains(query)\n}\n```',
      '例如搜索 cafe 也能匹配 Café。',
    ].join('\n\n')),
  ];
}
const models = ['a', 'b'].map((suffix, index) => ({
  id: 'go:model-' + suffix, model: 'go:model-' + suffix, displayName: visualReview ? 'Mock ' + suffix.toUpperCase() : 'Model ' + suffix.toUpperCase(),
  isDefault: index === 0, defaultReasoningEffort: 'medium', supportedReasoningEfforts: ['low', 'medium', 'high'].map(reasoningEffort => ({ reasoningEffort })),
}));

const fixtureCookie = 'fixture_web=' + require('node:crypto').randomUUID();
const hasBrowserSession = request => String(request.headers.cookie || '').split(/;\s*/).includes(fixtureCookie);

const http = createServer((request, response) => {
  // Public shell, then same-origin authenticated /health, like bootstrapAuth.
  // Never use the first navigation's Strict cookie to decide sign-in status.
  if (request.method === 'GET' && request.url === '/') {
    console.log('browser fixture: public shell; navigation cookie present:', hasBrowserSession(request));
    response.writeHead(200, { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store' });
    response.end(`<!doctype html><html lang="en"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
      <style>body{padding:max(40px,env(safe-area-inset-top)) 22px;font:17px system-ui}button,input,a{font:inherit;display:block;margin:16px 0;min-height:44px}article{height:140vh}</style>
      <title>Web client fixture</title>
      <p id="phase">Checking browser session</p>
      <form hidden><button>Pair this browser</button></form>
      <main hidden>
        <h1>Paired browser</h1>
        <input aria-label="Draft" placeholder="Draft">
        <label>Attach document<input aria-label="Attach document" type="file" accept="image/*,application/pdf"></label>
        <a target="_blank" href="/details">Conversation details</a>
        <article>History</article><p>End of history</p>
      </main>
      <script>
        const form = document.querySelector('form');
        const phase = document.querySelector('#phase');
        async function checkSession() {
          const deviceToken = localStorage.getItem('fixture-device');
          const health = await fetch('/health', { cache:'no-store', credentials:'same-origin' });
          if (!health.ok || !deviceToken) {
            phase.textContent = health.ok ? 'Missing device storage'
              : deviceToken ? 'Missing session cookie' : 'No stored session';
            form.hidden = false;
            return;
          }
          phase.textContent = 'Checking model catalog';
          const socket = new WebSocket('ws://' + location.host + '/socket.io/?EIO=4&transport=websocket');
          socket.onmessage = ({ data }) => {
            if (data.startsWith('0')) socket.send('40' + JSON.stringify({ deviceToken }));
            if (data.startsWith('40')) socket.send('421["models:read",{}]');
            if (data.startsWith('44')) phase.textContent = 'Session not authorized';
            if (data.startsWith('431')) {
              const [result] = JSON.parse(data.slice(3));
              if (!result.ok || !result.models.some(model => model.id === 'go:model-a')) return;
              phase.textContent = 'Authenticated model catalog';
              document.querySelector('main').hidden = false;
            }
          };
          socket.onerror = () => { phase.textContent = 'WebSocket failed'; };
        }
        checkSession().catch(() => { phase.textContent = 'Browser check failed'; });
        form.onsubmit = async e => {
          e.preventDefault();
          const deviceToken = 'fixture-web-device';
          const response = await fetch('/auth/session', { method:'POST', headers:{ 'X-Device-Token':deviceToken, 'X-Auth-Token':'test-enrollment' } });
          if (!response.ok) return;
          localStorage.setItem('fixture-device', deviceToken);
          location.reload();
        };
      </script></html>`);
  } else if (request.method === 'GET' && request.url === '/health') {
    const authorized = hasBrowserSession(request);
    console.log('browser fixture: same-origin health authorized:', authorized);
    response.writeHead(authorized ? 200 : 401, { 'content-type': 'application/json', 'cache-control': 'no-store' })
      .end(JSON.stringify({ status: authorized ? 'ok' : 'unauthorized' }));
  } else if (request.method === 'GET' && request.url === '/details') {
    response.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
    response.end('<meta name="viewport" content="width=device-width,initial-scale=1"><h1>Opened same-origin page</h1>');
  } else if (request.method === 'POST' && request.url === '/auth/session' &&
      (request.headers['x-auth-token'] === 'test-enrollment' || request.headers['x-device-secret'] === 'test-device-secret')) {
    if (request.headers['x-device-token'] === 'fixture-web-device') {
      console.log('browser fixture: explicit enrollment');
      response.setHeader('Set-Cookie', fixtureCookie + '; HttpOnly; Max-Age=3600; Path=/; SameSite=Strict');
    }
    response.writeHead(201, { 'content-type': 'application/json' })
      .end(JSON.stringify({ ok: true, sessionToken: 'test-session', deviceSecret: 'test-device-secret' }));
  } else if (request.url === '/healthz') response.end('ok');
  else response.writeHead(401).end();
});
const server = new WebSocketServer({ server: http, path: '/socket.io/' });
server.on('connection', (socket, request) => {
  let sequence = 0;
  let authenticated = false;
  const event = (type, payload, target = true) => socket.send('42' + JSON.stringify(['agent:event', {
    type, payload, seq: ++sequence, epoch: 'fixture',
    sessionId: target ? id : null, instanceId: target ? instance : null,
  }]));
  socket.send('0' + JSON.stringify({ sid: 'fixture', upgrades: [], pingInterval: 25000, pingTimeout: 20000 }));
  socket.on('message', raw => {
    const packet = String(raw);
    if (packet.startsWith('40')) {
      const authorization = JSON.parse(packet.slice(2));
      const browser = authorization.deviceToken === 'fixture-web-device';
      const allowed = browser ? hasBrowserSession(request) : authorization.sessionToken === 'test-session' && !!authorization.deviceToken;
      if (browser) console.log('browser fixture: Socket.IO authorized:', allowed);
      if (!allowed) {
        socket.send('44{"message":"unauthorized"}');
        return;
      }
      authenticated = true;
      socket.send('40{"sid":"fixture"}');
      event('init', { cwd, workDirs: [cwd] }, false);
      return;
    }
    if (!authenticated) return;
    const match = /^42(\d+)(\[.*\])$/s.exec(packet);
    if (!match) return;
    const [, ack, body] = match;
    const [method, payload] = JSON.parse(body);
    const send = result => socket.send('43' + ack + JSON.stringify([{ ok: true, ...result }]));
    switch (method) {
    case 'thread:list':
      send({ threads: [thread], nextCursor: null }); break;
    case 'models:read':
      if (hasBrowserSession(request)) console.log('browser fixture: authenticated models:read');
      send({ models }); break;
    case 'thread:history':
      send({ thread: { ...thread, turns: payload.cursor
        ? [{ id: 'older', status: 'completed', items: [assistant('older-answer', 'Earlier message from Web.')] }]
        : turns },
        nextCursor: payload.cursor || visualReview ? null : 'earlier-page' });
      break;
    case 'thread:select':
      send({ instanceId: instance, threadId: id, cwd });
      event('init', { cwd });
      break;
    case 'user:message':
      send({ threadId: id, instanceId: instance, receipt: { turnId: 'turn-2', state: 'started' } });
      event('status', { busy: true, turnId: 'turn-2' });
      event('user_message', { text: payload.text });
      event('text_delta', { text: 'Selected model: ' + (payload.turn?.model || 'default') });
      event('text_delta', { text: '\n\nReasoning: ' + (payload.turn?.effort || 'default') });
      event('usage', { tokenUsage: { last: { totalTokens: 2400 }, modelContextWindow: 16000 } });
      event('status', { busy: false });
      break;
    case 'session-settings:read':
      send({ effective: { sandboxPolicy: { type: 'workspaceWrite' }, approvalPolicy: 'on-request' } });
      break;
    default:
      socket.send('43' + ack + JSON.stringify([{ ok: false, error: 'Unexpected fixture event: ' + method }]));
    }
  });
});
http.listen(49162, '127.0.0.1');
