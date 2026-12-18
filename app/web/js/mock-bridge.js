// MODO DE DESENVOLVIMENTO. Simula chrome.webview com dados realistas para desenvolver e testar a
// interface num navegador comum, sem AutoHotkey. Só é importado por boot.js quando NÃO existe um
// chrome.webview real e a URL tem ?mock=1 (ou localStorage.orchMock). No app, nunca carrega.
// Cenários extras: ?mock=1&scenario=empty (sem dados) e ?mock=1&scenario=error (todas as rotas falham).

import { PANEL_BOT_DEFS, PANEL_MESSAGES, createPanelMock } from './mock-panel.js';
import { createConfigMock, SETTINGS_RELATORIO } from './mock-config.js';

const SCENARIO = new URLSearchParams(location.search).get('scenario') || '';
const DAY_MS = 86400000;
const MINUTE = 60000;
const FACTORS = [0.82, 0.94, 1.05, 0.88, 1.0, 0.9, 1.22]; // o último é "hoje"

function rng(seed) {
  let a = seed;
  return () => {
    a |= 0; a = (a + 0x6d2b79f5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}
const rand = rng(20260);
const pick = (list) => list[Math.floor(rand() * list.length)];
const iso = (ms) => new Date(ms).toISOString();
const dayKey = (ms) => {
  const d = new Date(ms);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
};

const BOT_DEFS = [
  { id: 'conciliador-nfe', name: 'Conciliador de NF-e', version: '2.4.1', type: 'AutoHotkey v2', description: 'Cruza as notas fiscais recebidas com o ERP e marca as divergências.', minutes_saved: 0, minutes_per_item: 1.6, timeout_seconds: 1800, base: { runs: 6, items: 38, ok: 0.97 }, mode: 'medido' },
  { id: 'relatorio-diario', name: 'Relatório Diário', version: '1.8.0', type: 'AutoHotkey v2', description: 'Consolida as planilhas do dia e envia o resumo por e-mail.', minutes_saved: 35, minutes_per_item: 0, timeout_seconds: 600, base: { runs: 3, items: 0, ok: 1 }, mode: 'estimado' },
  { id: 'cadastro-clientes', name: 'Cadastro de Clientes', version: '3.0.2', type: 'AutoHotkey v2', description: 'Lê as fichas da caixa de entrada e cadastra cada cliente no sistema.', minutes_saved: 20, minutes_per_item: 2, timeout_seconds: 3600, base: { runs: 5, items: 21, ok: 0.92 }, mode: 'misto' },
  { id: 'extrator-boletos', name: 'Extrator de Boletos', version: '1.2.5', type: 'AutoHotkey v2', description: 'Extrai valor, vencimento e beneficiário dos boletos em PDF.', minutes_saved: 0, minutes_per_item: 0.9, timeout_seconds: 900, base: { runs: 8, items: 26, ok: 0.95 }, mode: 'medido' },
  { id: 'backup-planilhas', name: 'Backup de Planilhas', version: '1.0.7', type: 'AutoHotkey v2', description: 'Copia as planilhas críticas para a pasta de rede.', minutes_saved: 12, minutes_per_item: 0, timeout_seconds: 300, base: { runs: 4, items: 0, ok: 0.75 }, mode: 'estimado' },
  ...PANEL_BOT_DEFS, // bots de exemplo com painel (protocolo 2): ver mock-panel.js
].map((def) => ({ ...def, settingsMode: def.mode, ...(def.id === 'relatorio-diario' ? { settings: SETTINGS_RELATORIO } : {}) })); // relatorio: bot sem painel, só com configurações

const MESSAGES = {
  'conciliador-nfe': [['INFO', 'Lendo lote de notas da caixa de entrada'], ['INFO', 'NF-e 35241103 conciliada com o pedido 88412'], ['INFO', 'NF-e 35241104 conciliada com o pedido 88413'], ['DEBUG', 'Cache do ERP renovado (214 registros)'], ['WARN', 'Divergência de R$ 12,40 na NF-e 35241107'], ['INFO', 'Item processado: 1 nota']],
  'relatorio-diario': [['INFO', 'Abrindo planilha consolidada'], ['INFO', 'Somando vendas do dia'], ['INFO', 'Gerando gráfico de pizza'], ['INFO', 'Resumo enviado para 4 destinatários']],
  'cadastro-clientes': [['INFO', 'Ficha lida: cliente ***.***.***-09'], ['INFO', 'Cadastro criado no sistema'], ['WARN', 'Telefone sem DDD, usando o da cidade'], ['INFO', 'Item processado: 1 cliente']],
  'extrator-boletos': [['INFO', 'Abrindo PDF boleto-0412.pdf'], ['INFO', 'Valor R$ 1.240,00, vencimento 12/12'], ['DEBUG', 'OCR com confiança 0,98'], ['INFO', 'Item processado: 1 boleto']],
  'backup-planilhas': [['INFO', 'Copiando vendas.xlsx'], ['INFO', 'Copiando estoque.xlsx'], ['ERROR', 'Falha ao acessar \\\\servidor\\backup: caminho de rede indisponível'], ['INFO', 'Nova tentativa em 30 s']],
  ...PANEL_MESSAGES,
};

// ---- estado -----------------------------------------------------------------------------
const now0 = Date.now();
const empty = SCENARIO === 'empty';
const bots = empty ? [] : BOT_DEFS.map((d) => ({ ...d }));
let hourlyCost = empty ? 0 : 42;
let nextExecId = 1000;
let nextLogId = 1;
let nextAlertId = 1;
const executions = [];
const logs = [];
const alerts = [];
const running = new Map(); // bot_id -> execução em andamento
const dayStats = new Map(); // bot_id -> [7 DayStat]
const logQueue = [];

const zeroDay = () => ({ runs: 0, success: 0, failed: 0, timeout: 0, stopped: 0, interrupted: 0, items: 0, items_failed: 0, minutes_measured: 0, minutes_estimated: 0, runtime_ms: 0 });

function gainOf(bot, dayIndex, items) {
  const measured = bot.mode === 'medido' || (bot.mode === 'misto' && dayIndex >= 3);
  return measured ? { measured: items * Math.max(bot.minutes_per_item, 0), estimated: 0 } : { measured: 0, estimated: bot.minutes_saved };
}

function seedStats() {
  for (const bot of bots) {
    const days = [];
    for (let i = 0; i < 7; i++) {
      const f = FACTORS[i] * (0.85 + rand() * 0.3) * (i === 6 ? 0.9 : 1);
      const runs = Math.max(1, Math.round(bot.base.runs * f));
      const failed = Math.round(runs * (1 - bot.base.ok) * (0.6 + rand()));
      const success = Math.max(runs - failed, 0);
      const items = Math.round(bot.base.items * f * success);
      const gain = gainOf(bot, i, items);
      days.push({ ...zeroDay(), runs, success, failed: runs - success, items, items_failed: Math.round(items * 0.02), minutes_measured: gain.measured, minutes_estimated: gain.estimated * success, runtime_ms: runs * (40 + rand() * 120) * 1000 });
    }
    dayStats.set(bot.id, days);
  }
}

function seedHistory() {
  for (const bot of bots) {
    const count = 4;
    for (let i = 0; i < count; i++) {
      const started = now0 - (i * 3 + 1 + rand() * 2) * 3600000 - (bots.indexOf(bot) * 11 * MINUTE);
      const ok = !(bot.id === 'backup-planilhas' && i < 2) && rand() > 0.08;
      const items = bot.base.items ? Math.round(bot.base.items * (0.6 + rand() * 0.8)) : 0;
      const duration = (50 + rand() * 160) * 1000;
      const gain = gainOf(bot, 6, items);
      const exec = { id: nextExecId++, bot_id: bot.id, bot_name: bot.name, trigger: i === 2 ? 'cadeia Fechamento diário' : pick(['manual', 'schedule', 'schedule']), status: ok ? 'success' : 'failed', started_at: iso(started), finished_at: iso(started + duration), duration_ms: Math.round(duration), items, items_failed: ok ? 0 : Math.ceil(items * 0.1), minutes_saved: ok ? gain.measured + gain.estimated : 0, gain_kind: ok ? (gain.measured > 0 ? 'medido' : gain.estimated > 0 ? 'estimado' : '') : '' };
      executions.push(exec);
      const lines = MESSAGES[bot.id];
      for (let l = 0; l < 6; l++) {
        const [level, message] = ok || l < 4 ? lines[l % (lines.length - (ok ? 1 : 0)) % lines.length] : ['ERROR', 'Execução interrompida por erro'];
        logs.push({ id: nextLogId++, ts: iso(started + l * (duration / 7)), bot_id: bot.id, execution_id: exec.id, level, message });
      }
    }
  }
  executions.sort((a, b) => Date.parse(b.started_at) - Date.parse(a.started_at));
  logs.sort((a, b) => Date.parse(a.ts) - Date.parse(b.ts));
  logs.forEach((l, i) => { l.id = i + 1; });
  nextLogId = logs.length + 1;
}

function seedAlerts() {
  if (empty) return;
  const mk = (title, detail, bot_id, minAgo, acked) => alerts.unshift({ id: `a${nextAlertId++}`, title, detail, bot_id, ts: iso(now0 - minAgo * MINUTE), acked });
  mk('Cadastro de Clientes ficou sem sinal', 'O bot não enviou heartbeat por 3 minutos e foi marcado como travado.', 'cadastro-clientes', 340, true);
  mk('Backup de Planilhas falhou', 'Caminho de rede indisponível. 2 falhas seguidas nas últimas execuções.', 'backup-planilhas', 95, false);
  mk('Conciliador de NF-e: divergências altas', '7 notas com divergência de valor no lote atual. Vale conferir o ERP.', 'conciliador-nfe', 22, false);
}

const chains = empty ? [] : [
  { id: 'c1a2b3c4d5', name: 'Fechamento diário', steps: ['conciliador-nfe', 'relatorio-diario', 'backup-planilhas'], stop_on_error: true },
  { id: 'c6e7f8a9b0', name: 'Onboarding de clientes', steps: ['cadastro-clientes', 'extrator-boletos'], stop_on_error: false },
];
const chainRuns = [];

function seedChainRuns() {
  if (empty) return;
  const mk = (chain, minAgo, statuses, error) => {
    const started = now0 - minAgo * MINUTE;
    chainRuns.push({ id: `r${String(chainRuns.length + 1).padStart(10, '0')}`, chain_id: chain.id, chain_name: chain.name, status: statuses.includes('failed') ? 'failed' : 'success', started_at: iso(started), error: error || '',
      steps: chain.steps.map((bot_id, i) => ({ bot_id, status: statuses[i] || 'skipped', duration_ms: statuses[i] && statuses[i] !== 'skipped' ? 45000 + i * 38000 : 0 })) });
  };
  mk(chains[0], 130, ['success', 'success', 'failed'], 'Backup de Planilhas: caminho de rede indisponível');
  mk(chains[1], 410, ['success', 'success']);
  mk(chains[0], 1450, ['success', 'success', 'success']);
}

// ---- derivados --------------------------------------------------------------------------
const sumDays = (list) => list.reduce((acc, d) => { for (const k of Object.keys(acc)) acc[k] += d[k] || 0; return acc; }, zeroDay());
const modeOf = (s) => (s.minutes_measured > 0 && s.minutes_estimated > 0 ? 'misto' : s.minutes_measured > 0 ? 'medido' : s.minutes_estimated > 0 ? 'estimado' : '');
const minutesOf = (s) => s.minutes_measured + s.minutes_estimated;

function overview() {
  const days = [];
  for (let i = 0; i < 7; i++) {
    const total = sumDays(bots.map((b) => dayStats.get(b.id)[i]));
    days.push({ day: dayKey(now0 - (6 - i) * DAY_MS), ...total });
  }
  const prev = sumDays(days.slice(0, 6));
  for (const k of Object.keys(prev)) prev[k] = prev[k] / 6;
  const week = sumDays(days);
  const botGains = bots.map((b) => {
    const list = dayStats.get(b.id);
    const w = sumDays(list);
    return { id: b.id, name: b.name, week: w, today: list[6], success_rate: w.runs ? w.success / w.runs : 0, avg_runtime_ms: w.runs ? w.runtime_ms / w.runs : 0, minutes_per_item: b.minutes_per_item, minutes_saved: b.minutes_saved, trend: list.map((d) => Math.round((minutesOf(d) / 60) * 10) / 10), gain_mode: modeOf(w) };
  }).sort((a, c) => minutesOf(c.week) - minutesOf(a.week));
  const insights = empty ? [] : ['Backup de Planilhas falhou 3 vezes na semana. Confira o acesso à pasta de rede.', 'O Extrator de Boletos está 24% mais rápido que a média dos últimos dias.'];
  return { days, today: days[6], previous_avg: prev, week, gain_mode: modeOf(week), hourly_cost: hourlyCost, bots: botGains, insights };
}

function botView(bot) {
  const w = sumDays(dayStats.get(bot.id));
  const cur = running.get(bot.id) || null;
  const last = executions.find((e) => e.bot_id === bot.id && e.status !== 'running') || null;
  const { base, mode, settingsMode, settings, ...pub } = bot;
  return { ...pub, protocol: bot.ui ? 2 : 1, ui: bot.ui || null, ui_error: null, has_settings: configMock.hasSettings(bot.id), config_missing: configMock.missing(bot.id), panel_open: panelMock.isOpen(bot.id), running: Boolean(cur), current: cur, last, last_beat: cur ? iso(Date.now() - 2000) : last ? last.finished_at : null, week: { runs: w.runs, success_rate: w.runs ? w.success / w.runs : 0, minutes: minutesOf(w), gain_mode: modeOf(w) } };
}

const systemInfo = () => ({ version: '2.0.0-ahk', started_at: iso(now0 - 3 * 3600000 - 14 * MINUTE), uptime_seconds: Math.round((Date.now() - now0) / 1000) + 3 * 3600 + 14 * 60, ahk_found: true, ahk_name: 'AutoHotkey64.exe', ahk_version: '2.0.19', ahk_installed: true, webview2_version: '131.0.2903.112', bots: bots.length, running: running.size, detail_retention_hours: 24, stats_days: 7, inbox_retention_days: 7, hourly_cost: hourlyCost, memory_mb: 48.3, persist_error: '', config_warning: '' });

const handoffFiles = (folder, bot) => {
  const names = { inbox: ['lote-2024-11-18.zip', 'ficha-0412.pdf', 'ficha-0413.pdf'], outbox: ['resumo-diario.xlsx', 'divergencias.csv'], done: ['ficha-0409.pdf', 'ficha-0410.pdf', 'ficha-0411.pdf', 'lote-2024-11-17.zip'], error: ['ficha-0398.pdf'] }[folder];
  return names.map((name, i) => ({ name, size: 18000 + i * 52311 + bot.length * 97, mod_time: iso(now0 - (i * 47 + 8) * MINUTE) }));
};

// ---- execuções ao vivo ------------------------------------------------------------------
const hostEvent = (type, data) => emit({ kind: 'event', type, data });

function startExec(bot, trigger) {
  const exec = { id: nextExecId++, bot_id: bot.id, bot_name: bot.name, trigger, status: 'running', started_at: iso(Date.now()), finished_at: '', duration_ms: 0, items: 0, items_failed: 0, minutes_saved: 0, gain_kind: '' };
  running.set(bot.id, exec);
  executions.unshift(exec);
  hostEvent('execution', { ...exec });
  return exec;
}

function finishExec(bot, status) {
  const exec = running.get(bot.id);
  if (!exec) return null;
  running.delete(bot.id);
  const end = Date.now();
  const gain = status === 'success' ? gainOf(bot, 6, exec.items) : { measured: 0, estimated: 0 };
  Object.assign(exec, { status, finished_at: iso(end), duration_ms: end - Date.parse(exec.started_at), minutes_saved: gain.measured + gain.estimated, gain_kind: gain.measured > 0 ? 'medido' : gain.estimated > 0 ? 'estimado' : '' });
  const today = dayStats.get(bot.id)[6];
  today.runs += 1;
  today[status === 'success' ? 'success' : status === 'stopped' ? 'stopped' : 'failed'] += 1;
  today.items += exec.items;
  today.minutes_measured += gain.measured;
  today.minutes_estimated += gain.estimated;
  hostEvent('execution', { ...exec });
  return exec;
}

let tick = 0;
const BURST_TICKS = 10; // um bot "fala" por vez, como numa fila de trabalho real

function tickLogs() {
  tick += 1;
  const ids = [...running.keys()];
  const talking = ids[Math.floor(tick / BURST_TICKS) % Math.max(ids.length, 1)];
  for (const [botId, exec] of running) {
    const bot = bots.find((b) => b.id === botId);
    if (botId === talking) {
      const [level, message] = pick(MESSAGES[botId].filter((m) => m[0] !== 'ERROR'));
      const entry = { id: nextLogId++, ts: iso(Date.now()), bot_id: botId, execution_id: exec.id, level, message };
      logs.push(entry);
      logQueue.push(entry);
    }
    if (bot.minutes_per_item > 0 && tick % 3 === 0) {
      exec.items += 1;
      hostEvent('progress', { bot_id: botId, execution_id: exec.id, items: exec.items, items_failed: exec.items_failed });
    }
  }
  if (logs.length > 3000) logs.splice(0, logs.length - 3000);
}

function flushLogs() {
  if (!logQueue.length) return;
  hostEvent('logs', logQueue.splice(0, 200));
}

function runChain(chain) {
  const run = { id: `r${String(Date.now()).slice(-10)}`, chain_id: chain.id, chain_name: chain.name, status: 'running', started_at: iso(Date.now()), error: '', steps: chain.steps.map((bot_id) => ({ bot_id, status: 'pending', duration_ms: 0 })) };
  chainRuns.unshift(run);
  const step = (i) => {
    if (i >= run.steps.length) {
      run.status = 'success';
      hostEvent('chain', JSON.parse(JSON.stringify(run)));
      return;
    }
    run.steps[i].status = 'running';
    hostEvent('chain', JSON.parse(JSON.stringify(run)));
    setTimeout(() => {
      run.steps[i].status = 'success';
      run.steps[i].duration_ms = 1500 + i * 700;
      step(i + 1);
    }, 1500);
  };
  setTimeout(() => step(0), 200);
  return run;
}

// ---- roteador ---------------------------------------------------------------------------
class HttpError {
  constructor(status, error, details) {
    this.status = status;
    this.body = details ? { error, details } : { error };
  }
}
const need = (cond, status, msg) => { if (!cond) throw new HttpError(status, msg); };
const botById = (id) => {
  const bot = bots.find((b) => b.id === id);
  need(bot, 404, 'Bot não encontrado.');
  return bot;
};

// ---- painel de bot (simulador do host: mock-panel.js) -----------------------------------
const panelMock = createPanelMock({ hostEvent, need, HttpError, bots, startExec, finishExec, isRunning: (id) => running.has(id) });

const configMock = createConfigMock({ need, HttpError, bots, isRunning: (id) => running.has(id) });

function route(method, path, query, body) {
  need(SCENARIO !== 'error', 500, 'Falha simulada pelo modo de desenvolvimento (scenario=error).');
  const parts = path.replace(/^\/api\//, '').split('/');
  configMock.checkStart(parts);
  const configReply = configMock.route(method, parts, body);
  if (configReply !== undefined) return configReply;
  const panelReply = panelMock.route(method, parts, body); // rotas do painel e do clipboard
  if (panelReply !== undefined) return panelReply;
  const [root, id, action] = parts;
  const key = `${method} ${root}`;
  switch (key) {
    case 'GET overview': return overview();
    case 'GET system': return systemInfo();
    case 'PUT system': hourlyCost = Math.max(0, Number(body && body.hourly_cost) || 0); return systemInfo();
    case 'POST shutdown': return { ok: true, status: 202 };
    case 'POST window': return { ok: true };
    case 'GET window': return { theme: 'system' };
    case 'PUT window': return { theme: body.theme };
    case 'GET bots': return bots.map(botView);
    case 'POST bots': return botsPost(id, action);
    case 'PUT bots': return botSettings(id, body);
    case 'GET executions': return executions.filter((e) => !query.bot || e.bot_id === query.bot).slice(0, Number(query.limit) || 100);
    case 'GET logs': return logList(query);
    case 'GET alerts': return alerts;
    case 'POST alerts': alerts.forEach((a) => { if (id === 'ack-all' || a.id === id) a.acked = true; }); return { ok: true };
    case 'GET chains': return chains;
    case 'POST chains': return chainsWrite(null, id, action, body);
    case 'PUT chains': return chainsWrite(id, id, action, body);
    case 'DELETE chains': chains.splice(chains.findIndex((c) => c.id === id), 1); return { ok: true };
    case 'GET chain-runs': return chainRuns.slice(0, Number(query.limit) || 15);
    case 'GET handoff': return ['inbox', 'outbox', 'done', 'error'].map((folder) => ({ folder, count: handoffFiles(folder, id).length, files: handoffFiles(folder, id) }));
    case 'POST handoff': return handoffPost(id, action, body);
    default: throw new HttpError(404, `Rota desconhecida: ${method} ${path}`);
  }
}

function botsPost(id, action) {
  if (id === 'refresh') return bots.map(botView);
  const bot = botById(id);
  if (action === 'start' || action === 'restart') {
    if (action === 'start') need(!running.has(id), 409, 'O bot já está rodando.');
    if (running.has(id)) finishExec(bot, 'stopped');
    return { execution: startExec(bot, action === 'start' ? 'manual' : 'restart') };
  }
  need(running.has(id), 409, 'O bot não está rodando.');
  finishExec(bot, 'stopped');
  return { ok: true };
}

function botSettings(id, body) {
  const bot = botById(id);
  const num = (v, max) => { need(Number.isFinite(v) && v >= 0 && v <= max, 400, 'Valor fora do intervalo permitido.'); return v; };
  if (body.minutes_saved !== undefined) bot.minutes_saved = num(body.minutes_saved, 100000);
  if (body.minutes_per_item !== undefined) bot.minutes_per_item = num(body.minutes_per_item, 100000);
  if (body.timeout_seconds !== undefined) bot.timeout_seconds = num(body.timeout_seconds, 604800);
  return botView(bot);
}

function logList(query) {
  let list = logs;
  if (query.bot) list = list.filter((l) => l.bot_id === query.bot);
  if (query.execution) list = list.filter((l) => String(l.execution_id) === String(query.execution));
  if (query.level) list = list.filter((l) => l.level === query.level);
  if (query.q) list = list.filter((l) => l.message.toLowerCase().includes(String(query.q).toLowerCase()));
  if (query.since) return list.filter((l) => l.id > Number(query.since)).slice(0, Number(query.limit) || 1000);
  return list.slice(-(Number(query.limit) || 500));
}

function chainsWrite(existingId, id, action, body) {
  if (action === 'run') return runChain(chains.find((c) => c.id === id) || need(false, 404, 'Cadeia não encontrada.'));
  need(body && typeof body.name === 'string' && body.name.trim() && Array.isArray(body.steps) && body.steps.length, 400, 'Cadeia inválida: informe nome e passos.');
  need(!chains.some((c) => c.id !== existingId && c.name.toLowerCase() === body.name.trim().toLowerCase()), 409, 'Já existe uma cadeia com esse nome.');
  if (existingId) {
    const chain = chains.find((c) => c.id === existingId);
    Object.assign(chain, { name: body.name.trim(), steps: body.steps, stop_on_error: Boolean(body.stop_on_error) });
    return chain;
  }
  const chain = { id: `c${Math.random().toString(16).slice(2, 12)}`, name: body.name.trim(), steps: body.steps, stop_on_error: Boolean(body.stop_on_error) };
  chains.push(chain);
  return chain;
}

function handoffPost(id, action, body) {
  need(action === 'upload' || action === 'move', 404, 'Rota desconhecida.');
  if (action === 'upload') {
    need(body && body.name && typeof body.base64 === 'string', 400, 'Envie name e base64.');
    return { name: body.name, size: Math.floor((body.base64.length * 3) / 4) };
  }
  return { ok: true };
}

// ---- chrome.webview falso ---------------------------------------------------------------
const listeners = new Set();
function emit(message) {
  setTimeout(() => listeners.forEach((fn) => fn({ data: message })), 0);
}

function handleRequest(msg) {
  const latency = 40 + Math.random() * 110;
  setTimeout(() => {
    let status = 200;
    let resBody;
    try {
      resBody = route(msg.method, msg.path, msg.query || {}, msg.body);
      if (resBody && resBody.status === 202) status = 202;
      if (msg.method === 'POST' && /\/chains$/.test(msg.path)) status = 201;
    } catch (err) {
      if (!(err instanceof HttpError)) throw err;
      status = err.status;
      resBody = err.body;
    }
    emit({ kind: 'res', id: msg.id, status, body: resBody });
  }, latency);
}

window.chrome = window.chrome || {};
window.chrome.webview = {
  isMock: true,
  postMessage(msg) {
    if (msg && msg.kind === 'req') handleRequest(msg);
  },
  addEventListener(type, fn) { if (type === 'message') listeners.add(fn); },
  removeEventListener(type, fn) { if (type === 'message') listeners.delete(fn); },
};

if (!empty) {
  seedStats();
  seedHistory();
  seedAlerts();
  seedChainRuns();
  startExec(bots[0], 'schedule');
  running.get(bots[0].id).items = 87;
  startExec(bots[2], 'cadeia Onboarding de clientes');
  running.get(bots[2].id).items = 14;
}
setInterval(tickLogs, 750);
setInterval(flushLogs, 300);
console.info('[orchestrator] modo mock ativo: dados simulados, sem AutoHotkey.');
