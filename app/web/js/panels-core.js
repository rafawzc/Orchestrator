// Núcleo do store de sessões de painel, sem DOM e sem imports de rede: tudo que toca o mundo
// (api, diálogos, toast, tempo) entra por `deps`. Isso permite testar a fila de eventos durante o
// fetch, o laço de resync, a deduplicação de perguntas e o fechamento de abas com `node --test`.
// Dado de painel é dado real (classe B do contrato): só em memória, nunca em localStorage.
import { newSession, applySnapshot, clearPanel, applyEvent, tableKeys, effectiveState, stateInfo } from './panel-logic.js';

export const MAX_RESYNC_LOOPS = 5;
export const QUEUE_MAX = 200;
export const END_WAIT_MS = 20000;
export const END_POLL_MS = 500;
const END_REFRESH_EVERY = 4;
const RETRY_LOAD_MS = 1000;
export const MAX_RETRIES = 30; // tentativas agendadas seguidas antes de desistir com erro
const MAX_RETRY_BACKOFF = 5; // o intervalo cresce até 5 s

// Só tipo e status do erro: a mensagem pode carregar dado de painel.
export const safeError = (err) => `${(err && err.name) || 'Error'}${err && err.status ? ` ${err.status}` : ''}`;

// deps: { api, confirm, toast, botName, getBotUi, wait(ms), later(fn, ms), logError(text) }
export function createPanelStore(deps) {
  const { api, confirm, toast, botName, getBotUi, wait, later, logError } = deps;
  const sessions = new Map(); // botId -> sessão (a ordem de inserção é a ordem das abas)
  const dismissed = new Set(); // abas fechadas que o /api/bots ainda pode listar por um instante
  const listListeners = new Set();
  const promptAborts = new Map(); // "bot/execução/pergunta" -> { botId, executionId, ctrl }
  let promptChain = Promise.resolve();

  const promptKey = (botId, executionId, promptId) => `${botId}/${executionId}/${promptId}`;

  function bindUi(s) {
    s.ui = getBotUi(s.botId) || null;
    s.tableKeys = tableKeys(s.ui);
  }

  function notifyList() {
    listListeners.forEach((fn) => fn());
  }

  function notify(s, dirty) {
    s.listeners.forEach((fn) => {
      try {
        fn(dirty);
      } catch (err) {
        logError(`Falha ao atualizar o painel (${safeError(err)})`);
      }
    });
    if (dirty.has('*') || dirty.has('status') || dirty.has('session')) notifyList();
  }

  function ensure(botId) {
    let s = sessions.get(botId);
    if (!s) {
      s = Object.assign(newSession(botId), { ui: null, listeners: new Set(), queue: [], fetching: null, again: false, retries: 0, loadError: null, promptsShown: new Set(), seenExecution: undefined });
      sessions.set(botId, s);
      bindUi(s);
      notifyList();
    }
    return s;
  }

  async function fetchSnapshot(s) {
    try {
      applySnapshot(s, await api.panel(s.botId));
    } catch (err) {
      if (err.status !== 404) throw err;
      clearPanel(s);
    }
    // Ids de pergunta se repetem a cada execução: a deduplicação vale por execução.
    if (s.executionId !== s.seenExecution) {
      s.seenExecution = s.executionId;
      s.promptsShown.clear();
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
  function load(s) {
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
        // O painel não assentou em 5 fotos seguidas: tenta mais uma vez daqui a pouco, sem erro na tela.
        if (!s.again) s.retries = 0;
        else if (s.retries >= MAX_RETRIES) {
          s.retries = 0;
          s.loadError = new Error('O painel não estabilizou. Tente carregar de novo.');
          notify(s, new Set(['*']));
        } else {
          s.retries += 1;
          later(() => { if (!s.fetching && sessions.get(s.botId) === s) load(s); }, RETRY_LOAD_MS * Math.min(s.retries, MAX_RETRY_BACKOFF));
        }
      } catch (err) {
        s.loadError = err;
        logError(`Falha ao carregar o painel (${safeError(err)})`);
        notify(s, new Set(['*']));
      } finally {
        s.fetching = null;
      }
    })();
    return s.fetching;
  }

  function handleEvent(data) {
    const s = data && sessions.get(data.bot_id);
    if (!s) return;
    if (s.fetching) {
      if (s.queue.length >= QUEUE_MAX) {
        s.queue = [];
        s.again = true; // fila estourou: descarta e busca outra foto
      } else s.queue.push(data);
      return;
    }
    if (!s.loaded) return; // aba adotada e ainda não aberta: a foto vem quando abrir
    const r = applyEvent(s, data);
    if (r.outcome === 'resync') {
      load(s);
      return;
    }
    if (r.outcome !== 'applied') return;
    notify(s, r.dirty);
    if (r.dirty.has('prompts')) processPrompts(s);
  }

  // ---- perguntas do bot (ORCH_PROMPT): uma por vez, em qualquer tela ----
  function processPrompts(s) {
    for (const [key, entry] of promptAborts) {
      if (entry.botId !== s.botId) continue;
      const stale = entry.executionId !== s.executionId || !s.prompts.some((p) => promptKey(s.botId, s.executionId, p.id) === key);
      if (stale) {
        entry.ctrl.abort();
        promptAborts.delete(key);
      }
    }
    for (const prompt of s.prompts) {
      const key = promptKey(s.botId, s.executionId, prompt.id);
      if (s.promptsShown.has(key)) continue;
      s.promptsShown.add(key);
      const executionId = s.executionId;
      promptChain = promptChain.then(() => askPrompt(s, prompt, executionId)).catch((err) => logError(`Pergunta do bot falhou (${safeError(err)})`));
    }
  }

  async function askPrompt(s, prompt, executionId) {
    if (s.executionId !== executionId || !s.prompts.some((p) => p.id === prompt.id)) return;
    const ctrl = new AbortController();
    const key = promptKey(s.botId, executionId, prompt.id);
    promptAborts.set(key, { botId: s.botId, executionId, ctrl });
    const answer = await confirm({
      title: `${botName(s.botId)} · ${prompt.title || 'Confirmação'}`,
      message: prompt.message || '',
      confirmLabel: prompt.ok_label || 'Confirmar',
      cancelLabel: prompt.cancel_label || 'Cancelar',
      signal: ctrl.signal,
    });
    promptAborts.delete(key);
    if (ctrl.signal.aborted || s.executionId !== executionId) return; // o bot desistiu ou a sessão é outra
    s.prompts = s.prompts.filter((p) => p.id !== prompt.id);
    notify(s, new Set(['prompts']));
    try {
      await api.answerPrompt(s.botId, prompt.id, answer);
    } catch (err) {
      if (err.status !== 404) toast(err.message, 'error');
    }
  }

  // ---- API ----
  // Painéis que o host já tem (ex.: iniciados pelo card) viram abas "adotadas": a foto só é lida
  // quando a aba é aberta (eventos de sessão não carregada são ignorados até lá).
  function syncBots(bots) {
    for (const bot of bots) {
      if (!bot.panel_open) dismissed.delete(bot.id);
      else if (bot.ui && !sessions.has(bot.id) && !dismissed.has(bot.id)) ensure(bot.id);
      const s = sessions.get(bot.id);
      if (s) bindUi(s);
    }
  }

  const isLive = (s) => s.panel && s.session !== 'ended';

  async function waitEnded(s) {
    const polls = Math.ceil(END_WAIT_MS / END_POLL_MS);
    for (let i = 0; i < polls; i++) {
      if (!s.panel || s.session === 'ended') return true;
      await wait(END_POLL_MS);
      if (i % END_REFRESH_EVERY === END_REFRESH_EVERY - 1) await load(s);
    }
    return !s.panel || s.session === 'ended';
  }

  async function stopSession(botId) {
    try {
      await api.botAction(botId, 'stop');
    } catch (err) {
      if (err.status !== 409) throw err; // 409: já não estava rodando
    }
  }

  // DELETE do painel. 409 = o host ainda vê a execução rodando: relê a foto e só repete se acabou.
  async function deletePanel(s) {
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        await api.closePanel(s.botId);
        return true;
      } catch (err) {
        if (err.status === 404) return true;
        if (err.status !== 409) throw err;
        await load(s);
        if (isLive(s) && !(await waitEnded(s))) {
          toast('A sessão ainda está rodando. Tente fechar de novo em instantes.', 'warn');
          return false;
        }
      }
    }
    toast('O host não liberou o painel ainda. Tente fechar de novo em instantes.', 'warn');
    return false;
  }

  // Fecha a aba. Com sessão rodando: confirma, encerra o bot, espera terminar e só então descarta o painel.
  // Aba adotada e nunca aberta é carregada antes: não dá para saber se está rodando sem a foto.
  async function close(botId) {
    const s = sessions.get(botId);
    if (!s) return true;
    try {
      if (!s.loaded) {
        await load(s);
        if (!s.loaded) {
          toast('Não foi possível conferir a sessão deste bot. Tente fechar de novo.', 'error');
          return false;
        }
      }
      if (isLive(s)) {
        const ok = await confirm({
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
      if (s.panel && !(await deletePanel(s))) return false;
    } catch (err) {
      toast((err && err.message) || 'Não foi possível fechar a aba.', 'error');
      return false;
    }
    for (const [key, entry] of promptAborts) {
      if (entry.botId === botId) {
        entry.ctrl.abort();
        promptAborts.delete(key);
      }
    }
    s.promptsShown.clear();
    sessions.delete(botId);
    dismissed.add(botId);
    notifyList();
    return true;
  }

  return {
    handleEvent,
    syncBots,
    load,
    close,
    stopSession,
    isLive,
    list: () => [...sessions.values()],
    get: (botId) => sessions.get(botId) || null,
    isOpen: (botId) => sessions.has(botId),
    watch(botId, fn) {
      const s = ensure(botId);
      s.listeners.add(fn);
      return () => s.listeners.delete(fn);
    },
    // Só observa sessão que já existe: não recria uma aba que acabou de ser fechada.
    watchExisting(botId, fn) {
      const s = sessions.get(botId);
      if (!s) return () => {};
      s.listeners.add(fn);
      return () => s.listeners.delete(fn);
    },
    watchList(fn) {
      listListeners.add(fn);
      return () => listListeners.delete(fn);
    },
    // Abre (ou foca) a aba do bot e carrega a foto na primeira vez.
    open(botId) {
      dismissed.delete(botId);
      const s = ensure(botId);
      if (!s.loaded && !s.fetching) load(s);
      return s;
    },
    refresh: (botId) => load(ensure(botId)),
    reloadAll: () => sessions.forEach((s) => s.loaded && load(s)),
    tone: (s) => stateInfo(effectiveState(s))[1],
    async startSession(botId) {
      await api.botAction(botId, 'start');
      const s = ensure(botId);
      await load(s);
    },
    // Há painel no host para este bot? (usado para não deixar aba vazia após falha ao iniciar)
    hasPanel: (botId) => Boolean(sessions.get(botId) && sessions.get(botId).panel),
  };
}
