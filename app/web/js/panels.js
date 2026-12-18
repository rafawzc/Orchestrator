// Sessões de painel de bot, fora das telas: sobrevivem à navegação entre páginas.
// Alimentadas pelo evento "panel" (ordenado por seq) e pela foto GET /api/bots/{id}/panel
// quando há lacuna, resync ou reconexão. Dado de painel é dado real (classe B do contrato):
// fica só em memória desta página, nunca em localStorage/sessionStorage.
import { api } from './api.js';
import { subscribe, onStatus } from './events.js';
import { state, on, botName } from './state.js';
import { toast, confirmDialog } from './ui.js';
import { newSession, applySnapshot, clearPanel, applyEvent, tableKeys, effectiveState, stateInfo } from './panel-logic.js';

const MAX_RESYNC_LOOPS = 5;
const END_WAIT_MS = 20000;
const END_POLL_MS = 500;
const END_REFRESH_EVERY = 4;

const sessions = new Map(); // botId -> sessão (a ordem de inserção é a ordem das abas)
const dismissed = new Set(); // abas fechadas cujo painel o /api/bots ainda pode listar por um instante
const listListeners = new Set();
const promptAborts = new Map(); // "bot/promptId" -> AbortController
let promptChain = Promise.resolve();
let initialized = false;

const botOf = (id) => state.bots.find((b) => b.id === id) || null;

function bindUi(s) {
  const bot = botOf(s.botId);
  s.ui = (bot && bot.ui) || null;
  s.tableKeys = tableKeys(s.ui);
}

function ensure(botId) {
  let s = sessions.get(botId);
  if (!s) {
    s = Object.assign(newSession(botId), { ui: null, listeners: new Set(), queue: [], fetching: null, again: false, loadError: null, promptsShown: new Set() });
    sessions.set(botId, s);
    bindUi(s);
    notifyList();
  }
  return s;
}

function notify(s, dirty) {
  s.listeners.forEach((fn) => {
    try {
      fn(dirty);
    } catch (err) {
      console.error('Falha ao atualizar o painel', err);
    }
  });
  if (dirty.has('*') || dirty.has('status') || dirty.has('session')) notifyList();
}

function notifyList() {
  listListeners.forEach((fn) => fn());
}

async function fetchSnapshot(s) {
  try {
    applySnapshot(s, await api.panel(s.botId));
  } catch (err) {
    if (err.status !== 404) throw err;
    clearPanel(s);
  }
}

function replayQueue(s) {
  const queued = s.queue;
  s.queue = [];
  for (const data of queued) {
    const r = applyEvent(s, data);
    if (r.outcome === 'resync') {
      s.again = true;
      return;
    }
    if (r.outcome === 'applied') notify(s, r.dirty);
  }
}

// Carrega a foto completa. Eventos que chegam durante a busca ficam na fila e são reaplicados em ordem.
export function load(s) {
  if (s.fetching) {
    s.again = true;
    return s.fetching;
  }
  s.fetching = (async () => {
    let loops = 0;
    try {
      do {
        s.again = false;
        s.queue = [];
        bindUi(s);
        await fetchSnapshot(s);
        s.loadError = null;
        notify(s, new Set(['*']));
        replayQueue(s);
        loops += 1;
      } while (s.again && loops < MAX_RESYNC_LOOPS);
      processPrompts(s);
    } catch (err) {
      s.loadError = err;
      notify(s, new Set(['*']));
    } finally {
      s.fetching = null;
    }
  })();
  return s.fetching;
}

function onPanelEvent(data) {
  const s = data && sessions.get(data.bot_id);
  if (!s) return;
  if (s.fetching) {
    s.queue.push(data);
    return;
  }
  const r = applyEvent(s, data);
  if (r.outcome === 'resync') {
    load(s);
    return;
  }
  if (r.outcome !== 'applied') return;
  notify(s, r.dirty);
  if (r.dirty.has('prompts')) processPrompts(s);
}

// ---- perguntas do bot (ORCH_PROMPT): diálogo de confirmação, uma por vez, em qualquer tela ----
function processPrompts(s) {
  for (const key of promptAborts.keys()) {
    const [botId, promptId] = key.split('/');
    if (botId === s.botId && !s.prompts.some((p) => p.id === promptId)) {
      promptAborts.get(key).abort();
      promptAborts.delete(key);
    }
  }
  for (const prompt of s.prompts) {
    if (s.promptsShown.has(prompt.id)) continue;
    s.promptsShown.add(prompt.id);
    promptChain = promptChain.then(() => askPrompt(s, prompt)).catch((err) => console.warn('Pergunta do bot falhou', err));
  }
}

async function askPrompt(s, prompt) {
  if (!s.prompts.some((p) => p.id === prompt.id)) return;
  const ctrl = new AbortController();
  const key = `${s.botId}/${prompt.id}`;
  promptAborts.set(key, ctrl);
  const answer = await confirmDialog({
    title: `${botName(s.botId)} · ${prompt.title || 'Confirmação'}`,
    message: prompt.message || '',
    confirmLabel: prompt.ok_label || 'Confirmar',
    cancelLabel: prompt.cancel_label || 'Cancelar',
    signal: ctrl.signal,
  });
  promptAborts.delete(key);
  if (ctrl.signal.aborted) return; // o bot desistiu (ou a sessão acabou): nada a responder
  s.prompts = s.prompts.filter((p) => p.id !== prompt.id);
  notify(s, new Set(['prompts']));
  try {
    await api.answerPrompt(s.botId, prompt.id, answer);
  } catch (err) {
    if (err.status !== 404) toast(err.message, 'error');
  }
}

// ---- API pública ----
export function init() {
  if (initialized) return;
  initialized = true;
  subscribe((evt) => {
    if (evt.type === 'panel') onPanelEvent(evt.data);
  });
  let wasDown = false;
  onStatus((ok) => {
    if (!ok) {
      wasDown = true;
      return;
    }
    if (!wasDown) return;
    wasDown = false;
    sessions.forEach((s) => s.loaded && load(s));
  });
  on('bots', syncBots);
  syncBots(state.bots);
}

// Painéis que o host já tem (ex.: iniciados pelo card) viram abas; a foto só é lida ao abrir a aba.
function syncBots(bots) {
  for (const bot of bots) {
    if (!bot.panel_open) dismissed.delete(bot.id);
    else if (bot.ui && !sessions.has(bot.id) && !dismissed.has(bot.id)) ensure(bot.id);
    const s = sessions.get(bot.id);
    if (s) bindUi(s);
  }
}

export const list = () => [...sessions.values()];
export const get = (botId) => sessions.get(botId) || null;
export const isOpen = (botId) => sessions.has(botId);

export function watch(botId, fn) {
  const s = ensure(botId);
  s.listeners.add(fn);
  return () => s.listeners.delete(fn);
}

export function watchList(fn) {
  listListeners.add(fn);
  return () => listListeners.delete(fn);
}

// Abre (ou foca) a aba do bot e carrega a foto na primeira vez.
export function open(botId) {
  dismissed.delete(botId);
  const s = ensure(botId);
  if (!s.loaded && !s.fetching) load(s);
  return s;
}

export const refresh = (botId) => load(ensure(botId));
export const tone = (s) => stateInfo(effectiveState(s))[1];

export async function startSession(botId) {
  await api.botAction(botId, 'start');
  const s = ensure(botId);
  s.promptsShown.clear();
  await load(s);
}

export async function stopSession(botId) {
  try {
    await api.botAction(botId, 'stop');
  } catch (err) {
    if (err.status !== 409) throw err; // 409: já não estava rodando
  }
}

async function waitEnded(s) {
  const deadline = Date.now() + END_WAIT_MS;
  for (let i = 0; Date.now() < deadline; i++) {
    if (!s.panel || s.session === 'ended') return true;
    await new Promise((resolve) => setTimeout(resolve, END_POLL_MS));
    if (i % END_REFRESH_EVERY === END_REFRESH_EVERY - 1) await load(s);
  }
  return !s.panel || s.session === 'ended';
}

export const isLive = (s) => s.panel && s.session !== 'ended';

// Fecha a aba. Com sessão rodando: confirma, encerra o bot, espera terminar e só então descarta o painel.
// Devolve true quando a aba foi fechada.
export async function close(botId) {
  const s = sessions.get(botId);
  if (!s) return true;
  try {
    if (isLive(s)) {
      const ok = await confirmDialog({
        title: 'Fechar a aba e encerrar a sessão?',
        message: `${botName(botId)} ainda está em execução. Fechar a aba encerra a sessão e descarta os dados da tela.`,
        confirmLabel: 'Encerrar e fechar',
        danger: true,
      });
      if (!ok) return false;
      await stopSession(botId);
      if (!(await waitEnded(s))) {
        toast('A sessão ainda não terminou. Tente fechar de novo em instantes.', 'warn');
        return false;
      }
    }
    if (s.panel) {
      try {
        await api.closePanel(botId);
      } catch (err) {
        if (err.status !== 404) throw err;
      }
    }
  } catch (err) {
    toast((err && err.message) || 'Não foi possível fechar a aba.', 'error');
    return false;
  }
  s.promptsShown.clear();
  for (const [key, ctrl] of promptAborts) {
    if (key.startsWith(`${botId}/`)) ctrl.abort();
  }
  sessions.delete(botId);
  dismissed.add(botId);
  notifyList();
  return true;
}
