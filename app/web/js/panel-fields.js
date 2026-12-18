// Campos dos esquemas de ação (text, textarea, number, select, checkbox, date, file) e o envio
// de ações ao bot. Tudo montado com h()/textContent: o esquema vem de arquivo de terceiro.
import { h } from './dom.js';
import { api, MAX_UPLOAD_BYTES } from './api.js';
import { toast, confirmDialog, openModal, field } from './ui.js';
import { resolveDate, uploadName } from './panel-logic.js';

const TEXT_MAX = 200;
const TEXTAREA_MAX = 5000;

// Mensagem do erro + detalhes por campo (422), para o operador saber o que corrigir.
export function describeError(err) {
  const base = (err && err.message) || 'Algo deu errado.';
  const details = (err && err.details) || [];
  if (!details.length) return base;
  return `${base} ${details.map((d) => d.message).filter(Boolean).join(' ')}`.trim();
}

function textControl(def, tag) {
  const textarea = tag === 'textarea';
  return h(textarea ? 'textarea' : 'input', {
    class: 'input', type: textarea ? null : 'text', rows: textarea ? def.rows || 4 : null,
    maxlength: def.max_length || (textarea ? TEXTAREA_MAX : TEXT_MAX), value: def.default ?? '', autocomplete: 'off', spellcheck: 'false',
  });
}

function dateControl(def) {
  return h('input', { class: 'input', type: 'date', value: resolveDate(def.default) || '', min: resolveDate(def.min_date), max: resolveDate(def.max_date) });
}

function numberControl(def) {
  return h('input', { class: 'input', type: 'number', inputmode: def.integer ? 'numeric' : 'decimal', step: def.integer ? '1' : 'any', min: def.min, max: def.max, value: def.default ?? '' });
}

function selectControl(def) {
  const select = h('select', { class: 'input' }, (def.options || []).map((o) => h('option', { value: o.value, text: o.label })));
  if (def.default !== undefined) select.value = String(def.default);
  return select;
}

export function buildControl(def) {
  switch (def.type) {
    case 'textarea': return textControl(def, 'textarea');
    case 'number': return numberControl(def);
    case 'select': return selectControl(def);
    case 'date': return dateControl(def);
    case 'file': return h('input', { class: 'input', type: 'file', accept: (def.accept || []).join(',') });
    case 'checkbox': return h('input', { type: 'checkbox', checked: Boolean(def.default) });
    default: return textControl(def, 'input');
  }
}

export function wrapControl(def, control) {
  if (def.type !== 'checkbox') return field(def.label + (def.required ? ' *' : ''), control, def.help);
  return h('label', { class: 'check' }, control, h('span', { text: def.label }), def.help ? h('span', { class: 'hint', text: def.help }) : null);
}

function failIf(cond, message) {
  if (cond) throw new Error(message);
}

function readValue(def, control) {
  const label = def.label;
  switch (def.type) {
    case 'checkbox': return control.checked;
    case 'file': {
      const file = control.files && control.files[0];
      failIf(def.required && !file, `Escolha um arquivo em "${label}".`);
      failIf(file && file.size > MAX_UPLOAD_BYTES, 'O arquivo passa do limite de 10 MB.');
      return file || undefined;
    }
    case 'number': {
      if (control.value === '') {
        failIf(def.required, `Preencha "${label}".`);
        return undefined;
      }
      const n = Number(control.value);
      failIf(!Number.isFinite(n), `"${label}" precisa ser um número.`);
      failIf(def.integer && !Number.isInteger(n), `"${label}" precisa ser um número inteiro.`);
      failIf(def.min !== undefined && n < def.min, `"${label}" precisa ser pelo menos ${def.min}.`);
      failIf(def.max !== undefined && n > def.max, `"${label}" precisa ser no máximo ${def.max}.`);
      return n;
    }
    case 'date': {
      const v = control.value;
      failIf(def.required && !v, `Informe "${label}".`);
      failIf(v && def.min_date && v < resolveDate(def.min_date), `"${label}" é anterior ao permitido.`);
      failIf(v && def.max_date && v > resolveDate(def.max_date), `"${label}" é posterior ao permitido.`);
      return v || undefined;
    }
    default: {
      const v = control.value;
      failIf(def.required && !String(v).trim(), `Preencha "${label}".`);
      return v === '' ? undefined : v;
    }
  }
}

// Envia o arquivo pela rota de upload existente (nome com data/hora na frente) e devolve só o nome.
async function uploadFile(botId, file) {
  const renamed = new File([file], uploadName(file.name), { type: file.type });
  const res = await api.upload(botId, renamed);
  return (res && res.name) || renamed.name;
}

// Monta os campos de uma ação. collect(beforeUpload) valida, pede a confirmação (beforeUpload) e só então
// envia arquivos; devolve os args, ou null se a confirmação foi recusada. Lança Error com texto para o operador.
export function buildFields(botId, defs) {
  const items = (defs || []).map((def) => ({ def, control: buildControl(def) }));
  // Data com padrão "hoje": se o operador não mexeu, vale o dia de agora (a tela pode ter ficado aberta
  // desde ontem). Quando ele escolhe uma data, a escolha é respeitada.
  const untouched = new Set(items.filter(({ def }) => def.type === 'date' && def.default === 'today').map(({ control }) => control));
  items.forEach(({ control }) => control.addEventListener('input', () => untouched.delete(control)));
  const refreshToday = () => {
    for (const { def, control } of items) {
      if (!untouched.has(control)) continue;
      control.value = resolveDate('today');
      control.max = resolveDate(def.max_date) || '';
    }
  };
  const el = h('div', { class: 'form-grid' }, items.map(({ def, control }) => wrapControl(def, control)));
  const collect = async (beforeUpload) => {
    refreshToday();
    const values = items.map(({ def, control }) => [def, readValue(def, control)]);
    if (beforeUpload && !(await beforeUpload())) return null;
    const args = {};
    for (const [def, value] of values) {
      if (value === undefined) continue;
      args[def.id] = def.type === 'file' ? await uploadFile(botId, value) : value;
    }
    return args;
  };
  const reset = () => {
    for (const { def, control } of items) {
      if (def.type === 'file') control.value = '';
      else if (def.type === 'checkbox') control.checked = Boolean(def.default);
      else if (def.type === 'date') {
        control.value = resolveDate(def.default) || '';
        if (def.default === 'today') untouched.add(control);
      } else control.value = def.default ?? '';
    }
  };
  return { el, collect, reset, count: items.length };
}

// Valida, confirma, envia arquivos e manda o comando. { done } ou { cancelled } ou { error }.
export async function submitAction(botId, action, form) {
  const confirm = action.confirm
    ? () => confirmDialog({ title: action.label, message: action.confirm, confirmLabel: action.label, danger: action.style === 'danger' })
    : null;
  let args;
  try {
    args = await form.collect(confirm);
  } catch (err) {
    return { error: describeError(err) };
  }
  if (args === null) return { cancelled: true };
  try {
    await api.command(botId, action.id, args);
  } catch (err) {
    return { error: describeError(err) };
  }
  return { done: true };
}

const openDialogs = new Set(); // "bot/ação": um modal por ação; clicar de novo não empilha outro

function actionDialog(botId, action) {
  const key = `${botId}/${action.id}`;
  if (openDialogs.has(key)) return;
  openDialogs.add(key);
  const form = buildFields(botId, action.fields);
  const errorEl = h('p', { class: 'error-text', role: 'alert', hidden: true });
  const submit = h('button', { class: `btn ${action.style === 'danger' ? 'btn-danger' : 'btn-primary'}`, type: 'submit', text: action.label });
  let modal = null;
  const body = h('form', { class: 'stack', novalidate: true, onsubmit: async (e) => {
    e.preventDefault();
    submit.disabled = true;
    errorEl.hidden = true;
    const res = await submitAction(botId, action, form);
    submit.disabled = false;
    if (res.done) modal.close();
    else if (res.error) {
      errorEl.textContent = res.error;
      errorEl.hidden = false;
    }
  } }, form.el, errorEl,
  h('div', { class: 'actions end' }, h('button', { class: 'btn', type: 'button', text: 'Cancelar', onclick: () => modal.close() }), submit));
  modal = openModal({ title: action.label, content: body, onClose: () => openDialogs.delete(key) });
}

// Ação clicada na barra ou num botão: com campos (e sem inline) abre o modal; sem campos confirma e envia.
export async function performAction(botId, action) {
  if (action.fields && action.fields.length) {
    actionDialog(botId, action);
    return;
  }
  const res = await submitAction(botId, action, buildFields(botId, []));
  if (res.error) toast(res.error, 'error');
}

// Campos "inline": ficam sempre visíveis dentro do widget `actions`, com o botão da ação ao lado.
// setEnabled(false) bloqueia o botão (ação fora do `when` do estado atual).
export function inlineActionForm(botId, action) {
  const form = buildFields(botId, action.fields);
  const errorEl = h('p', { class: 'error-text', role: 'alert', hidden: true });
  const submit = h('button', { class: `btn ${action.style === 'danger' ? 'btn-danger' : 'btn-primary'}`, type: 'submit', text: action.label });
  let enabled = true;
  let busy = false;
  const paint = () => { submit.disabled = busy || !enabled; };
  const el = h('form', { class: 'inline-action', novalidate: true, onsubmit: async (e) => {
    e.preventDefault();
    busy = true;
    paint();
    errorEl.hidden = true;
    const res = await submitAction(botId, action, form);
    busy = false;
    paint();
    if (res.done) form.reset();
    else if (res.error) {
      errorEl.textContent = res.error;
      errorEl.hidden = false;
    }
  } }, form.el, errorEl, h('div', { class: 'actions' }, submit));
  return { el, setEnabled: (value) => { enabled = value; paint(); } };
}
