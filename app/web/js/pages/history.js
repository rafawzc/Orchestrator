// Histórico: execuções recentes; abrir uma leva aos logs daquela execução.
import { h, replace } from '../dom.js';
import { api } from '../api.js';
import { state, setBots } from '../state.js';
import { fmtInt, fmtDuration, fmtDateTime, fmtMinutes } from '../format.js';
import { pageHeader, loadingState, errorState, emptyState, statusPill, gainBadge, triggerLabel, timeEl } from '../ui.js';

const LIMIT = 100;

function row(e) {
  const href = `#/logs?execution=${encodeURIComponent(e.id)}&bot=${encodeURIComponent(e.bot_id)}`;
  const tr = h('tr', { class: 'clickable' },
    h('th', { scope: 'row' }, h('a', { href, text: e.bot_name || e.bot_id }), h('span', { class: 'muted small block', text: `#${e.id}` })),
    h('td', { text: triggerLabel(e.trigger) }),
    h('td', null, statusPill(e.status)),
    h('td', null, h('span', { title: fmtDateTime(e.started_at), class: 'block', text: fmtDateTime(e.started_at) }), timeEl(e.started_at)),
    h('td', { class: 'num', text: e.status === 'running' ? 'em andamento' : fmtDuration(e.duration_ms) }),
    h('td', { class: 'num', text: e.items_failed > 0 ? `${fmtInt(e.items)} (${fmtInt(e.items_failed)} falhas)` : fmtInt(e.items) }),
    h('td', null, e.minutes_saved > 0 ? [fmtMinutes(e.minutes_saved), ' ', gainBadge(e.gain_kind)] : '—'));
  // Acessibilidade por teclado: o link do nome do bot (primeira coluna) é o controle real,
  // focável e ativável com Enter. O clique na linha inteira é só um atalho para o mouse.
  tr.addEventListener('click', (ev) => {
    if (!ev.target.closest('a')) location.hash = href;
  });
  return tr;
}

function table(list) {
  if (list.length === 0) return h('section', { class: 'card' }, emptyState('Nenhuma execução encontrada', 'Quando um bot rodar, ele aparece aqui.', 'historico'));
  return h('section', { class: 'card card-table' }, h('div', { class: 'table-wrap' }, h('table', { class: 'table history' },
    h('caption', { class: 'sr-only', text: 'Execuções recentes dos bots' }),
    h('thead', null, h('tr', null, ['Bot', 'Origem', 'Status', 'Início', 'Duração', 'Itens', 'Ganho'].map((t, i) => h('th', { scope: 'col', class: i === 4 || i === 5 ? 'num' : '', text: t })))),
    h('tbody', null, list.map(row)))));
}

export async function mount(host) {
  if (!state.bots.length) {
    try { setBots(await api.bots()); } catch { /* só alimenta o filtro */ }
  }
  const botSel = h('select', { class: 'input', 'aria-label': 'Filtrar por bot' }, h('option', { value: '', text: 'Todos os bots' }),
    state.bots.map((b) => h('option', { value: b.id, text: b.name })));
  const body = h('div');
  host.append(pageHeader('Histórico', 'Clique em uma execução para ver os logs dela', botSel), body);

  async function load() {
    if (!body.hasChildNodes()) body.appendChild(loadingState());
    try {
      replace(body, table((await api.executions({ bot: botSel.value, limit: LIMIT })) || []));
    } catch (err) {
      replace(body, errorState(err, load));
    }
  }
  botSel.addEventListener('change', load);
  await load();
  return { refresh: load, onEvent: (evt) => { if (evt.type === 'execution') load(); } };
}
