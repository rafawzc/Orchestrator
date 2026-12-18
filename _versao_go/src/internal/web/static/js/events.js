// Canal de tempo real (SSE). Os ouvintes recebem {type, data}.
import { api } from './api.js';

const RETRY_MS = 3000;
const listeners = new Set();
const statusListeners = new Set();
let source = null;
let connected = false;
let stopped = false;
let retryTimer = 0;

export function subscribe(fn) {
  listeners.add(fn);
  return () => listeners.delete(fn);
}

export function onStatus(fn) {
  statusListeners.add(fn);
  fn(connected);
  return () => statusListeners.delete(fn);
}

export const isConnected = () => connected;

function setConnected(value) {
  if (connected === value) return;
  connected = value;
  statusListeners.forEach((fn) => fn(value));
}

// Quando o servidor recusa a conexão (ex.: 401) o navegador fecha o EventSource
// de vez e não tenta de novo. Sondamos a API: um 401 aciona a tela de sessão
// inválida (que chama disconnect); qualquer outro caso reabre o canal.
function scheduleReconnect() {
  if (stopped || retryTimer) return;
  retryTimer = setTimeout(async () => {
    retryTimer = 0;
    if (stopped) return;
    try {
      await api.system();
    } catch {
      /* servidor fora do ar ou sessão inválida: o handler global cuida do 401 */
    }
    if (!stopped) connect();
  }, RETRY_MS);
}

export function connect() {
  if (source || stopped) return;
  source = new EventSource('/api/events');
  source.onopen = () => setConnected(true);
  source.onerror = () => {
    setConnected(false);
    if (source && source.readyState === EventSource.CLOSED) {
      source = null;
      scheduleReconnect();
    }
  };
  source.onmessage = (msg) => {
    let evt;
    try {
      evt = JSON.parse(msg.data);
    } catch {
      return;
    }
    if (!evt || typeof evt.type !== 'string') return;
    listeners.forEach((fn) => {
      try {
        fn(evt);
      } catch (err) {
        console.error('Falha ao tratar evento', err);
      }
    });
  };
}

// Encerra o canal de vez (tela de encerramento ou sessão inválida).
export function disconnect() {
  stopped = true;
  clearTimeout(retryTimer);
  retryTimer = 0;
  if (source) source.close();
  source = null;
  setConnected(false);
}
