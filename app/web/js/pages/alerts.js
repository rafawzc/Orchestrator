// Alertas: lista, marcar como visto e notificação opcional do navegador.
import { h, replace, icon } from '../dom.js';
import { api } from '../api.js';
import { state, loadAlerts, markAcked, on, unreadAlerts, botName } from '../state.js';
import { pageHeader, loadingState, errorState, emptyState, attempt, timeEl, toast } from '../ui.js';
import { notificationsSupported, notificationsEnabled, enableNotifications, disableNotifications } from '../notify.js';

function alertItem(a) {
  const ackBtn = h('button', { class: 'btn btn-ghost', type: 'button', text: 'Marcar como visto' });
  ackBtn.addEventListener('click', async () => {
    ackBtn.disabled = true;
    const ok = await attempt(() => api.ackAlert(a.id));
    if (ok) markAcked(a.id);
    else ackBtn.disabled = false;
  });
  return h('li', { class: `alert-item ${a.acked ? 'is-acked' : ''}` },
    h('span', { class: 'alert-ico', 'aria-hidden': 'true' }, icon(a.acked ? 'check' : 'warning', 18)),
    h('div', { class: 'alert-main' },
      h('strong', { text: a.title }),
      h('p', { text: a.detail }),
      h('span', { class: 'muted small' }, a.bot_id ? `${botName(a.bot_id)} · ` : '', timeEl(a.ts))),
    a.acked ? h('span', { class: 'tag', text: 'visto' }) : ackBtn);
}

export async function mount(host) {
  const body = h('div');
  const ackAll = h('button', { class: 'btn', type: 'button', text: 'Marcar todos como vistos' });
  const notifyBtn = h('button', { class: 'btn btn-ghost', type: 'button' });
  const paintNotify = () => {
    notifyBtn.hidden = !notificationsSupported();
    notifyBtn.textContent = notificationsEnabled() ? 'Desativar notificações do navegador' : 'Ativar notificações do navegador';
  };
  notifyBtn.addEventListener('click', async () => {
    if (notificationsEnabled()) {
      disableNotifications();
    } else if (!(await enableNotifications())) {
      toast('Permissão de notificação negada pelo navegador.', 'error');
    }
    paintNotify();
  });
  ackAll.addEventListener('click', async () => {
    ackAll.disabled = true;
    if (await attempt(() => api.ackAllAlerts(), 'Todos os alertas foram marcados como vistos.')) markAcked('all');
  });
  host.append(pageHeader('Alertas', 'Falhas e avisos dos bots', notifyBtn, ackAll), body);
  paintNotify();

  function render() {
    ackAll.disabled = unreadAlerts() === 0;
    replace(body, state.alerts.length === 0
      ? emptyState('Nenhum alerta', 'Quando um bot falhar ou travar, o aviso aparece aqui.')
      : h('ul', { class: 'alert-list' }, state.alerts.map(alertItem)));
  }
  const off = on('alerts', render);
  body.appendChild(loadingState());
  try {
    await loadAlerts();
  } catch (err) {
    replace(body, errorState(err, () => loadAlerts().catch(() => {})));
  }
  return { refresh: () => loadAlerts().catch(() => {}), destroy: off };
}
