// Estado compartilhado entre telas: bots, alertas e preferências locais.
import { api } from './api.js';

export const state = { bots: [], alerts: [], system: null };

const handlers = new Map();

export function on(name, fn) {
  if (!handlers.has(name)) handlers.set(name, new Set());
  handlers.get(name).add(fn);
  return () => handlers.get(name).delete(fn);
}

export function emit(name, payload) {
  (handlers.get(name) || []).forEach((fn) => fn(payload));
}

export async function loadBots() {
  state.bots = (await api.bots()) || [];
  emit('bots', state.bots);
  return state.bots;
}

export function setSystem(system) {
  state.system = system;
  emit('system', system);
}

export async function loadSystem() {
  const system = await api.system();
  setSystem(system);
  return system;
}

export function setBots(bots) {
  state.bots = bots || [];
  emit('bots', state.bots);
}

export function botName(id) {
  const bot = state.bots.find((b) => b.id === id);
  return bot ? bot.name : id;
}

export const unreadAlerts = () => state.alerts.filter((a) => !a.acked).length;

export async function loadAlerts() {
  state.alerts = (await api.alerts()) || [];
  emit('alerts', state.alerts);
  return state.alerts;
}

export function pushAlert(alert) {
  state.alerts = [alert, ...state.alerts.filter((a) => a.id !== alert.id)];
  emit('alerts', state.alerts);
}

export function markAcked(id) {
  state.alerts = state.alerts.map((a) => (id === 'all' || a.id === id ? { ...a, acked: true } : a));
  emit('alerts', state.alerts);
}

const PREF_PREFIX = 'orch-';
export function getPref(key, fallback = null) {
  try {
    const value = localStorage.getItem(PREF_PREFIX + key);
    return value === null ? fallback : value;
  } catch {
    return fallback;
  }
}

export function setPref(key, value) {
  try {
    localStorage.setItem(PREF_PREFIX + key, value);
  } catch {
    /* armazenamento indisponível: a preferência vale só nesta sessão */
  }
}
