// MODO DE DESENVOLVIMENTO. Bots de exemplo com painel (protocolo 2) para o mock-bridge.js:
// esquemas `ui` e um simulador do host (PanelStore + comandos + ACK + pergunta + resultados).
// SÓ DADOS INVENTADOS: nomes, telefones e fichas abaixo não existem.
import { newSession, applyOp, tableKeys } from './panel-logic.js';
import { SETTINGS_PIX, SETTINGS_MENSAGENS } from './mock-config.js';

const TICK_MS = 600;
const FLUSH_MS = 300;
const STARTUP_MS = 700;
const IMPORT_BATCH = 500;
const MOCK_RESULTS_MAX = 3; // o host real guarda 20; aqui 3 para exercitar result_removed
const MOCK_RESULT_ROWS = 1000; // teto de linhas por resultado no mock, para exercitar truncated
const NAMES = ['Ana Exemplo', 'Bruno Teste', 'Carla Modelo', 'Diego Ficticio', 'Elisa Demo', 'Fabio Amostra', 'Gabi Ficcao', 'Hugo Ilustrativo'];
const SAMPLE_VARS = { nome: 'Maria Exemplo', ficha: '2026001', email: 'maria@exemplo.invalid', acordo: '4410', vencimento: '31/12/2026', pix: '00020126-EXEMPLO' };

const FILE_FIELD = { id: 'arquivo', type: 'file', label: 'Planilha (.csv)', accept: ['.csv'], required: true };

// ---- esquemas ----------------------------------------------------------------------------
const UI_PIX = {
  idle_timeout_minutes: 120,
  actions: [
    { id: 'abrir_chrome', label: 'Abrir Chrome', style: 'default', when: ['idle', 'done', 'error'], fields: [], inline: false },
    { id: 'iniciar', label: 'Iniciar', style: 'primary', when: ['idle', 'done'], inline: true,
      fields: [{ id: 'data', type: 'date', label: 'Data dos pagamentos', default: 'today', max_date: 'today', required: true }, FILE_FIELD] },
    { id: 'pausar', label: 'Pausar', style: 'default', when: ['running'], fields: [], inline: false },
    { id: 'continuar', label: 'Continuar', style: 'default', when: ['paused'], fields: [], inline: false },
  ],
  toolbar: ['abrir_chrome', 'pausar', 'continuar'],
  widgets: [
    { id: 'execucao', type: 'actions', label: 'Nova pesquisa', actions: ['iniciar'] },
    { id: 'estado', type: 'status' },
    { id: 'contagem', type: 'stats', items: [
      { id: 'pix', label: 'PIX', tone: 'ok' }, { id: 'site', label: 'Site', tone: 'info' }, { id: 'sem_pag', label: 'Sem pagamento', tone: 'warn' },
      { id: 'total', label: 'Total' }, { id: 'processados', label: 'Processados' }, { id: 'pendentes', label: 'Pendentes' }] },
    { id: 'progresso', type: 'progress' },
    { id: 'log', type: 'log', max_lines: 200 },
  ],
  results: { label: 'Ver resultados', copy_header_default: false },
  guide: { label: 'Como usar', intro: 'Confere os pagamentos da planilha e devolve a lista para copiar.', sections: [
    { title: 'Antes de começar', steps: ['Preencha usuário e senha em "Configurações".', 'Tenha a planilha CSV pronta.'] },
    { title: 'Passo a passo', steps: ['Clique em "Iniciar sessão".', 'Escolha a data e a planilha em "Nova pesquisa".', 'Clique em "Iniciar".'] }] },
};

const UI_CONTRATOS = {
  actions: [
    { id: 'abrir_chrome', label: 'Abrir Chrome', style: 'default', when: ['idle', 'done', 'error'], fields: [], inline: false },
    { id: 'iniciar', label: 'Iniciar', style: 'primary', when: ['idle', 'done'], inline: false, confirm: 'Iniciar a pesquisa dos contratos?',
      fields: [FILE_FIELD,
        { id: 'volume', type: 'number', label: 'Quantidade de contratos (simulada, até 5000)', default: 80, min: 1, max: 5000, integer: true, required: true },
        { id: 'modo', type: 'select', label: 'Modo', default: 'normal', options: [{ value: 'normal', label: 'Normal' }, { value: 'rapido', label: 'Rápido' }] },
        { id: 'obs', type: 'text', label: 'Observação', max_length: 80 },
        { id: 'sem_resultado', type: 'checkbox', label: 'Incluir contratos sem resultado', default: true }] },
    { id: 'pausar', label: 'Pausar', style: 'default', when: ['running'], fields: [], inline: false },
    { id: 'continuar', label: 'Continuar', style: 'default', when: ['paused'], fields: [], inline: false },
    { id: 'parar', label: 'Parar', style: 'danger', when: ['running', 'paused'], confirm: 'Parar o lote atual?', fields: [], inline: false },
  ],
  toolbar: ['abrir_chrome', 'iniciar', 'pausar', 'continuar', 'parar'],
  widgets: [
    { id: 'estado', type: 'status' },
    { id: 'resumo', type: 'stats', items: [
      { id: 'achados', label: 'Achados', tone: 'ok' }, { id: 'sem_resultado', label: 'Sem resultado', tone: 'warn' },
      { id: 'timeouts', label: 'Tempo esgotado', tone: 'error' }, { id: 'decorrido', label: 'Decorrido', format: 'duration' }] },
    { id: 'progresso', type: 'progress', label: 'Progresso' },
    { id: 'instrucoes', type: 'text', label: 'Antes de iniciar' },
    { id: 'fila', type: 'table', label: 'Contratos', key: 'contrato', max_rows: 5000, filter: true, columns: [
      { id: 'contrato', label: 'Contrato' }, { id: 'nome', label: 'Nome', width: 180 }, { id: 'valor', label: 'Valor', format: 'money' }, { id: 'data', label: 'Data', format: 'date' },
      { id: 'status', label: 'Status', tones: { achado: 'ok', sem_resultado: 'warn', timeout: 'error', pendente: 'neutral' } }] },
    { id: 'log', type: 'log', max_lines: 300, filter: true },
  ],
  results: { label: 'Ver resultados', copy_header_default: true },
};

const MESSAGE_ID = 'mensagem';
const UI_MENSAGENS = {
  idle_timeout_minutes: 240,
  actions: [
    { id: 'iniciar', label: 'Iniciar', style: 'primary', when: ['idle', 'done'], confirm: 'Iniciar o disparo para a lista atual?', fields: [], inline: false },
    { id: 'pausar', label: 'Pausar', style: 'default', when: ['running'], fields: [], inline: false },
    { id: 'continuar', label: 'Continuar', style: 'default', when: ['paused'], fields: [], inline: false },
    { id: 'cancelar', label: 'Cancelar', style: 'danger', when: ['running', 'paused'], confirm: 'Cancelar o disparo?', fields: [], inline: false },
    { id: 'adicionar_lote', label: 'Adicionar lote', style: 'primary', when: ['idle', 'done', 'paused'], inline: true,
      fields: [{ id: 'contatos', type: 'textarea', label: 'Cole os contatos (um por linha)', rows: 4, max_length: 20000, required: true }] },
    { id: 'importar_csv', label: 'Importar CSV', style: 'default', when: ['idle', 'done', 'paused'], inline: false, fields: [{ ...FILE_FIELD, label: 'CSV de contatos' }] },
    { id: 'limpar_contatos', label: 'Limpar lista', style: 'danger', when: ['idle', 'done'], confirm: 'Limpar todos os contatos?', fields: [], inline: false },
  ],
  toolbar: ['iniciar', 'pausar', 'continuar', 'cancelar'],
  widgets: [
    { id: 'estado', type: 'status' },
    { id: 'cartoes', type: 'stats', items: [
      { id: 'total', label: 'Total' }, { id: 'enviados', label: 'Enviados', tone: 'ok' }, { id: 'falhas', label: 'Falhas', tone: 'error' },
      { id: 'pendentes', label: 'Pendentes' }, { id: 'decorrido', label: 'Decorrido', format: 'duration' }] },
    { id: 'progresso', type: 'progress' },
    { id: 'risco', type: 'text', label: 'Risco' },
    { id: 'acoes_contatos', type: 'actions', label: 'Contatos', actions: ['adicionar_lote', 'importar_csv', 'limpar_contatos'] },
    { id: 'contatos', type: 'table', label: 'Lista de contatos', key: 'telefone', max_rows: 5000, filter: true, columns: [
      { id: 'telefone', label: 'Telefone' }, { id: 'status', label: 'Status', tones: { enviado: 'ok', falha: 'error', pendente: 'neutral' } }] },
    { id: MESSAGE_ID, type: 'message_editor', label: 'Mensagem', max_length: 4000, hint: 'Use {Olá|Oi|Bom dia} para variar a mensagem por contato.' },
    { id: 'log', type: 'log', max_lines: 500, filter: true },
  ],
  sections: [
    { id: 'dash', label: 'Dashboard', widgets: ['estado', 'cartoes', 'progresso', 'risco'] },
    { id: 'contatos_sec', label: 'Contatos', widgets: ['acoes_contatos', 'contatos'] },
    { id: 'mensagem_sec', label: 'Mensagem', widgets: [MESSAGE_ID] },
    { id: 'logs', label: 'Logs', widgets: ['log'] },
  ],
  results: { label: 'Ver resultados' },
};

const botDef = (id, name, description, ui, settings) => ({
  id, name, version: '0.1.0', type: 'AutoHotkey v2 (exemplo)', description, minutes_saved: 0, minutes_per_item: 1, timeout_seconds: 0, base: { runs: 2, items: 20, ok: 1 }, mode: 'medido', ui, settings,
});

export const PANEL_BOT_DEFS = [
  botDef('demo-pix', 'Exemplo · Pesquisa PIX', 'Exemplo de painel: data e planilha inline, contagens, progresso e resultado por tipo.', UI_PIX, SETTINGS_PIX),
  botDef('demo-contratos', 'Exemplo · Contratos', 'Exemplo de painel: campos em modal, tabela com até 5000 linhas, filtro e resultados.', UI_CONTRATOS),
  botDef('demo-mensagens', 'Exemplo · Mensagens', 'Exemplo de painel com menu lateral, lista de contatos e editor de mensagens.', UI_MENSAGENS, SETTINGS_MENSAGENS),
];

const DEMO_LINES = [['INFO', 'Lote de exemplo iniciado'], ['INFO', 'Item processado: 1 registro'], ['WARN', 'Registro de exemplo sem telefone'], ['INFO', 'Lote de exemplo concluído']];
export const PANEL_MESSAGES = { 'demo-pix': DEMO_LINES, 'demo-contratos': DEMO_LINES, 'demo-mensagens': DEMO_LINES };

// ---- simulador do host ------------------------------------------------------------------
const pad = (n, w) => String(n).padStart(w, '0');
const fakePhone = (i) => `+55119${pad(10000000 + ((i * 7919) % 90000000), 8)}`;
const nowIso = () => new Date().toISOString();

export function createPanelMock({ hostEvent, need, HttpError, bots, startExec, finishExec, isRunning }) {
  const sessions = new Map();
  let promptSeq = 1;
  let presetSeq = 1;

  const defOf = (id) => bots.find((b) => b.id === id && b.ui);
  const sessionOf = (id) => sessions.get(id) || null;

  function emit(ss, op) {
    applyOp(ss.model, op);
    ss.model.seq += 1;
    if (!ss.pending.length) ss.from = ss.model.seq;
    ss.pending.push(op);
  }

  function flush(ss) {
    if (!ss.pending.length) return;
    const rowCount = ss.pending.reduce((n, op) => n + (op.op === 'rows' ? (op.rows || []).length : 0), 0);
    const resync = rowCount > IMPORT_BATCH;
    hostEvent('panel', { bot_id: ss.botId, execution_id: ss.executionId, seq_from: ss.from, seq_to: ss.model.seq, resync: resync || undefined, ops: resync ? [] : ss.pending });
    ss.pending = [];
  }

  const log = (ss, level, message) => emit(ss, { op: 'log', level, message });
  const status = (ss, state, message = '', current = '') => emit(ss, { op: 'status', state, message, current });
  const setValues = (ss, values) => emit(ss, { op: 'set', values });

  function snapshot(ss) {
    const m = ss.model;
    const tables = {};
    m.tables.forEach((map, id) => { tables[id] = { rows: [...map.values()], truncated: false }; });
    return { bot_id: ss.botId, execution_id: ss.executionId, seq: m.seq, session: m.session, state: m.state, end_status: m.endStatus || undefined,
      status: m.status, values: m.values, tables, log: m.log, results: ss.fullResults, prompts: m.prompts, limits: m.limits };
  }

  function createSession(bot) {
    const execution = startExec(bot, 'manual');
    const model = newSession(bot.id);
    model.tableKeys = tableKeys(bot.ui);
    model.panel = true;
    model.loaded = true;
    model.session = 'starting';
    model.state = 'starting';
    const ss = { botId: bot.id, executionId: execution.id, model, pending: [], from: 1, fullResults: [], job: null, timer: 0, flushTimer: 0, presets: null };
    ss.flushTimer = setInterval(() => flush(ss), FLUSH_MS);
    sessions.set(bot.id, ss);
    setTimeout(() => {
      if (ss.model.session !== 'starting') return;
      emit(ss, { op: 'session', session: 'running' });
      status(ss, 'idle');
      if (bot.id === 'demo-mensagens') initMessages(ss);
      if (bot.id === 'demo-contratos') setValues(ss, { instrucoes: 'Abra o Chrome (botão acima) e escolha a planilha em Iniciar.' });
      if (bot.id === 'demo-pix') setValues(ss, { total: 0, pix: 0, site: 0, sem_pag: 0, processados: 0, pendentes: 0 });
      log(ss, 'info', 'Painel pronto (exemplo com dados inventados).');
    }, STARTUP_MS);
    return execution;
  }

  function endSession(ss, endStatus) {
    clearInterval(ss.timer);
    ss.job = null;
    if (ss.model.session === 'ended') return;
    ss.model.prompts.forEach((p) => emit(ss, { op: 'prompt_closed', id: p.id }));
    emit(ss, { op: 'session', session: 'ended', status: endStatus });
    flush(ss);
    clearInterval(ss.flushTimer);
    const bot = defOf(ss.botId);
    if (isRunning(ss.botId)) finishExec(bot, endStatus === 'success' ? 'success' : 'stopped');
  }

  // ---- execução simulada ----
  function startJob(ss, { items, perTick, step, finish }) {
    ss.job = { items, i: 0, counts: {}, startedAt: Date.now() };
    status(ss, 'running', 'Processando');
    clearInterval(ss.timer);
    ss.timer = setInterval(() => {
      const job = ss.job;
      if (!job || ss.model.state !== 'running') return;
      for (let n = 0; n < perTick && job.i < job.items.length; n++, job.i++) {
        const item = job.items[job.i];
        const outcome = step(ss, item, job);
        job.counts[outcome] = (job.counts[outcome] || 0) + 1;
      }
      const done = job.i >= job.items.length;
      setValues(ss, { progresso: { current: job.i, total: job.items.length, label: done ? 'Concluído' : 'Processando' }, decorrido: Math.round((Date.now() - job.startedAt) / 1000) });
      if (!done) return;
      clearInterval(ss.timer);
      finish(ss, job);
      status(ss, 'done', 'Lote concluído');
      ss.job = null;
    }, TICK_MS);
  }

  function addResult(ss, result, summary) {
    const truncated = result.rows.length > MOCK_RESULT_ROWS;
    const kept = truncated ? { ...result, rows: result.rows.slice(0, MOCK_RESULT_ROWS) } : result;
    ss.fullResults.push({ ...kept, summary, incompleto: false, truncated });
    emit(ss, { op: 'result', result: { id: kept.id, title: kept.title, row_count: kept.rows.length, summary, incompleto: false, truncated } });
    while (ss.fullResults.length > MOCK_RESULTS_MAX) {
      const old = ss.fullResults.shift();
      emit(ss, { op: 'result_removed', id: old.id });
    }
  }

  function askToStart(ss, message, begin) {
    const id = `p${promptSeq++}`;
    ss.afterPrompt = { id, begin };
    status(ss, 'running', 'Aguardando confirmação');
    emit(ss, { op: 'prompt', prompt: { id, kind: 'confirm', title: 'Confirmar execução', message, ok_label: 'Iniciar', cancel_label: 'Cancelar' } });
  }

  const batchStamp = () => new Date().toLocaleTimeString('pt-BR', { hour: '2-digit', minute: '2-digit' });

  function startPix(ss, args) {
    const items = Array.from({ length: 24 }, (_, i) => ({ ficha: `2026${pad(i + 1, 3)}`, tipo: ['PIX', 'SITE', 'SEM PAG', 'PIX'][i % 4] }));
    askToStart(ss, `Detectadas ${items.length} fichas para ${args.data.split('-').reverse().join('/')}. Tempo estimado: 15 s. Iniciar?`, () => {
      setValues(ss, { total: items.length, pendentes: items.length, processados: 0, pix: 0, site: 0, sem_pag: 0 });
      startJob(ss, {
        items, perTick: 2,
        step(s, item, job) {
          log(s, item.tipo === 'SEM PAG' ? 'warn' : 'info', `Ficha ${item.ficha}: ${item.tipo}`);
          const c = job.counts;
          const key = item.tipo === 'PIX' ? 'pix' : item.tipo === 'SITE' ? 'site' : 'sem_pag';
          setValues(s, { [key]: (c[item.tipo] || 0) + 1, processados: job.i + 1, pendentes: items.length - job.i - 1 });
          return item.tipo;
        },
        finish(s) {
          addResult(s, { id: `lote-${Date.now()}`, title: `Lote ${batchStamp()} · Fichas`, status_column: 'tipo', columns: [{ id: 'ficha', label: 'Ficha' }, { id: 'tipo', label: 'Tipo' }], rows: items.map((x) => [x.ficha, x.tipo]) },
            `${items.length} fichas`);
        },
      });
    });
  }

  function startContratos(ss, args) {
    const volume = args.volume || 80;
    const rows = Array.from({ length: volume }, (_, i) => ({ contrato: String(4000 + i), nome: NAMES[i % NAMES.length], valor: 100 + ((i * 37) % 900) + 0.5, data: `2026-12-${pad((i % 28) + 1, 2)}`, status: 'pendente' }));
    askToStart(ss, `Detectados ${volume} contratos. Tempo estimado: ${Math.ceil(volume / 100)} min. Iniciar?`, () => {
      emit(ss, { op: 'clear', target: 'fila' });
      for (let i = 0; i < rows.length; i += IMPORT_BATCH) emit(ss, { op: 'rows', table: 'fila', rows: rows.slice(i, i + IMPORT_BATCH) });
      if (volume > IMPORT_BATCH) log(ss, 'info', `${volume} linhas carregadas de uma vez (o host manda "resync" e a tela busca a foto).`);
      setValues(ss, { achados: 0, sem_resultado: 0, timeouts: 0, progresso: { current: 0, total: volume } });
      const found = [];
      const missing = [];
      startJob(ss, {
        items: rows, perTick: Math.max(1, Math.round(volume / 40)),
        step(s, item, job) {
          const kind = job.i % 11 === 10 ? 'timeout' : job.i % 5 === 4 ? 'sem_resultado' : 'achado';
          emit(s, { op: 'rows', table: 'fila', rows: [{ contrato: item.contrato, status: kind }] });
          (kind === 'achado' ? found : missing).push([item.contrato, fakePhone(job.i), kind]);
          setValues(s, { achados: found.length, sem_resultado: missing.filter((r) => r[2] === 'sem_resultado').length, timeouts: missing.filter((r) => r[2] === 'timeout').length });
          if (kind === 'timeout') log(s, 'error', `Contrato ${item.contrato}: tempo esgotado`);
          return kind;
        },
        finish(s) {
          const cols = [{ id: 'contrato', label: 'Contrato' }, { id: 'telefone', label: 'Telefone' }, { id: 'status', label: 'Status' }];
          addResult(s, { id: `achados-${Date.now()}`, title: `Lote ${batchStamp()} · Achados`, status_column: 'status', columns: cols, rows: found }, `${found.length} achados`);
          if (args.sem_resultado) addResult(s, { id: `sem-${Date.now()}`, title: `Lote ${batchStamp()} · Sem resultado`, status_column: 'status', columns: cols, rows: missing }, `${missing.length} sem resultado ou tempo esgotado`);
        },
      });
    });
  }

  // ---- mensagens ----
  function messageValue(ss) {
    return { presets: ss.presets, variables: Object.keys(SAMPLE_VARS).map((k) => ({ placeholder: `{{${k}}}`, description: `Exemplo: ${SAMPLE_VARS[k]}` })), syntax_hint: 'Use {Olá|Oi} para variar o texto.' };
  }

  function initMessages(ss) {
    ss.presets = [
      { id: 'm1', name: 'Cobrança padrão', text: '{Olá|Oi} {{nome}}, segue o boleto da ficha {{ficha}} com vencimento em {{vencimento}}.', selected: true },
      { id: 'm2', name: 'Lembrete curto', text: 'Oi {{nome}}, lembrete do acordo {{acordo}}.', selected: false },
    ];
    presetSeq = 3;
    setValues(ss, { [MESSAGE_ID]: messageValue(ss), total: 0, enviados: 0, falhas: 0, pendentes: 0, risco: 'Risco baixo: lista pequena e intervalo longo entre mensagens.' });
  }

  function renderPreview(text) {
    const unknown = [...text.matchAll(/\{\{(\w+)\}\}/g)].map((m) => m[1]).find((k) => !(k in SAMPLE_VARS));
    if (unknown) return { error: `Variável desconhecida: {{${unknown}}}` };
    return { text: text.replace(/\{\{(\w+)\}\}/g, (_, k) => SAMPLE_VARS[k]).replace(/\{([^{}|]+(?:\|[^{}]*)+)\}/g, (_, g) => g.split('|')[0]) };
  }

  function editMessages(ss, suffix, args) {
    const byId = (id) => ss.presets.find((p) => p.id === id);
    if (suffix === 'preview') return renderPreview(String(args.text || ''));
    if (suffix === 'save') {
      need(String(args.name || '').trim() && String(args.text || '').trim(), 422, 'Informe nome e texto.');
      let preset = args.preset_id ? byId(args.preset_id) : null;
      if (!preset) {
        preset = { id: `m${presetSeq++}`, selected: ss.presets.length === 0 };
        ss.presets.push(preset);
      }
      Object.assign(preset, { name: args.name.trim(), text: args.text });
      setValues(ss, { [MESSAGE_ID]: messageValue(ss) });
      return { preset_id: preset.id };
    }
    need(byId(args.preset_id), 422, 'Modelo não encontrado.');
    if (suffix === 'delete') {
      const wasSelected = byId(args.preset_id).selected;
      ss.presets = ss.presets.filter((p) => p.id !== args.preset_id);
      if (wasSelected && ss.presets[0]) ss.presets[0].selected = true;
    } else {
      ss.presets.forEach((p) => { p.selected = p.id === args.preset_id; });
    }
    setValues(ss, { [MESSAGE_ID]: messageValue(ss) });
    return undefined;
  }

  function contactStats(ss) {
    const rows = [...(ss.model.tables.get('contatos') || new Map()).values()];
    const count = (s) => rows.filter((r) => r.status === s).length;
    setValues(ss, { total: rows.length, enviados: count('enviado'), falhas: count('falha'), pendentes: count('pendente') });
  }

  function addContacts(ss, phones) {
    const known = ss.model.tables.get('contatos') || new Map();
    const fresh = phones.filter((p) => !known.has(p));
    emit(ss, { op: 'rows', table: 'contatos', rows: fresh.map((telefone) => ({ telefone, status: 'pendente' })) });
    contactStats(ss);
    log(ss, 'info', `${fresh.length} contatos adicionados.`);
  }

  function startMensagens(ss) {
    const pending = [...(ss.model.tables.get('contatos') || new Map()).values()].filter((r) => r.status === 'pendente');
    need(pending.length, 422, 'Não há contatos pendentes. Adicione um lote primeiro.');
    status(ss, 'running', 'Enviando');
    startJob(ss, {
      items: pending, perTick: 1,
      step(s, item, job) {
        const failed = job.i % 7 === 6;
        emit(s, { op: 'rows', table: 'contatos', rows: [{ telefone: item.telefone, status: failed ? 'falha' : 'enviado' }] });
        log(s, failed ? 'error' : 'success', failed ? `Falha ao enviar para ${item.telefone}` : `Mensagem enviada para ${item.telefone}`);
        contactStats(s);
        return failed ? 'falha' : 'enviado';
      },
      finish(s, job) {
        const rows = job.items.map((r, i) => [r.telefone, i % 7 === 6 ? 'falha' : 'enviado']);
        addResult(s, { id: `disparo-${Date.now()}`, title: `Disparo ${batchStamp()}`, status_column: 'status', columns: [{ id: 'telefone', label: 'Telefone' }, { id: 'status', label: 'Status' }], rows }, `${job.counts.enviado || 0} enviados, ${job.counts.falha || 0} falhas`);
      },
    });
  }

  // ---- ações ----
  function runAction(ss, action, args) {
    const id = action.id;
    if (id === 'abrir_chrome') return log(ss, 'info', 'Chrome aberto (simulado).');
    if (id === 'pausar') return status(ss, 'paused', 'Pausado pelo operador');
    if (id === 'continuar') return status(ss, 'running', 'Processando');
    if (id === 'parar' || id === 'cancelar') {
      clearInterval(ss.timer);
      ss.job = null;
      return status(ss, 'idle', 'Interrompido pelo operador');
    }
    if (id === 'iniciar') {
      need(!ss.afterPrompt, 409, 'Já existe uma confirmação pendente.');
      if (ss.botId === 'demo-pix') return startPix(ss, args);
      if (ss.botId === 'demo-contratos') return startContratos(ss, args);
      return startMensagens(ss);
    }
    if (id === 'adicionar_lote') {
      const phones = String(args.contatos).split(/\r?\n/).map((l) => l.replace(/[^\d+]/g, '')).filter(Boolean);
      need(phones.length, 422, 'Nenhum telefone válido na lista.');
      return addContacts(ss, phones.slice(0, 5000));
    }
    if (id === 'importar_csv') return addContacts(ss, Array.from({ length: 30 }, (_, i) => fakePhone(i + 500)));
    if (id === 'limpar_contatos') {
      emit(ss, { op: 'clear', target: 'contatos' });
      return contactStats(ss);
    }
    return undefined;
  }

  function validateArgs(action, args) {
    const details = [];
    const today = new Date();
    const todayKey = `${today.getFullYear()}-${pad(today.getMonth() + 1, 2)}-${pad(today.getDate(), 2)}`;
    for (const f of action.fields || []) {
      const v = args[f.id];
      if (f.required && (v === undefined || v === '')) details.push({ field: f.id, message: `${f.label}: campo obrigatório.` });
      if (f.type === 'date' && v && v > (f.max_date === 'today' ? todayKey : f.max_date || '9999')) details.push({ field: f.id, message: `${f.label}: data no futuro.` });
      if (f.type === 'file' && v && !/\.csv$/i.test(v)) details.push({ field: f.id, message: `${f.label}: precisa ser .csv.` });
      if (f.type === 'number' && v !== undefined && (v < f.min || v > f.max)) details.push({ field: f.id, message: `${f.label}: fora do intervalo.` });
    }
    const unknown = Object.keys(args).filter((k) => !(action.fields || []).some((f) => f.id === k));
    if (unknown.length) throw new HttpError(400, 'Campo desconhecido.');
    if (details.length) {
      const err = new HttpError(422, 'Argumentos inválidos.');
      err.body.details = details;
      throw err;
    }
  }

  function command(bot, body) {
    const ss = sessionOf(bot.id);
    need(ss && ss.model.session !== 'ended', 409, 'O bot não está rodando.');
    need(ss.model.session === 'running', 409, 'O painel ainda está iniciando.');
    need(body && typeof body.name === 'string', 400, 'Corpo inválido.');
    const args = body.args || {};
    const [base, suffix] = body.name.split('.');
    if (suffix) {
      const editor = bot.ui.widgets.find((w) => w.id === base && w.type === 'message_editor');
      need(editor && ['save', 'delete', 'select', 'preview'].includes(suffix), 404, 'Ação não permitida.');
      return { ok: true, data: editMessages(ss, suffix, args) };
    }
    const action = bot.ui.actions.find((a) => a.id === body.name);
    need(action, 404, 'Ação não permitida.');
    const state = ss.model.state;
    need(action.when ? action.when.includes(state) : !['starting', 'stopping'].includes(state), 409, 'Ação indisponível neste estado.');
    validateArgs(action, args);
    runAction(ss, action, args);
    return { ok: true };
  }

  function answerPrompt(bot, promptId, body) {
    const ss = sessionOf(bot.id);
    need(ss && ss.model.session === 'running', 409, 'O bot não está rodando.');
    need(ss.afterPrompt && ss.afterPrompt.id === promptId, 404, 'Pergunta não encontrada.');
    const { begin } = ss.afterPrompt;
    ss.afterPrompt = null;
    emit(ss, { op: 'prompt_closed', id: promptId });
    if (body && body.answer) begin();
    else {
      status(ss, 'idle');
      log(ss, 'info', 'Execução cancelada pelo operador.');
    }
    return { ok: true };
  }

  // ---- rotas (parts = path sem /api/ dividido por "/") ----
  function route(method, parts, body) {
    const [root, id, action, extra] = parts;
    if (method === 'POST' && root === 'clipboard') {
      need(body && typeof body.text === 'string', 400, 'Corpo inválido.');
      window.__mockClipboard = body.text; // para conferir o TSV no console: window.__mockClipboard
      return { ok: true };
    }
    if (root !== 'bots' || !defOf(id)) return undefined;
    const bot = defOf(id);
    if (method === 'GET' && action === 'panel') {
      const ss = sessionOf(id);
      need(ss, 404, 'Não há painel para este bot.');
      return snapshot(ss);
    }
    if (method === 'DELETE' && action === 'panel') {
      const ss = sessionOf(id);
      need(ss, 404, 'Não há painel para este bot.');
      need(ss.model.session === 'ended', 409, 'A execução ainda está rodando.');
      sessions.delete(id);
      return { ok: true };
    }
    if (method === 'POST' && action === 'commands') return command(bot, body);
    if (method === 'POST' && action === 'prompts') return answerPrompt(bot, extra, body);
    if (method === 'POST' && (action === 'start' || action === 'restart')) {
      const old = sessionOf(id);
      if (old && old.model.session !== 'ended') {
        need(action === 'restart', 409, 'O bot já está rodando.');
        endSession(old, 'stopped');
      }
      return { execution: createSession(bot) };
    }
    if (method === 'POST' && action === 'stop') {
      const ss = sessionOf(id);
      need(ss && ss.model.session !== 'ended', 409, 'O bot não está rodando.');
      endSession(ss, 'stopped');
      return { ok: true };
    }
    return undefined;
  }

  return { route, isOpen: (id) => sessions.has(id), isPanelLive: (id) => Boolean(sessions.get(id) && sessions.get(id).model.session !== 'ended') };
}
