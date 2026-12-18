// Lógica pura do formulário de configurações (sem DOM): habilitação, validação, confirmação e payload.
// O esquema vem de arquivo de terceiro; aqui só se compara e se lê, nunca se executa.
// `values`: valor atual de cada campo comum (como digitado). `secrets`: { id: { hasValue, text?, clear? } }.
import { resolveDate } from './panel-logic.js';

const DEFAULT_TEXT_MAX = 200;
const DEFAULT_TEXTAREA_MAX = 5000;
const DEFAULT_SECRET_MAX = 200;
const GENERAL_GROUP = 'Geral';

export const isSecret = (def) => def.type === 'secret';

const isBlank = (v) => v === undefined || v === null || (typeof v === 'string' && v.trim() === '');

// Igualdade entre o valor lido do DOM (texto) e o do esquema (pode ser número): compara escalares como texto.
export function sameValue(a, b) {
  if (a === undefined || a === null || b === undefined || b === null) return a === b;
  return String(a) === String(b);
}

// enabled_if: { field, equals }. Compara com o valor atual do outro campo.
export function isEnabled(def, values) {
  const cond = def.enabled_if;
  if (!cond) return true;
  return sameValue(values[cond.field], cond.equals);
}

// Valor que o PUT leva de fato: o digitado, ou o default quando o campo está desabilitado.
function effectiveValue(def, values) {
  if (isEnabled(def, values)) return values[def.id];
  return def.type === 'date' ? resolveDate(def.default) : def.default;
}

// Valor inicial de cada campo comum: o salvo, ou o default. Segredos nunca entram aqui.
export function initialValues(fields, saved) {
  const out = {};
  for (const def of fields) {
    if (isSecret(def)) continue;
    const has = saved && saved[def.id] !== undefined && saved[def.id] !== null;
    if (has) out[def.id] = saved[def.id];
    else if (def.default !== undefined) out[def.id] = def.type === 'date' ? resolveDate(def.default) : def.default;
    else out[def.id] = def.type === 'checkbox' ? false : '';
  }
  return out;
}

function numberOf(raw) {
  if (typeof raw === 'number') return raw;
  return Number(String(raw).trim().replace(',', '.'));
}

// Converte o valor digitado para o tipo do campo; undefined = vazio.
function typed(def, raw) {
  if (def.type === 'checkbox') return Boolean(raw);
  if (isBlank(raw)) return undefined;
  if (def.type === 'select') {
    const option = (def.options || []).find((o) => sameValue(o.value, raw));
    return option ? option.value : raw; // devolve o valor como está no esquema
  }
  return def.type === 'number' ? numberOf(raw) : raw;
}

function checkNumber(def, n) {
  if (!Number.isFinite(n)) return `"${def.label}" precisa ser um número.`;
  if (def.integer && !Number.isInteger(n)) return `"${def.label}" precisa ser um número inteiro.`;
  if (def.min !== undefined && n < def.min) return `"${def.label}" precisa ser pelo menos ${def.min}.`;
  if (def.max !== undefined && n > def.max) return `"${def.label}" precisa ser no máximo ${def.max}.`;
  return '';
}

function checkDate(def, v) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(v)) return `"${def.label}" precisa ser uma data válida.`;
  if (def.min_date && v < resolveDate(def.min_date)) return `"${def.label}" é anterior ao permitido.`;
  if (def.max_date && v > resolveDate(def.max_date)) return `"${def.label}" é posterior ao permitido.`;
  return '';
}

function checkText(def, v) {
  const max = def.max_length || (def.type === 'textarea' ? DEFAULT_TEXTAREA_MAX : DEFAULT_TEXT_MAX);
  return String(v).length > max ? `"${def.label}" passa de ${max} caracteres.` : '';
}

function checkValue(def, v) {
  switch (def.type) {
    case 'number': return checkNumber(def, v);
    case 'date': return checkDate(def, v);
    case 'select': return (def.options || []).some((o) => sameValue(o.value, v)) ? '' : `Escolha uma opção válida em "${def.label}".`;
    case 'checkbox': return '';
    default: return checkText(def, v);
  }
}

function checkSecret(def, secret) {
  const state = secret || {};
  const text = state.text || '';
  if (text.length > (def.max_length || DEFAULT_SECRET_MAX)) return `"${def.label}" passa de ${def.max_length || DEFAULT_SECRET_MAX} caracteres.`;
  const willHave = Boolean(text) || (Boolean(state.hasValue) && !state.clear);
  return def.required && !willHave ? `Preencha "${def.label}".` : '';
}

// Devolve [{ field, message }]. Campos desabilitados (enabled_if) não são validados.
export function validateSettings(fields, values, secrets) {
  const errors = [];
  for (const def of fields) {
    if (!isEnabled(def, values)) continue;
    const message = isSecret(def) ? checkSecret(def, (secrets || {})[def.id]) : checkField(def, values[def.id]);
    if (message) errors.push({ field: def.id, message });
  }
  return errors;
}

function checkField(def, raw) {
  const v = typed(def, raw);
  if (v === undefined) return def.required ? `Preencha "${def.label}".` : '';
  return checkValue(def, v);
}

// Corpo do PUT. Segredo: texto novo = define; apagar = {clear:true}; resto = ausente (mantém).
// Campo desabilitado vai com o default (ou fica de fora); vazio fica de fora (volta ao default no host).
export function buildPayload(fields, values, secrets) {
  const out = {};
  for (const def of fields) {
    if (isSecret(def)) {
      if (!isEnabled(def, values)) continue;
      const s = (secrets || {})[def.id] || {};
      if (s.text) out[def.id] = s.text;
      else if (s.clear) out[def.id] = { clear: true };
      continue;
    }
    const v = typed(def, effectiveValue(def, values));
    if (v !== undefined) out[def.id] = v;
  }
  return { values: out };
}

// Mensagens de confirm_on cujo valor efetivo (o mesmo que o PUT leva) bate com o gatilho.
export function confirmMessages(fields, values) {
  return fields
    .filter((def) => def.confirm_on && !isSecret(def) && sameValue(typed(def, effectiveValue(def, values)), def.confirm_on.equals))
    .map((def) => def.confirm_on.message || `Confirmar "${def.label}"?`);
}

// Grupos na ordem do esquema; campos fora de qualquer grupo vão para "Geral", no fim.
export function groupFields(settings) {
  const fields = (settings && settings.fields) || [];
  const byId = new Map(fields.map((f) => [f.id, f]));
  const used = new Set();
  const groups = [];
  for (const g of (settings && settings.groups) || []) {
    const list = (g.fields || []).map((id) => byId.get(id)).filter((f) => f && !used.has(f.id));
    list.forEach((f) => used.add(f.id));
    if (list.length) groups.push({ label: g.label, fields: list });
  }
  const loose = fields.filter((f) => !used.has(f.id));
  if (loose.length) groups.push({ label: GENERAL_GROUP, fields: loose });
  return groups;
}

// Separa os details do 422 em erros por campo conhecido e mensagens gerais.
export function detailsByField(details, fields) {
  const known = new Set(fields.map((f) => f.id));
  const byField = {};
  const general = [];
  for (const d of details || []) {
    if (!d || !d.message) continue;
    if (d.field && known.has(d.field) && !byField[d.field]) byField[d.field] = d.message;
    else general.push(d.message);
  }
  return { byField, general };
}

const secretKey = (s) => `${s && s.text ? 'T' : ''}${s && s.clear ? 'C' : ''}`;

// Algo mudou desde a abertura? Compara valores e a intenção sobre segredos (novo texto / apagar).
export function isDirty(initial, current) {
  if (JSON.stringify(initial.values) !== JSON.stringify(current.values)) return true;
  const ids = new Set([...Object.keys(initial.secrets || {}), ...Object.keys(current.secrets || {})]);
  for (const id of ids) {
    if (secretKey(initial.secrets && initial.secrets[id]) !== secretKey(current.secrets && current.secrets[id])) return true;
  }
  return false;
}
