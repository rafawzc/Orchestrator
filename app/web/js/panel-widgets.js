// Widgets do painel, desenhados a partir do esquema `ui` do bot.json. Cada widget devolve
// { el, watch, update(session) }: `watch` lista as chaves de mudança que o repintam
// (status, session, values, table:<id>, log, results, prompts, limits).
// Nenhum dado do esquema ou do bot entra por HTML: só textContent (h() e text).
import { h, replace, debounce } from './dom.js';
import { fmtInt, fmtClock } from './format.js';
import { stateInfo, effectiveState, actionEnabled, visibleRows, valueOf, toneOf, formatCell, formatDuration } from './panel-logic.js';
import { performAction, inlineActionForm } from './panel-fields.js';
import { openMessageEditor } from './panel-editor.js';

const ROW_STEP = 200; // linhas desenhadas por vez: 5000 linhas continuam fluidas
const FILTER_DEBOUNCE_MS = 200;
const TONE_PILL = { neutral: 'muted', info: 'info', ok: 'ok', warn: 'warn', error: 'err' };
const LOG_LEVELS = { info: ['INFO', 'lv-info'], success: ['OK', 'lv-ok'], warn: ['AVISO', 'lv-warn'], error: ['ERRO', 'lv-err'] };
const NEAR_BOTTOM_PX = 40;

export function toneClass(tone) {
  return `tone-${TONE_PILL[tone] || 'muted'}`;
}

export function statePill(state) {
  const [label, tone] = stateInfo(state);
  return h('span', { class: `pill pill-${tone}` }, h('span', { class: 'dot', 'aria-hidden': 'true' }), label);
}

function titled(def, ...children) {
  return h('section', { class: 'card panel-widget', dataset: { widget: def.id } }, def.label ? h('h2', { text: def.label }) : null, ...children);
}

// ---- status / stats / progress / text ----
function statusWidget(def) {
  const slot = h('div', { class: 'panel-status' });
  return {
    el: h('section', { class: 'card panel-widget', dataset: { widget: def.id } }, slot),
    watch: ['status', 'session'],
    update(s) {
      const state = effectiveState(s);
      replace(slot, statePill(state),
        s.status.message ? h('span', { class: 'panel-status-msg', text: s.status.message }) : null,
        s.status.current ? h('span', { class: 'muted small mono', text: s.status.current }) : null);
    },
  };
}

function formatStat(value, format) {
  if (value === undefined || value === null || value === '') return '—';
  if (format === 'duration') return formatDuration(value);
  if (format === 'text') return String(value);
  return typeof value === 'number' ? fmtInt(value) : String(value);
}

function statsWidget(def) {
  const cells = def.items.map((item) => {
    const dd = h('dd', { class: 'stat-value', text: '—' });
    return { item, dd, el: h('div', { class: `stat ${toneClass(item.tone)}` }, h('dt', { text: item.label }), dd) };
  });
  return {
    el: h('section', { class: 'panel-widget panel-stats', dataset: { widget: def.id } }, h('dl', { class: 'stat-grid' }, cells.map((c) => c.el))),
    watch: ['values'],
    update(s) {
      for (const { item, dd } of cells) dd.textContent = formatStat(valueOf(s, item.id), item.format);
    },
  };
}

function progressWidget(def) {
  const fill = h('div', { class: 'progress-fill' });
  const bar = h('div', { class: 'progress-track', role: 'progressbar', 'aria-valuemin': 0, 'aria-valuemax': 100, 'aria-label': def.label || 'Progresso' }, fill);
  const caption = h('span', { class: 'muted small mono', text: '' });
  return {
    el: titled(def, bar, caption),
    watch: ['values'],
    update(s) {
      const v = valueOf(s, def.id) || {};
      const total = Number(v.total) || 0;
      const current = Number(v.current) || 0;
      const pct = total > 0 ? Math.min(100, Math.round((current / total) * 100)) : 0;
      fill.style.width = `${pct}%`;
      bar.setAttribute('aria-valuenow', String(pct));
      caption.textContent = total > 0 ? `${fmtInt(current)} de ${fmtInt(total)} · ${pct}%${v.label ? ` · ${v.label}` : ''}` : (v.label || '');
    },
  };
}

function textWidget(def) {
  const body = h('p', { class: `panel-text ${toneClass(def.tone)}` });
  return {
    el: titled(def, body),
    watch: ['values'],
    update(s) {
      const v = valueOf(s, def.id);
      body.textContent = v === undefined || v === null ? '' : String(v);
      body.hidden = !body.textContent;
    },
  };
}

// ---- tabela ao vivo ----
function cellFor(col, value) {
  const text = formatCell(value, col.format);
  const tone = toneOf(col.tones, value);
  const classes = col.format === 'number' || col.format === 'money' ? 'num' : '';
  return h('td', { class: classes }, tone ? h('span', { class: `pill pill-${TONE_PILL[tone] || 'muted'}`, text }) : text);
}

function tableWidget(def) {
  let query = '';
  let cap = ROW_STEP;
  let recent = false;
  let last = null;
  const tbody = h('tbody');
  const info = h('span', { class: 'muted small' });
  const more = h('button', { class: 'btn', type: 'button', hidden: true, onclick: () => { cap += ROW_STEP; if (last) paint(last); } });
  const head = h('thead', null, h('tr', null, def.columns.map((c) => {
    const th = h('th', { scope: 'col', text: c.label });
    if (c.width) th.style.minWidth = `${c.width}px`;
    return th;
  })));
  const search = def.filter
    ? h('input', { class: 'input', type: 'search', placeholder: 'Filtrar linhas…', 'aria-label': `Filtrar ${def.label}`, autocomplete: 'off',
      oninput: debounce((e) => { query = e.target.value; cap = ROW_STEP; if (last) paint(last); }, FILTER_DEBOUNCE_MS) })
    : null;
  // Num lote grande as linhas que mudam ficam longe do topo: este botão traz as atualizadas primeiro.
  const recentBox = h('input', { type: 'checkbox', onchange: (e) => { recent = e.target.checked; cap = ROW_STEP; if (last) paint(last); } });
  const recentLabel = h('label', { class: 'check inline-check' }, recentBox, h('span', { text: 'Atualizadas primeiro' }));

  function paint(s) {
    last = s;
    const { rows, total, matched } = visibleRows(s, def.id, def.columns, { query, cap, recent });
    replace(tbody, rows.length
      ? rows.map((row) => h('tr', null, def.columns.map((c) => cellFor(c, row[c.id]))))
      : h('tr', null, h('td', { class: 'muted', colspan: def.columns.length, text: total ? 'Nenhuma linha com esse filtro.' : 'Sem linhas ainda.' })));
    info.textContent = query ? `${fmtInt(matched)} de ${fmtInt(total)} linhas` : `${fmtInt(total)} linhas`;
    more.hidden = matched <= cap;
    more.textContent = `Mostrar mais ${ROW_STEP} (${fmtInt(rows.length)} de ${fmtInt(matched)})`;
  }

  return {
    el: titled(def, h('div', { class: 'table-tools' }, search, recentLabel, info),
      h('div', { class: 'table-wrap panel-table' }, h('table', { class: 'table compact' }, head, tbody)), more),
    watch: [`table:${def.id}`],
    update: paint,
  };
}

// ---- log ao vivo ----
function logWidget(def) {
  let query = '';
  let level = '';
  let last = null;
  const term = h('div', { class: 'terminal', role: 'log', tabindex: '0', 'aria-label': def.label || 'Registro do bot' });
  const repaint = () => { if (last) paint(last); };
  const controls = def.filter
    ? h('div', { class: 'table-tools' },
      h('input', { class: 'input', type: 'search', placeholder: 'Buscar no registro…', 'aria-label': 'Buscar no registro', autocomplete: 'off',
        oninput: debounce((e) => { query = e.target.value.toLowerCase(); repaint(); }, FILTER_DEBOUNCE_MS) }),
      h('select', { class: 'input', 'aria-label': 'Filtrar por nível', onchange: (e) => { level = e.target.value; repaint(); } },
        h('option', { value: '', text: 'Todos os níveis' }),
        Object.entries(LOG_LEVELS).map(([id, [label]]) => h('option', { value: id, text: label }))))
    : null;

  function paint(s) {
    last = s;
    const stick = term.scrollHeight - term.scrollTop - term.clientHeight < NEAR_BOTTOM_PX;
    const lines = s.log.filter((l) => (!level || l.level === level) && (!query || l.message.toLowerCase().includes(query))).slice(-(def.max_lines || 300));
    replace(term, lines.length
      ? lines.map((l) => {
        const [label, cls] = LOG_LEVELS[l.level] || LOG_LEVELS.info;
        return h('div', { class: `log-line ${cls}` }, h('span', { class: 'log-ts', text: fmtClock(l.ts) }), h('span', { class: 'log-lv', text: label }), h('span', { class: 'log-msg', text: l.message }));
      })
      : h('div', { class: 'terminal-empty', text: 'Sem registros ainda.' }));
    if (stick) term.scrollTop = term.scrollHeight;
  }

  return {
    el: h('section', { class: 'card panel-widget panel-log', dataset: { widget: def.id } }, def.label ? h('h2', { text: def.label }) : null, controls, h('div', { class: 'term-frame' }, term)),
    watch: ['log'],
    update: paint,
  };
}

// ---- botões de ação (barra e widget `actions`) ----
export function actionButton(ctx, action) {
  let pending = false;
  let enabled = true;
  const btn = h('button', { class: `btn ${action.style === 'primary' ? 'btn-primary' : action.style === 'danger' ? 'btn-danger' : ''}`, type: 'button', text: action.label });
  const paint = () => { btn.disabled = pending || !enabled; };
  btn.addEventListener('click', async () => {
    pending = true;
    paint();
    try {
      await performAction(ctx.botId, action);
    } finally {
      pending = false;
      paint();
    }
  });
  return { el: btn, update: (s) => { enabled = actionEnabled(action, effectiveState(s)); paint(); } };
}

function actionsWidget(def, ctx) {
  const parts = def.actions.map((id) => ctx.actions.get(id)).filter(Boolean).map((action) => {
    if (action.inline && action.fields && action.fields.length) {
      const form = inlineActionForm(ctx.botId, action);
      return { el: form.el, update: (s) => form.setEnabled(actionEnabled(action, effectiveState(s))) };
    }
    return actionButton(ctx, action);
  });
  const buttons = parts.filter((p) => p.el.tagName === 'BUTTON');
  const forms = parts.filter((p) => p.el.tagName !== 'BUTTON');
  return {
    el: titled(def, forms.map((f) => f.el), buttons.length ? h('div', { class: 'actions' }, buttons.map((b) => b.el)) : null),
    watch: ['status', 'session'],
    update: (s) => parts.forEach((p) => p.update(s)),
  };
}

// ---- editor de mensagens: resumo + botão que abre o modal ----
function messageEditorWidget(def, ctx) {
  const summary = h('p', { class: 'panel-text' });
  const hint = def.hint ? h('p', { class: 'hint', text: def.hint }) : null;
  return {
    el: titled(def, summary, hint, h('div', { class: 'actions' },
      h('button', { class: 'btn', type: 'button', text: def.button_label || 'Editar mensagem', onclick: () => openMessageEditor(ctx, def) }))),
    watch: ['values'],
    update(s) {
      const value = valueOf(s, def.id);
      const presets = (value && value.presets) || [];
      const chosen = presets.find((p) => p.selected) || null;
      summary.textContent = chosen
        ? `Modelo em uso: ${chosen.name}. ${chosen.text.length > 160 ? `${chosen.text.slice(0, 160)}…` : chosen.text}`
        : presets.length ? 'Nenhum modelo em uso. Abra o editor para escolher.' : 'Nenhum modelo cadastrado ainda.';
    },
  };
}

const BUILDERS = { status: statusWidget, stats: statsWidget, progress: progressWidget, text: textWidget, table: tableWidget, log: logWidget, actions: actionsWidget, message_editor: messageEditorWidget };

// Widget de tipo desconhecido vira um aviso discreto (o host já recusa esquema inválido).
export function createWidget(def, ctx) {
  const build = BUILDERS[def.type];
  if (!build) return { el: h('p', { class: 'muted small', text: `Widget "${def.id}" de tipo não suportado.` }), watch: [], update() {} };
  return build(def, ctx);
}
