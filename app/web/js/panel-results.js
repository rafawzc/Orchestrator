// "Ver resultados": modal com todos os resultados do painel e botões de copiar (TSV para planilha).
// O texto vai para a área de transferência do Windows pelo host (POST /api/clipboard).
import { h, replace } from './dom.js';
import { api } from './api.js';
import { fmtInt } from './format.js';
import { toast, openModal, emptyState } from './ui.js';
import { refresh, get } from './panels.js';
import { toTsv, statusGroups } from './panel-logic.js';
import { describeError } from './panel-fields.js';

const PREVIEW_ROWS = 50;

async function copy(columns, rows, header) {
  try {
    await api.copyText(toTsv(columns, rows, { header }));
    toast(`Copiado: ${fmtInt(rows.length)} ${rows.length === 1 ? 'linha' : 'linhas'}.`, 'success');
  } catch (err) {
    toast(describeError(err), 'error');
  }
}

function copyButton(label, onclick, primary) {
  return h('button', { class: `btn${primary ? ' btn-primary' : ''}`, type: 'button', text: label, onclick });
}

function resultBlock(result, headerDefault) {
  const columns = result.columns || [];
  const rows = result.rows || [];
  const groups = statusGroups(result);
  const shown = rows.slice(0, PREVIEW_ROWS);
  return h('section', { class: 'result-block' },
    h('header', { class: 'result-head' },
      h('div', null, h('h3', { text: result.title }),
        h('p', { class: 'muted small', text: [`${fmtInt(rows.length)} linhas`, result.summary, result.incompleto ? 'Resultado incompleto: o bot terminou antes de fechá-lo.' : ''].filter(Boolean).join(' · ') }))),
    h('div', { class: 'actions' },
      copyButton('Copiar', () => copy(columns, rows, false), !headerDefault),
      copyButton('Copiar com cabeçalho', () => copy(columns, rows, true), headerDefault)),
    groups.length
      ? h('div', { class: 'status-copy' }, h('span', { class: 'eyebrow', text: 'Copiar por status' }),
        h('div', { class: 'chips' }, groups.map((g) => h('button', {
          class: 'chip', type: 'button', text: `${g.status} (${fmtInt(g.rows.length)})`, onclick: () => copy(columns, g.rows, headerDefault),
        }))))
      : null,
    h('div', { class: 'table-wrap panel-table' }, h('table', { class: 'table compact' },
      h('thead', null, h('tr', null, columns.map((c) => h('th', { scope: 'col', text: c.label })))),
      h('tbody', null, shown.map((row) => h('tr', null, row.map((cell) => h('td', { text: String(cell ?? '') }))))))),
    rows.length > shown.length ? h('p', { class: 'muted small', text: `Mostrando as primeiras ${PREVIEW_ROWS} linhas. Os botões de copiar levam todas.` }) : null);
}

export async function openResults(botId, ui) {
  const body = h('div', { class: 'stack' }, h('p', { class: 'muted', text: 'Carregando resultados…' }));
  openModal({ title: (ui.results && ui.results.label) || 'Resultados', content: body, wide: true });
  await refresh(botId); // o evento só traz o resumo; as linhas vêm na foto
  const s = get(botId);
  const headerDefault = Boolean(ui.results && ui.results.copy_header_default);
  const results = s ? [...s.results].reverse() : [];
  replace(body, results.length ? results.map((r) => resultBlock(r, headerDefault)) : emptyState('Nenhum resultado ainda', 'Os resultados aparecem aqui quando o bot terminar um lote.'));
}
