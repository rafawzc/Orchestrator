// "Ver resultados": modal com todos os resultados do painel e botões de copiar (TSV para planilha).
// O texto vai para a área de transferência do Windows pelo host (POST /api/clipboard).
import { h, replace, debounce } from './dom.js';
import { api } from './api.js';
import { fmtInt } from './format.js';
import { toast, openModal, emptyState, errorState } from './ui.js';
import { refresh, get, watchExisting } from './panels.js';
import { toTsv, statusGroups } from './panel-logic.js';
import { describeError } from './panel-fields.js';

const PREVIEW_ROWS = 50;
export const TRUNCATED_TEXT = 'Resultado incompleto: limite atingido. Linhas além do limite foram descartadas.';
const RELOAD_DEBOUNCE_MS = 400;

async function copy(columns, rows, header, truncated) {
  try {
    await api.copyText(toTsv(columns, rows, { header }));
    toast(`Copiado: ${fmtInt(rows.length)} ${rows.length === 1 ? 'linha' : 'linhas'}.${truncated ? ' Resultado incompleto: limite atingido.' : ''}`, truncated ? 'warn' : 'success');
  } catch (err) {
    toast(describeError(err), 'error');
  }
}

function copyButton(label, onclick, primary, disabled) {
  return h('button', { class: `btn${primary ? ' btn-primary' : ''}`, type: 'button', text: label, disabled, onclick });
}

function resultBlock(result, headerDefault, reload) {
  const columns = result.columns || [];
  const loaded = Array.isArray(result.rows); // o evento só traz o resumo; as linhas vêm na foto
  const rows = loaded ? result.rows : [];
  const blocked = !loaded || rows.length === 0; // nunca copia texto vazio
  const groups = statusGroups(result);
  const shown = rows.slice(0, PREVIEW_ROWS);
  return h('section', { class: 'result-block' },
    h('header', { class: 'result-head' },
      h('div', null, h('h3', { text: result.title }),
        h('p', { class: 'muted small', text: [loaded ? `${fmtInt(rows.length)} linhas` : '', result.summary, result.incompleto ? 'Resultado incompleto: o bot terminou antes de fechá-lo.' : ''].filter(Boolean).join(' · ') }))),
    h('div', { class: 'actions' },
      copyButton('Copiar', () => copy(columns, rows, false, result.truncated), !headerDefault, blocked),
      copyButton('Copiar com cabeçalho', () => copy(columns, rows, true, result.truncated), headerDefault, blocked)),
    result.truncated ? h('p', { class: 'warn-box', role: 'status', text: TRUNCATED_TEXT }) : null,
    !loaded ? h('p', { class: 'error-text', role: 'alert' }, 'As linhas deste resultado não chegaram. ', h('button', { class: 'btn', type: 'button', text: 'Tentar de novo', onclick: reload })) : null,
    loaded && rows.length === 0 ? h('p', { class: 'muted small', text: 'Este resultado não tem linhas para copiar.' }) : null,
    groups.length
      ? h('div', { class: 'status-copy' }, h('span', { class: 'eyebrow', text: 'Copiar por status' }),
        h('div', { class: 'chips' }, groups.map((g) => h('button', {
          class: 'chip', type: 'button', text: `${g.status} (${fmtInt(g.rows.length)})`, onclick: () => copy(columns, g.rows, headerDefault, result.truncated),
        }))))
      : null,
    h('div', { class: 'table-wrap panel-table' }, h('table', { class: 'table compact' },
      h('thead', null, h('tr', null, columns.map((c) => h('th', { scope: 'col', text: c.label })))),
      h('tbody', null, shown.map((row) => h('tr', null, row.map((cell) => h('td', { text: String(cell ?? '') }))))))),
    rows.length > shown.length ? h('p', { class: 'muted small', text: `Mostrando as primeiras ${PREVIEW_ROWS} linhas. Os botões de copiar levam todas.` }) : null);
}

export async function openResults(botId, ui) {
  const body = h('div', { class: 'stack' }, h('p', { class: 'muted', text: 'Carregando resultados…' }));
  const headerDefault = Boolean(ui.results && ui.results.copy_header_default);
  let open = true;
  const render = () => {
    const s = get(botId);
    if (s && s.loadError) {
      replace(body, errorState(s.loadError, reload));
      return;
    }
    const results = s ? [...s.results].reverse() : [];
    replace(body, results.length ? results.map((r) => resultBlock(r, headerDefault, reload)) : emptyState('Nenhum resultado ainda', 'Os resultados aparecem aqui quando o bot terminar um lote.'));
  };
  async function reload() {
    await refresh(botId);
    if (open) render();
  }
  const reloadSoon = debounce(reload, RELOAD_DEBOUNCE_MS);
  // Um resultado novo chega como resumo: relê a foto para ter as linhas, com o modal aberto.
  const unwatch = watchExisting(botId, (dirty) => { if (open && dirty.has('results')) reloadSoon(); });
  openModal({ title: (ui.results && ui.results.label) || 'Resultados', content: body, wide: true, onClose: () => { open = false; reloadSoon.cancel(); unwatch(); } });
  await reload();
}
