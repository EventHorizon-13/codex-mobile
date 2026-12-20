'use strict';
const { createServer } = require('node:http');
const { WebSocketServer } = require('ws');

const visualReview = process.env.CODEX_VISUAL_REVIEW === '1';
const id = 'test-web-thread';
const instance = 'test-instance';
const cwd = visualReview ? '/fixture/Notes' : '/fixture/project';
const visualDate = new Date();
visualDate.setHours(8, 1, 0, 0);
const thread = {
  id,
  title: visualReview ? '改进笔记搜索与本地历史索引的完整方案讨论' : 'Existing conversation',
  cwd,
  model: 'go:model-a',
  status: { type: 'idle' },
  updatedAt: visualDate.toISOString(),
};
const listedThreads = visualReview ? [
  thread,
  { ...thread, id: 'visual-thread-2', title: 'CarLife 继续分析' },
  { ...thread, id: 'visual-thread-3', title: '关机操作' },
  { ...thread, id: 'visual-thread-4', title: '安装 DeepSeek 联网搜索' },
] : [thread];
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
      '1. **本地化匹配**：用 localizedStandardContains 同时忽略大小写和重音。\n2. **索引范围**：只搜索当前服务器已缓存的会话。\n3. **结果截断**：保留命中片段，并限制每条结果显示的行数。',
      '这套索引同时覆盖已归档会话和 CLI 历史，切换服务器时会清空旧结果。',
      '例如搜索 cafe 也能匹配 Café。',
    ].join('\n\n')),
  ];
}
const models = ['a', 'b'].map((suffix, index) => ({
  id: 'go:model-' + suffix, model: 'go:model-' + suffix, displayName: visualReview ? 'Mock ' + suffix.toUpperCase() : 'Model ' + suffix.toUpperCase(),
  isDefault: index === 0, defaultReasoningEffort: 'medium', supportedReasoningEfforts: ['low', 'medium', 'high'].map(reasoningEffort => ({ reasoningEffort })),
}));

const fixtureCookie = 'fixture_web=' + require('node:crypto').randomUUID();
const nativeSessions = new Map();
const hasBrowserSession = request => String(request.headers.cookie || '').split(/;\s*/).includes(fixtureCookie);

const client = require('node:fs').readFileSync(require('node:path').join(__dirname, 'browser-session.js'));
const counters = new Map();
function trace(step) {
  counters.set(step, (counters.get(step) || 0) + 1);
  console.log(new Date().toISOString(), 'browser fixture:', step, counters.get(step));
}

const http = createServer((request, response) => {
  if (request.method === 'GET' && request.url === '/browser-session.js') {
    trace('script-request');
    return response.writeHead(200, { 'content-type': 'text/javascript; charset=utf-8', 'cache-control': 'no-store' }).end(client);
  }
  const marker = /^\/fixture\/(script-ready|storage-failed|pair-ready|catalog-ready|health-failed)$/.exec(request.url);
  if (request.method === 'POST' && marker) {
    trace(marker[1]);
    return response.writeHead(204).end();
  }
  // Public shell, then same-origin authenticated /health, like bootstrapAuth.
  // Never use the first navigation's Strict cookie to decide sign-in status.
  if (request.method === 'GET' && request.url === '/') {
    trace(hasBrowserSession(request) ? 'shell-with-cookie' : 'shell-without-cookie');
    response.writeHead(200, { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store' });
    response.end(`<!doctype html><html lang="en"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
      <style>
        body{padding:max(40px,env(safe-area-inset-top)) 22px;font:17px system-ui}
        button,input,a{font:inherit;display:block;margin:16px 0;min-height:44px}
        article{height:140vh}
        #drawer,#drawer-overlay{display:none;position:fixed}
        #drawer.open,#drawer-overlay.open{display:block}
        #drawer{inset:16px auto 16px 0;width:72%;z-index:101;padding:18px;background:#fff}
        #drawer-overlay{inset:0;z-index:100;background:#0003}
      </style>
      <title>Web client fixture</title>
      <p>Public Web shell</p>
      <p id="phase">Waiting for browser script</p>
      <form><button disabled>Pair this browser</button></form>
      <main hidden>
        <h1>Paired browser</h1>
        <div id="drawer-overlay"></div>
        <section id="drawer">
          <div id="drawer-projects"><p>Fixture conversation history</p></div>
          <button id="drawer-close" type="button" aria-label="Close browser history">×</button>
          <p id="appearance-check" role="status"></p>
        </section>
        <header id="header"><button id="menu-btn" type="button" aria-label="Open browser history">☰</button></header>
        <div id="msg-input-container"><input aria-label="Draft" placeholder="Draft"></div>
        <label>Attach document<input aria-label="Attach document" type="file" accept="image/*,application/pdf"></label>
        <a target="_blank" href="/details">Conversation details</a>
        <article id="messages">History</article><p>End of history</p>
      </main>
      <script src="/browser-session.js"></script></html>`);
  } else if (request.method === 'GET' && request.url === '/health') {
    const authorized = hasBrowserSession(request);
    trace(authorized ? 'health-ok' : 'health-denied');
    response.writeHead(authorized ? 200 : 401, { 'content-type': 'application/json', 'cache-control': 'no-store' })
      .end(JSON.stringify({ status: authorized ? 'ok' : 'unauthorized' }));
  } else if (request.method === 'GET' && request.url === '/details') {
    response.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
    response.end('<meta name="viewport" content="width=device-width,initial-scale=1"><h1>Opened same-origin page</h1>');
  } else if (request.method === 'POST' && request.url === '/auth/session' &&
      (request.headers['x-auth-token'] === 'testenrollment' || request.headers['x-device-secret'] === 'test-device-secret')) {
    const device = request.headers['x-device-token'];
    if (device === 'fixture-web-device') {
      trace('enrolled');
      response.setHeader('Set-Cookie', fixtureCookie + '; HttpOnly; Max-Age=3600; Path=/; SameSite=Strict');
    } else if (typeof device === 'string' && /^[a-f0-9-]{36}$/i.test(device)) {
      const session = 'codex_session=' + require('node:crypto').randomUUID();
      nativeSessions.set(device, session);
      response.setHeader('Set-Cookie', session + '; HttpOnly; Max-Age=3600; Path=/; SameSite=Strict');
      trace('native-enrolled');
    } else {
      return response.writeHead(400).end();
    }
    response.writeHead(201, { 'content-type': 'application/json' })
      .end(JSON.stringify({ ok: true, deviceSecret: 'test-device-secret' }));
  } else if (request.url === '/healthz') response.end('ok');
  else response.writeHead(401).end();
});
const server = new WebSocketServer({ server: http, path: '/socket.io/' });
http.on('upgrade', request => {
  const isFixtureBrowser = hasBrowserSession(request);
  trace(isFixtureBrowser ? 'browser-upgrade' : 'other-upgrade');
});
http.on('clientError', (_error, socket) => {
  trace('http-client-error');
  socket.destroy();
});
server.on('connection', (socket, request) => {
  trace('socket-connected');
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
      const nativeSession = nativeSessions.get(authorization.deviceToken);
      const allowed = browser ? hasBrowserSession(request) : Boolean(nativeSession)
        && String(request.headers.cookie || '').split(/;\s*/).includes(nativeSession);
      trace(browser ? (allowed ? 'socket-authorized' : 'socket-denied')
        : (allowed ? 'native-socket-authorized' : 'native-socket-denied'));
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
      trace('history-listed');
      send({ threads: listedThreads, nextCursor: null }); break;
    case 'models:read':
      trace(hasBrowserSession(request) ? 'models-read' : 'native-models-read');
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
