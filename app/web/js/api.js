// Cliente da ponte UI -> AutoHotkey (WebView2). Cada chamada vira uma mensagem
// {kind:"req", id, method, path, query, body}; a resposta {kind:"res", id, status, body}
// resolve a Promise com o corpo ou rejeita com ApiError quando status >= 400.
export class ApiError extends Error {
  constructor(message, status, details) {
    super(message);
    this.name = 'ApiError';
    this.status = status;
    this.details = Array.isArray(details) ? details : [];
  }
}

export const TIMEOUT_MS = 15000;
export const MAX_UPLOAD_BYTES = 10 * 1024 * 1024;
const NO_BRIDGE_MESSAGE = 'A ponte com o Orchestrator não está disponível. Abra pelo atalho "Abrir Orchestrator".';
const TIMEOUT_MESSAGE = 'O Orchestrator não respondeu a tempo. Ele ainda está aberto?';

const pending = new Map();
let nextId = 1;
let listening = false;

export const getWebview = () => (window.chrome && window.chrome.webview) || null;

// O host pode postar JSON já como objeto ou como texto; aceita os dois.
export function parseMessage(data) {
  if (typeof data === 'string') {
    try {
      return JSON.parse(data);
    } catch {
      return null;
    }
  }
  return data && typeof data === 'object' ? data : null;
}

function errorText(msg) {
  const body = msg.body;
  if (body && typeof body.error === 'string' && body.error) return body.error;
  return `Erro ${msg.status} ao falar com o Orchestrator.`;
}

function onMessage(ev) {
  const msg = parseMessage(ev.data);
  if (!msg || msg.kind !== 'res') return;
  const entry = pending.get(msg.id);
  if (!entry) return;
  pending.delete(msg.id);
  clearTimeout(entry.timer);
  if (Number(msg.status) >= 400) entry.reject(new ApiError(errorText(msg), Number(msg.status), msg.body && msg.body.details));
  else entry.resolve(msg.body === undefined ? null : msg.body);
}

function listen(webview) {
  if (listening) return;
  webview.addEventListener('message', onMessage);
  listening = true;
}

function cleanQuery(params) {
  const out = {};
  for (const [key, value] of Object.entries(params || {})) {
    if (value !== '' && value !== null && value !== undefined) out[key] = value;
  }
  return out;
}

function request(method, path, { body, query } = {}) {
  return new Promise((resolve, reject) => {
    const webview = getWebview();
    if (!webview) {
      reject(new ApiError(NO_BRIDGE_MESSAGE, 0));
      return;
    }
    listen(webview);
    const id = nextId++;
    const timer = setTimeout(() => {
      pending.delete(id);
      reject(new ApiError(TIMEOUT_MESSAGE, 0));
    }, TIMEOUT_MS);
    pending.set(id, { resolve, reject, timer });
    try {
      webview.postMessage({ kind: 'req', id, method, path, query: cleanQuery(query), body: body === undefined ? null : body });
    } catch {
      pending.delete(id);
      clearTimeout(timer);
      reject(new ApiError(NO_BRIDGE_MESSAGE, 0));
    }
  });
}

function readBase64(file) {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onerror = () => reject(new ApiError('Não foi possível ler o arquivo.', 0));
    reader.onload = () => {
      const text = String(reader.result);
      resolve(text.slice(text.indexOf(',') + 1));
    };
    reader.readAsDataURL(file);
  });
}

const enc = encodeURIComponent;

export const api = {
  overview: (days = 7) => request('GET', '/api/overview', { query: { days } }),
  system: () => request('GET', '/api/system'),
  saveSystem: (hourlyCost) => request('PUT', '/api/system/settings', { body: { hourly_cost: hourlyCost } }),
  shutdown: () => request('POST', '/api/shutdown'),
  hideWindow: () => request('POST', '/api/window/hide'),
  setWindowTheme: (theme, effective) => request('PUT', '/api/window/theme', { body: { theme, effective } }),
  bots: () => request('GET', '/api/bots'),
  refreshBots: () => request('POST', '/api/bots/refresh'),
  botAction: (id, action) => request('POST', `/api/bots/${enc(id)}/${action}`),
  saveBotSettings: (id, settings) => request('PUT', `/api/bots/${enc(id)}/settings`, { body: settings }),
  // Configurações do bot (schema em bot.json > settings). Segredos voltam só como {has_value:true}.
  getConfig: (id) => request('GET', `/api/bots/${enc(id)}/config`),
  putConfig: (id, values) => request('PUT', `/api/bots/${enc(id)}/config`, { body: { values } }),
  executions: (query) => request('GET', '/api/executions', { query }),
  // since = último id de log já recebido; o host devolve só os mais novos.
  logs: (query) => request('GET', '/api/logs', { query }),
  alerts: () => request('GET', '/api/alerts'),
  ackAlert: (id) => request('POST', `/api/alerts/${enc(id)}/ack`),
  ackAllAlerts: () => request('POST', '/api/alerts/ack-all'),
  chains: () => request('GET', '/api/chains'),
  createChain: (chain) => request('POST', '/api/chains', { body: chain }),
  updateChain: (id, chain) => request('PUT', `/api/chains/${enc(id)}`, { body: chain }),
  deleteChain: (id) => request('DELETE', `/api/chains/${enc(id)}`),
  runChain: (id) => request('POST', `/api/chains/${enc(id)}/run`),
  chainRuns: (query) => request('GET', '/api/chain-runs', { query }),
  handoff: (bot) => request('GET', `/api/handoff/${enc(bot)}`),
  upload: async (bot, file) => {
    if (file.size > MAX_UPLOAD_BYTES) throw new ApiError('O arquivo passa do limite de 10 MB.', 413);
    const base64 = await readBase64(file);
    return request('POST', `/api/handoff/${enc(bot)}/upload`, { body: { name: file.name, base64 } });
  },
  // Painel de bot (protocolo 2). Ver docs/BOT-PANEL.md.
  panel: (id) => request('GET', `/api/bots/${enc(id)}/panel`),
  closePanel: (id) => request('DELETE', `/api/bots/${enc(id)}/panel`),
  command: (id, name, args) => request('POST', `/api/bots/${enc(id)}/commands`, { body: { name, args: args || {} } }),
  answerPrompt: (id, promptId, answer) => request('POST', `/api/bots/${enc(id)}/prompts/${enc(promptId)}`, { body: { answer: Boolean(answer) } }),
  copyText: (text) => request('POST', '/api/clipboard', { body: { text } }),
  moveFile: (bot, from, to, name) => request('POST', `/api/handoff/${enc(bot)}/move`, { body: { from, to, name } }),
};
