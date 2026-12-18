// Componentes de interface reutilizáveis: toast, diálogo, selos e estados de tela.
import { h, icon } from './dom.js';
import { relTime } from './format.js';

let modalCount = 0; // ids únicos de título para qualquer diálogo aberto ao mesmo tempo
const TOAST_MAX = 4;
const TOAST_MS = 5000;

export function toast(message, kind = 'info') {
  const host = document.getElementById('toasts');
  if (!host) return;
  const item = h('div', { class: `toast toast-${kind}`, role: kind === 'error' ? 'alert' : 'status' },
    h('span', { class: 'toast-msg', text: message }),
    h('button', { class: 'icon-btn', type: 'button', 'aria-label': 'Fechar aviso', onclick: () => item.remove() }, icon('close', 14)));
  host.appendChild(item);
  while (host.children.length > TOAST_MAX) host.firstChild.remove();
  setTimeout(() => item.remove(), kind === 'error' ? TOAST_MS * 2 : TOAST_MS);
}

// Executa uma ação de API, avisando o erro num toast. Retorna o resultado ou undefined.
export async function attempt(fn, successMessage) {
  try {
    const result = await fn();
    if (successMessage) toast(successMessage, 'success');
    return result === undefined ? null : result;
  } catch (err) {
    toast((err && err.message) || 'Algo deu errado.', 'error');
    return undefined;
  }
}

// signal (opcional): ao abortar, o diálogo fecha sozinho e responde false.
export function confirmDialog({ title, message, confirmLabel = 'Confirmar', cancelLabel = 'Cancelar', danger = false, signal }) {
  return new Promise((resolve) => {
    const titleId = `dlg-title-${++modalCount}`;
    const dialog = h('dialog', { class: 'dialog', 'aria-labelledby': titleId });
    let done = false;
    const finish = (value) => {
      if (done) return;
      done = true;
      dialog.close();
      dialog.remove();
      resolve(value);
    };
    if (signal) signal.addEventListener('abort', () => finish(false), { once: true });
    dialog.append(
      h('h2', { id: titleId, text: title }),
      h('p', { text: message }),
      h('div', { class: 'actions end' },
        h('button', { class: 'btn', type: 'button', text: cancelLabel, onclick: () => finish(false) }),
        h('button', { class: `btn ${danger ? 'btn-danger' : 'btn-primary'}`, type: 'button', text: confirmLabel, onclick: () => finish(true) })));
    dialog.addEventListener('cancel', (e) => {
      e.preventDefault();
      finish(false);
    });
    document.body.appendChild(dialog);
    dialog.showModal();
    dialog.querySelector('.btn').focus();
  });
}

// Janela modal genérica (formulários, editor, resultados). content: Node ou lista de Nodes.
// Devolve { dialog, close }. onClose roda uma vez, por botão, Esc ou close().
// canClose (opcional): função (pode ser async) que devolve false para segurar o fechamento por botão ou Esc
// (ex.: alterações não salvas). close() chamado pelo código fecha sempre.
export function openModal({ title, content, wide = false, onClose, canClose }) {
  const titleId = `modal-title-${++modalCount}`;
  const dialog = h('dialog', { class: `dialog${wide ? ' dialog-wide' : ''}`, 'aria-labelledby': titleId });
  let closed = false;
  const close = () => {
    if (closed) return;
    closed = true;
    if (dialog.open) dialog.close();
    dialog.remove();
    if (onClose) onClose();
  };
  const requestClose = async () => {
    if (canClose && !(await canClose())) return;
    close();
  };
  dialog.append(
    h('div', { class: 'dialog-head' },
      h('h2', { id: titleId, text: title }),
      h('button', { class: 'icon-btn', type: 'button', 'aria-label': 'Fechar', onclick: requestClose }, icon('close', 16))),
    h('div', { class: 'dialog-body' }, content));
  dialog.addEventListener('cancel', (e) => {
    e.preventDefault();
    requestClose();
  });
  document.body.appendChild(dialog);
  dialog.showModal();
  return { dialog, close, requestClose };
}

const STATUS = {
  running: ['Rodando', 'info'],
  success: ['Sucesso', 'ok'],
  failed: ['Falhou', 'err'],
  timeout: ['Tempo esgotado', 'err'],
  stopped: ['Parado', 'muted'],
  interrupted: ['Interrompida', 'warn'],
  infra_error: ['Erro de infra', 'err'],
  pending: ['Aguardando', 'muted'],
  skipped: ['Pulado', 'muted'],
};

export const statusLabel = (status) => (STATUS[status] || [status || '—'])[0];

export function statusPill(status) {
  const [label, tone] = STATUS[status] || [status || '—', 'muted'];
  return h('span', { class: `pill pill-${tone}` }, h('span', { class: 'dot', 'aria-hidden': 'true' }), label);
}

// kind: "medido" | "estimado" | "misto" (vazio = sem etiqueta).
export function gainBadge(kind) {
  if (kind !== 'medido' && kind !== 'estimado' && kind !== 'misto') return null;
  return h('span', { class: `tag tag-${kind}`, text: kind });
}

const TRIGGERS = { manual: 'Manual', restart: 'Reinício', chain: 'Cadeia', cadeia: 'Cadeia', schedule: 'Agendado', agenda: 'Agendado' };
const CHAIN_PREFIX = /^(cadeia|chain)[ :]+/i;
// "cadeia Minha cadeia" / "chain:Minha cadeia" -> "Cadeia: Minha cadeia".
export function triggerLabel(t) {
  if (!t) return '—';
  if (TRIGGERS[t]) return TRIGGERS[t];
  if (CHAIN_PREFIX.test(t)) return `Cadeia: ${t.replace(CHAIN_PREFIX, '')}`;
  return t;
}

// Elemento <time> que o relógio global mantém atualizado ("há 3 min").
export function timeEl(iso) {
  if (!iso) return h('span', { text: '—' });
  return h('time', { datetime: iso, dataset: { rel: iso }, title: new Date(iso).toLocaleString('pt-BR'), text: relTime(iso) });
}

export function refreshRelTimes(root = document) {
  root.querySelectorAll('time[data-rel]').forEach((el) => {
    el.textContent = relTime(el.dataset.rel);
  });
}

export function loadingState(text = 'Carregando…') {
  return h('div', { class: 'state', role: 'status' }, h('span', { class: 'sr-only', text }),
    h('div', { class: 'skeleton', 'aria-hidden': 'true' }, h('i'), h('i'), h('i')));
}

const art = (name) => h('span', { class: 'state-art', 'aria-hidden': 'true' }, icon(name, 24));

export function emptyState(title, hint, iconName = 'inbox') {
  return h('div', { class: 'state' }, art(iconName), h('strong', { text: title }), hint ? h('span', { class: 'muted', text: hint }) : null);
}

export function errorState(err, retry) {
  return h('div', { class: 'state state-error', role: 'alert' }, art('warning'),
    h('strong', { text: 'Não foi possível carregar.' }),
    h('span', { class: 'muted', text: err && err.message ? err.message : String(err) }),
    retry ? h('button', { class: 'btn', type: 'button', text: 'Tentar de novo', onclick: retry }) : null);
}

export function pageHeader(title, subtitle, ...actions) {
  return h('header', { class: 'page-head' },
    h('div', null, h('h1', { id: 'page-title', tabindex: '-1', text: title }), subtitle ? h('p', { class: 'muted', text: subtitle }) : null),
    actions.length ? h('div', { class: 'actions' }, actions) : null);
}

export function field(label, control, hint) {
  return h('label', { class: 'field' }, h('span', { class: 'field-label', text: label }), control, hint ? h('span', { class: 'hint', text: hint }) : null);
}
