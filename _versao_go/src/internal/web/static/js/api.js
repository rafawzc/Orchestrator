// Cliente da API local. Toda escrita leva X-Orch: 1 (proteção anti-CSRF do servidor).
export class ApiError extends Error {
  constructor(message, status) {
    super(message);
    this.name = 'ApiError';
    this.status = status;
  }
}

// A sessão vem de um cookie definido ao abrir a janela pelo orchestrator.exe.
// Qualquer 401 significa sessão inválida: quem registrar aqui decide o que mostrar.
let unauthorizedHandler = null;
export function onUnauthorized(fn) {
  unauthorizedHandler = fn;
}

const NETWORK_MESSAGE = 'Não foi possível falar com o orquestrador. Ele ainda está aberto?';

function toQuery(params) {
  const qs = new URLSearchParams();
  for (const [key, value] of Object.entries(params || {})) {
    if (value !== '' && value !== null && value !== undefined) qs.set(key, String(value));
  }
  const text = qs.toString();
  return text ? `?${text}` : '';
}

async function request(method, path, { body, form, query } = {}) {
  const headers = {};
  const init = { method, headers };
  if (method !== 'GET') headers['X-Orch'] = '1';
  if (form) {
    init.body = form;
  } else if (body !== undefined) {
    headers['Content-Type'] = 'application/json';
    init.body = JSON.stringify(body);
  }
  let res;
  try {
    res = await fetch(path + toQuery(query), init);
  } catch {
    throw new ApiError(NETWORK_MESSAGE, 0);
  }
  let data = null;
  try {
    data = await res.json();
  } catch {
    data = null;
  }
  if (res.status === 401) {
    if (unauthorizedHandler) unauthorizedHandler();
    throw new ApiError('Sessão inválida.', 401);
  }
  if (!res.ok) {
    const message = data && typeof data.error === 'string' ? data.error : `Erro ${res.status} ao falar com o orquestrador.`;
    throw new ApiError(message, res.status);
  }
  return data;
}

const enc = encodeURIComponent;

export const api = {
  overview: (days = 7) => request('GET', '/api/overview', { query: { days } }),
  system: () => request('GET', '/api/system'),
  saveSystem: (hourlyCost) => request('PUT', '/api/system/settings', { body: { hourly_cost: hourlyCost } }),
  shutdown: () => request('POST', '/api/shutdown'),
  bots: () => request('GET', '/api/bots'),
  refreshBots: () => request('POST', '/api/bots/refresh'),
  botAction: (id, action) => request('POST', `/api/bots/${enc(id)}/${action}`),
  saveBotSettings: (id, settings) => request('PUT', `/api/bots/${enc(id)}/settings`, { body: settings }),
  executions: (query) => request('GET', '/api/executions', { query }),
  // since = último id de log já recebido; o servidor devolve só os mais novos.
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
  upload: (bot, file) => {
    const form = new FormData();
    form.append('file', file);
    return request('POST', `/api/handoff/${enc(bot)}/upload`, { form });
  },
  moveFile: (bot, from, to, name) => request('POST', `/api/handoff/${enc(bot)}/move`, { body: { from, to, name } }),
};
