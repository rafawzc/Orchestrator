// Canal de eventos do host: escuta chrome.webview e repassa {type, data} aos ouvintes.
// O lote {type:"logs", data:[...]} é aberto em eventos "log" individuais, para as telas
// continuarem tratando uma linha por vez.
import { getWebview, parseMessage } from './api.js';

const listeners = new Set();
const statusListeners = new Set();
let connected = false;
let attached = false;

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

function dispatch(evt) {
  listeners.forEach((fn) => {
    try {
      fn(evt);
    } catch (err) {
      console.error('Falha ao tratar evento', err);
    }
  });
}

function onMessage(ev) {
  const msg = parseMessage(ev.data);
  if (!msg || msg.kind !== 'event' || typeof msg.type !== 'string') return;
  if (msg.type === 'logs') {
    if (Array.isArray(msg.data)) msg.data.forEach((entry) => dispatch({ type: 'log', data: entry }));
    return;
  }
  dispatch({ type: msg.type, data: msg.data });
}

export function connect() {
  const webview = getWebview();
  if (attached || !webview) return;
  webview.addEventListener('message', onMessage);
  attached = true;
  setConnected(true);
}

// Encerra o canal (tela de encerramento).
export function disconnect() {
  const webview = getWebview();
  if (attached && webview) webview.removeEventListener('message', onMessage);
  attached = false;
  setConnected(false);
}
