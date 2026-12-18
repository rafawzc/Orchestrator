// Sessões de painel de bot, fora das telas: sobrevivem à navegação entre páginas.
// Instância do núcleo (panels-core.js) ligada à api, aos diálogos e ao canal de eventos reais.
import { api } from './api.js';
import { subscribe, onStatus } from './events.js';
import { state, on, botName } from './state.js';
import { toast, confirmDialog } from './ui.js';
import { createPanelStore } from './panels-core.js';

const store = createPanelStore({
  api,
  confirm: confirmDialog,
  toast,
  botName,
  getBotUi: (id) => {
    const bot = state.bots.find((b) => b.id === id);
    return (bot && bot.ui) || null;
  },
  wait: (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
  later: (fn, ms) => setTimeout(fn, ms),
  logError: (text) => console.warn(text),
});

let initialized = false;

export function init() {
  if (initialized) return;
  initialized = true;
  subscribe((evt) => {
    if (evt.type === 'panel') store.handleEvent(evt.data);
  });
  let wasDown = false;
  onStatus((ok) => {
    if (!ok) {
      wasDown = true;
      return;
    }
    if (!wasDown) return;
    wasDown = false;
    store.reloadAll();
  });
  on('bots', store.syncBots);
  store.syncBots(state.bots);
}

export const {
  list, get, isOpen, watch, watchExisting, watchList, open, refresh, tone, startSession, stopSession, close, isLive, hasPanel,
} = store;
