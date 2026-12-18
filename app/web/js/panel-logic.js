// Lógica pura do painel de bot (sem DOM, sem rede): estado da sessão, aplicação de operações
// do evento "panel", filtros e TSV. É a parte testável com `node --test app/tests/web`.
// O estado da sessão é mutável de propósito: tabelas de até 5000 linhas são atualizadas
// no lugar (Map por chave) em vez de copiadas a cada lote de 300 ms.
import { fmtInt, fmtMoney, fmtDateTime } from './format.js';

export const LOG_RING = 500;
export const MAX_TABLE_ROWS = 20000; // teto do cliente por tabela (o host já limita em 5000)
export const MAX_RESULT_ROWS = 20000;
export const MAX_LIMITS = 50;
export const RESULTS_MAX = 20;
export const NO_STATUS_LABEL = '(sem status)';

// estado -> [rótulo, tom do selo]
export const STATE_INFO = {
  none: ['Sem sessão', 'muted'],
  starting: ['Iniciando', 'info'],
  idle: ['Ocioso', 'muted'],
  running: ['Rodando', 'info'],
  paused: ['Pausado', 'warn'],
  stopping: ['Parando', 'warn'],
  done: ['Concluído', 'ok'],
  error: ['Erro', 'err'],
  ended: ['Sessão encerrada', 'muted'],
};
const BLOCKED_BY_DEFAULT = new Set(['starting', 'stopping', 'ended', 'none']);

export function stateInfo(state) {
  return STATE_INFO[state] || [state || '—', 'muted'];
}

// Objetos cujas chaves vêm do bot (ids de widget, de tabela) não herdam de Object.prototype:
// um id como "constructor" não pode devolver uma função do protótipo.
const plain = (...sources) => Object.assign(Object.create(null), ...sources);

export function newSession(botId) {
  return {
    botId, panel: false, loaded: false, executionId: null, seq: 0, session: 'none', state: 'idle', endStatus: null,
    status: { message: '', current: '' }, values: plain(), tables: new Map(), stamps: new Map(), stampSeq: 0, tableKeys: plain(), log: [], results: [], prompts: [], limits: [],
  };
}

export const valueOf = (s, id) => (Object.hasOwn(s.values, id) ? s.values[id] : undefined);
export const toneOf = (tones, value) => (tones && Object.hasOwn(tones, String(value)) ? tones[String(value)] : undefined);

// Mapa tabela -> coluna-chave, lido do esquema `ui` do bot.
export function tableKeys(ui) {
  const keys = plain();
  for (const w of (ui && ui.widgets) || []) if (w.type === 'table') keys[w.id] = w.key;
  return keys;
}

// Estado que vale para habilitar ações: "ended" e "none" não existem no esquema e bloqueiam tudo.
export function effectiveState(s) {
  if (!s.panel) return 'none';
  if (s.session === 'ended') return 'ended';
  if (s.session === 'starting') return 'starting';
  return s.state || 'idle';
}

export function actionEnabled(action, state) {
  if (state === 'ended' || state === 'none') return false;
  if (Array.isArray(action.when) && action.when.length) return action.when.includes(state);
  return !BLOCKED_BY_DEFAULT.has(state);
}

const keyOf = (value) => (value === null || value === undefined ? null : String(value));

function tableOf(s, id) {
  if (!s.tables.has(id)) s.tables.set(id, new Map());
  return s.tables.get(id);
}

function loadTable(s, id, rows) {
  const map = new Map();
  const col = s.tableKeys[id];
  for (const row of rows || []) {
    if (map.size >= MAX_TABLE_ROWS) {
      addLimit(s, id, `A tela mostra no máximo ${MAX_TABLE_ROWS} linhas desta tabela.`);
      break;
    }
    const k = col ? keyOf(row[col]) : null;
    if (k !== null) map.set(k, row);
  }
  s.tables.set(id, map);
}

// Aviso de limite sem repetição (o host manda um por alvo; o cliente também deduplica).
function addLimit(s, target, message) {
  if (s.limits.some((l) => l.target === target && l.message === message) || s.limits.length >= MAX_LIMITS) return false;
  s.limits.push({ target, message });
  return true;
}

function capResult(result) {
  const rows = Array.isArray(result.rows) ? result.rows : undefined;
  return rows && rows.length > MAX_RESULT_ROWS ? { ...result, rows: rows.slice(0, MAX_RESULT_ROWS), truncated: true } : result;
}

export function applySnapshot(s, snap) {
  s.panel = true;
  s.loaded = true;
  s.executionId = snap.execution_id ?? null;
  s.seq = Number(snap.seq) || 0;
  s.session = snap.session || 'running';
  s.state = snap.state || 'idle';
  s.endStatus = snap.end_status || null;
  s.status = { message: (snap.status && snap.status.message) || '', current: (snap.status && snap.status.current) || '' };
  s.values = plain(snap.values);
  s.tables = new Map();
  s.stamps = new Map();
  for (const [id, table] of Object.entries(snap.tables || {})) loadTable(s, id, table && table.rows);
  s.log = (snap.log || []).slice(-LOG_RING);
  s.results = (snap.results || []).slice(-RESULTS_MAX).map(capResult);
  s.prompts = [...(snap.prompts || [])];
  s.limits = [];
  for (const l of snap.limits || []) addLimit(s, l.target, String(l.message || ''));
}

// Painel inexistente no host (404): sessão "sem sessão", pronta para "Iniciar sessão".
export function clearPanel(s) {
  const keys = s.tableKeys;
  Object.assign(s, newSession(s.botId), { tableKeys: keys, loaded: true });
  s.executionId = null;
}

function upsertRows(s, op, dirty) {
  const col = s.tableKeys[op.table];
  if (!col) return;
  const map = tableOf(s, op.table);
  if (!s.stamps.has(op.table)) s.stamps.set(op.table, new Map());
  const stamps = s.stamps.get(op.table);
  for (const row of op.rows || []) {
    const k = keyOf(row && row[col]);
    if (k === null) continue;
    const old = map.get(k);
    if (!old && map.size >= MAX_TABLE_ROWS) {
      if (addLimit(s, op.table, `A tela mostra no máximo ${MAX_TABLE_ROWS} linhas desta tabela.`)) dirty.add('limits');
      continue;
    }
    map.set(k, old ? { ...old, ...row } : { ...row });
    stamps.set(k, ++s.stampSeq);
  }
  for (const k of op.remove || []) {
    map.delete(String(k));
    stamps.delete(String(k));
  }
  dirty.add(`table:${op.table}`);
}

function clearTarget(s, target, dirty) {
  if (target === '*') {
    s.tables.forEach((map) => map.clear());
    s.stamps.clear();
    s.log = [];
    dirty.add('*');
  } else if (target === 'log') {
    s.log = [];
    dirty.add('log');
  } else if (s.tables.has(target)) {
    s.tables.get(target).clear();
    s.stamps.delete(target);
    dirty.add(`table:${target}`);
  }
}

function upsertResult(s, summary) {
  const i = s.results.findIndex((r) => r.id === summary.id);
  if (i >= 0) s.results[i] = { ...s.results[i], ...summary };
  else s.results.push({ ...summary });
  if (s.results.length > RESULTS_MAX) s.results.shift();
}

// Aplica uma operação e devolve o conjunto de chaves "sujas" (o que a tela precisa repintar).
export function applyOp(s, op) {
  const dirty = new Set();
  switch (op && op.op) {
    case 'status':
      if (op.state) s.state = op.state;
      s.status = { message: op.message || '', current: op.current || '' };
      dirty.add('status');
      break;
    case 'set':
      s.values = plain(s.values, op.values);
      dirty.add('values');
      break;
    case 'rows':
      upsertRows(s, op, dirty);
      break;
    case 'log':
      s.log.push({ ts: op.ts || new Date().toISOString(), level: op.level || 'info', message: String(op.message ?? '') });
      if (s.log.length > LOG_RING) s.log.splice(0, s.log.length - LOG_RING);
      dirty.add('log');
      break;
    case 'clear':
      clearTarget(s, op.target, dirty);
      break;
    case 'result':
      if (op.result) upsertResult(s, op.result);
      dirty.add('results');
      break;
    case 'result_removed': // resultado antigo saiu pelo limite de 20 do host
      s.results = s.results.filter((r) => r.id !== op.id);
      dirty.add('results');
      break;
    case 'prompt':
      if (op.prompt && !s.prompts.some((p) => p.id === op.prompt.id)) s.prompts.push(op.prompt);
      dirty.add('prompts');
      break;
    case 'prompt_closed':
      s.prompts = s.prompts.filter((p) => p.id !== op.id);
      dirty.add('prompts');
      break;
    case 'session':
      s.session = op.session || s.session;
      if (op.status) s.endStatus = op.status;
      dirty.add('session');
      dirty.add('status');
      break;
    case 'limit':
      if (addLimit(s, op.target, String(op.message || ''))) dirty.add('limits');
      break;
    default:
      break;
  }
  return dirty;
}

// Resultado: "applied" (ops aplicadas), "stale" (já visto), "resync" (precisa da foto completa).
export function applyEvent(s, data) {
  const none = new Set();
  if (!s.panel || !s.loaded) return { outcome: 'resync', dirty: none };
  if (data.resync) return { outcome: 'resync', dirty: none };
  if (s.executionId !== null && data.execution_id !== undefined && data.execution_id !== s.executionId) return { outcome: 'resync', dirty: none };
  const from = Number(data.seq_from);
  const to = Number(data.seq_to);
  if (!Number.isInteger(from) || !Number.isInteger(to)) return { outcome: 'resync', dirty: none };
  if (to <= s.seq) return { outcome: 'stale', dirty: none };
  if (from !== s.seq + 1) return { outcome: 'resync', dirty: none };
  const dirty = new Set();
  for (const op of data.ops || []) applyOp(s, op).forEach((k) => dirty.add(k));
  s.seq = to;
  return { outcome: 'applied', dirty };
}

// Linhas para desenhar sem copiar a tabela inteira: sem filtro e na ordem original só percorre até `cap`.
// recent: linhas mais recentemente atualizadas primeiro (útil para acompanhar um lote em andamento).
export function visibleRows(s, tableId, columns, { query = '', cap, recent = false }) {
  const map = s.tables.get(tableId);
  if (!map) return { rows: [], total: 0, matched: 0 };
  const q = String(query).trim().toLowerCase();
  if (!q && !recent) {
    const rows = [];
    for (const row of map.values()) {
      if (rows.length >= cap) break;
      rows.push(row);
    }
    return { rows, total: map.size, matched: map.size };
  }
  const matched = [];
  for (const entry of map) if (!q || hayOf(entry[1], columns).includes(q)) matched.push(entry);
  if (recent) {
    const st = s.stamps.get(tableId) || new Map();
    matched.sort((a, b) => (st.get(b[0]) || 0) - (st.get(a[0]) || 0));
  }
  return { rows: matched.slice(0, cap).map((e) => e[1]), total: map.size, matched: matched.length };
}

export const rowsOf = (s, tableId) => (s.tables.has(tableId) ? [...s.tables.get(tableId).values()] : []);

const hayCache = new WeakMap();
function hayOf(row, columns) {
  let hay = hayCache.get(row);
  if (hay === undefined) {
    hay = columns.map((c) => String(row[c.id] ?? '')).join('\u0001').toLowerCase();
    hayCache.set(row, hay);
  }
  return hay;
}

export function filterRows(rows, columns, query) {
  const q = String(query || '').trim().toLowerCase();
  if (!q) return rows;
  return rows.filter((row) => hayOf(row, columns).includes(q));
}

const cleanCell = (v) => String(v ?? '').replace(/[\t\r\n]+/g, ' ');

// TSV para colar em planilha: CRLF entre linhas; tabs e quebras dentro da célula viram espaço.
// As células são copiadas como estão (sem apóstrofo contra fórmulas: decisão do operador, +55 precisa passar).
export function toTsv(columns, rows, { header = false } = {}) {
  const lines = rows.map((row) => row.map(cleanCell).join('\t'));
  if (header) lines.unshift(columns.map((c) => cleanCell(c.label)).join('\t'));
  return lines.join('\r\n');
}

// Agrupa as linhas de um resultado pelo valor da coluna de status. Sem status_column: [].
export function statusGroups(result) {
  const idx = (result.columns || []).findIndex((c) => c.id === result.status_column);
  if (idx < 0) return [];
  const groups = new Map();
  for (const row of result.rows || []) {
    const label = String(row[idx] ?? '').trim() || NO_STATUS_LABEL;
    if (!groups.has(label)) groups.set(label, []);
    groups.get(label).push(row);
  }
  return [...groups].map(([status, rows]) => ({ status, rows }));
}

export function formatDuration(seconds) {
  const total = Math.max(0, Math.floor(Number(seconds) || 0));
  const pad = (n) => String(n).padStart(2, '0');
  const h = Math.floor(total / 3600);
  const m = Math.floor((total % 3600) / 60);
  const sec = total % 60;
  return h > 0 ? `${h}:${pad(m)}:${pad(sec)}` : `${pad(m)}:${pad(sec)}`;
}

export function formatCell(value, format) {
  if (value === null || value === undefined) return '';
  switch (format) {
    case 'number': return typeof value === 'number' ? fmtInt(value) : String(value);
    case 'money': return Number.isFinite(Number(value)) && value !== '' ? fmtMoney(value) : String(value);
    case 'date': {
      const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(String(value));
      return m ? `${m[3]}/${m[2]}/${m[1]}` : String(value);
    }
    case 'datetime': return Number.isNaN(Date.parse(value)) ? String(value) : fmtDateTime(value);
    default: return String(value);
  }
}

const pad2 = (n) => String(n).padStart(2, '0');
// Data local (não UTC): às 22h no Brasil o dia em UTC já seria o seguinte.
export const todayISO = (now = new Date()) => `${now.getFullYear()}-${pad2(now.getMonth() + 1)}-${pad2(now.getDate())}`;

// "today" ou AAAA-MM-DD -> AAAA-MM-DD.
export const resolveDate = (value, now = new Date()) => (value === 'today' ? todayISO(now) : value);

// Prefixo de data e hora para o arquivo enviado não colidir (a rota de upload responde 409 em nome repetido).
export function uploadName(name, now = new Date()) {
  const stamp = `${todayISO(now).replaceAll('-', '')}-${pad2(now.getHours())}${pad2(now.getMinutes())}${pad2(now.getSeconds())}`;
  return `${stamp}_${name}`;
}
