// Notificação do navegador (opcional, ligada pelo usuário na tela de Alertas).
import { getPref, setPref } from './state.js';

export const notificationsSupported = () => 'Notification' in window;
export const notificationsEnabled = () => notificationsSupported() && Notification.permission === 'granted' && getPref('notify') === '1';

export async function enableNotifications() {
  if (!notificationsSupported()) return false;
  const permission = Notification.permission === 'granted' ? 'granted' : await Notification.requestPermission();
  if (permission !== 'granted') return false;
  setPref('notify', '1');
  return true;
}

export function disableNotifications() {
  setPref('notify', '0');
}

export function notifyAlert(alert) {
  if (!notificationsEnabled() || !document.hidden) return;
  new Notification(String(alert.title || 'Alerta do Orchestrator'), { body: String(alert.detail || ''), tag: `orch-alert-${alert.id}` });
}
