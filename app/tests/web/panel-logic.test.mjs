// Testes da lógica pura do painel (sem DOM). Rodar com: node --test app/tests/web
// Só desenvolvimento: o app em produção não usa Node.
import test from 'node:test';
import assert from 'node:assert/strict';
import {
  newSession, applySnapshot, applyEvent, applyOp, rowsOf, filterRows, toTsv, statusGroups,
  effectiveState, actionEnabled, tableKeys, formatDuration, formatCell, uploadName, todayISO, visibleRows, valueOf, toneOf,
  RESULTS_MAX, MAX_TABLE_ROWS, MAX_RESULT_ROWS, MAX_LIMITS,
} from '../../web/js/panel-logic.js';

const UI = { widgets: [{ id: 'fila', type: 'table', key: 'ficha', columns: [{ id: 'ficha' }, { id: 'nome' }, { id: 'status' }] }] };

function loaded() {
  const s = newSession('bot_x');
  s.tableKeys = tableKeys(UI);
  applySnapshot(s, {
    bot_id: 'bot_x', execution_id: 7, seq: 10, session: 'running', state: 'running',
    status: { message: 'Enviando', current: 'Ficha 1' }, values: { total: 3 },
    tables: { fila: { rows: [{ ficha: '1', nome: 'Ana Teste', status: 'pendente' }, { ficha: '2', nome: 'Bruno Teste', status: 'pendente' }], truncated: false } },
    log: [{ ts: '2026-01-01T10:00:00Z', level: 'info', message: 'ok' }], results: [], prompts: [], limits: [],
  });
  return s;
}

test('snapshot carrega o estado completo e marca o painel como carregado', () => {
  const s = loaded();
  assert.equal(s.panel, true);
  assert.equal(s.seq, 10);
  assert.equal(s.executionId, 7);
  assert.equal(effectiveState(s), 'running');
  assert.equal(rowsOf(s, 'fila').length, 2);
  assert.equal(s.values.total, 3);
});

test('evento em ordem aplica as operações e avança o seq', () => {
  const s = loaded();
  const r = applyEvent(s, { bot_id: 'bot_x', execution_id: 7, seq_from: 11, seq_to: 13, ops: [
    { op: 'set', values: { total: 5 } },
    { op: 'rows', table: 'fila', rows: [{ ficha: '2', status: 'enviado' }, { ficha: '3', nome: 'Caio Teste', status: 'pendente' }], remove: ['1'] },
    { op: 'status', state: 'paused', message: 'Pausado', current: '' },
  ] });
  assert.equal(r.outcome, 'applied');
  assert.equal(s.seq, 13);
  assert.equal(s.values.total, 5);
  assert.equal(s.state, 'paused');
  const rows = rowsOf(s, 'fila');
  assert.deepEqual(rows.map((x) => x.ficha), ['2', '3']);
  assert.equal(rows[0].nome, 'Bruno Teste', 'upsert mescla colunas');
  assert.equal(rows[0].status, 'enviado');
  assert.ok(r.dirty.has('values') && r.dirty.has('table:fila') && r.dirty.has('status'));
});

test('evento antigo é ignorado e lacuna pede nova foto', () => {
  const s = loaded();
  assert.equal(applyEvent(s, { execution_id: 7, seq_from: 5, seq_to: 10, ops: [{ op: 'set', values: { total: 99 } }] }).outcome, 'stale');
  assert.equal(s.values.total, 3);
  assert.equal(applyEvent(s, { execution_id: 7, seq_from: 12, seq_to: 12, ops: [] }).outcome, 'resync');
  assert.equal(s.seq, 10);
});

test('resync explícito, outra execução e painel não carregado pedem nova foto', () => {
  const s = loaded();
  assert.equal(applyEvent(s, { execution_id: 7, seq_from: 11, seq_to: 11, resync: true, ops: [] }).outcome, 'resync');
  assert.equal(applyEvent(s, { execution_id: 8, seq_from: 11, seq_to: 11, ops: [] }).outcome, 'resync');
  assert.equal(applyEvent(newSession('bot_x'), { execution_id: 1, seq_from: 1, seq_to: 1, ops: [] }).outcome, 'resync');
});

test('log é um anel e clear limpa tabela, log ou tudo', () => {
  const s = loaded();
  const ops = Array.from({ length: 600 }, (_, i) => ({ op: 'log', level: 'info', message: `l${i}` }));
  applyEvent(s, { execution_id: 7, seq_from: 11, seq_to: 610, ops });
  assert.equal(s.log.length, 500);
  assert.equal(s.log.at(-1).message, 'l599');
  applyOp(s, { op: 'clear', target: 'fila' });
  assert.equal(rowsOf(s, 'fila').length, 0);
  applyOp(s, { op: 'clear', target: 'log' });
  assert.equal(s.log.length, 0);
  applyOp(s, { op: 'rows', table: 'fila', rows: [{ ficha: '9' }] });
  const dirty = applyOp(s, { op: 'clear', target: '*' });
  assert.equal(rowsOf(s, 'fila').length, 0);
  assert.ok(dirty.has('*'));
});

test('resultado, pergunta e sessão encerrada entram no estado', () => {
  const s = loaded();
  applyOp(s, { op: 'result', result: { id: 'r1', title: 'Lote', row_count: 2, summary: 'ok', incompleto: false } });
  applyOp(s, { op: 'result', result: { id: 'r1', title: 'Lote', row_count: 3, summary: 'ok', incompleto: false } });
  assert.equal(s.results.length, 1);
  assert.equal(s.results[0].row_count, 3);
  applyOp(s, { op: 'prompt', prompt: { id: 'p1', title: 'T', message: 'M' } });
  assert.equal(s.prompts.length, 1);
  applyOp(s, { op: 'prompt_closed', id: 'p1' });
  assert.equal(s.prompts.length, 0);
  applyOp(s, { op: 'session', session: 'ended', status: 'success' });
  assert.equal(effectiveState(s), 'ended');
  assert.equal(actionEnabled({ id: 'iniciar', when: ['idle', 'done'] }, effectiveState(s)), false);
});

test('ação respeita when e, sem when, bloqueia starting e stopping', () => {
  assert.equal(actionEnabled({ when: ['idle', 'done'] }, 'idle'), true);
  assert.equal(actionEnabled({ when: ['idle', 'done'] }, 'running'), false);
  assert.equal(actionEnabled({}, 'running'), true);
  assert.equal(actionEnabled({}, 'starting'), false);
  assert.equal(actionEnabled({}, 'stopping'), false);
  assert.equal(actionEnabled({}, 'ended'), false);
  assert.equal(actionEnabled({}, 'none'), false);
});

test('filtro de linhas procura em todas as colunas sem diferenciar maiúsculas', () => {
  const s = loaded();
  const cols = UI.widgets[0].columns;
  assert.equal(filterRows(rowsOf(s, 'fila'), cols, 'BRUNO').length, 1);
  assert.equal(filterRows(rowsOf(s, 'fila'), cols, '  ').length, 2);
  assert.equal(filterRows(rowsOf(s, 'fila'), cols, 'nada').length, 0);
});

test('TSV usa CRLF e troca tabs e quebras de linha por espaço', () => {
  const cols = [{ id: 'a', label: 'A' }, { id: 'b', label: 'B\tx' }];
  const rows = [['1', 'duas\nlinhas'], ['t\tab', 7]];
  assert.equal(toTsv(cols, rows, { header: false }), '1\tduas linhas\r\nt ab\t7');
  assert.equal(toTsv(cols, rows, { header: true }), 'A\tB x\r\n1\tduas linhas\r\nt ab\t7');
  assert.equal(toTsv(cols, [], { header: true }), 'A\tB x');
});

test('agrupa linhas por coluna de status mantendo a ordem', () => {
  const result = { columns: [{ id: 'f', label: 'F' }, { id: 'tipo', label: 'Tipo' }], status_column: 'tipo', rows: [['1', 'PIX'], ['2', 'SITE'], ['3', 'PIX'], ['4', '']] };
  const groups = statusGroups(result);
  assert.deepEqual(groups.map((g) => [g.status, g.rows.length]), [['PIX', 2], ['SITE', 1], ['(sem status)', 1]]);
  assert.deepEqual(statusGroups({ ...result, status_column: undefined }), []);
});

test('formatadores', () => {
  assert.equal(formatDuration(75), '01:15');
  assert.equal(formatDuration(3725), '1:02:05');
  assert.equal(formatDuration(-3), '00:00');
  assert.equal(formatCell('x', 'text'), 'x');
  assert.equal(formatCell(12, 'number'), '12');
  assert.match(formatCell(1234.5, 'money'), /1\.234,50/);
  assert.equal(formatCell('2026-12-18', 'date'), '18/12/2026');
  assert.equal(formatCell(null, 'text'), '');
  assert.equal(todayISO(new Date(2026, 11, 8)), '2026-12-08');
  assert.equal(uploadName('planilha.csv', new Date(2026, 11, 8, 9, 5, 3)), '20261208-090503_planilha.csv');
});

test('resultado: o mesmo id substitui, e passa de 20 o mais antigo sai', () => {
  const s = loaded();
  for (let i = 0; i < RESULTS_MAX + 3; i++) applyOp(s, { op: 'result', result: { id: `r${i}`, title: `T${i}`, row_count: i } });
  assert.equal(s.results.length, RESULTS_MAX);
  assert.equal(s.results[0].id, 'r3');
  applyOp(s, { op: 'result', result: { id: 'r5', title: 'novo', row_count: 99 } });
  assert.equal(s.results.filter((r) => r.id === 'r5').length, 1);
  assert.equal(s.results.find((r) => r.id === 'r5').title, 'novo');
});

test('snapshot limita linhas de resultado, de tabela e deduplica avisos de limite', () => {
  const s = newSession('b');
  s.tableKeys = tableKeys(UI);
  const big = Array.from({ length: MAX_RESULT_ROWS + 5 }, (_, i) => [String(i)]);
  const rows = Array.from({ length: MAX_TABLE_ROWS + 5 }, (_, i) => ({ ficha: String(i) }));
  applySnapshot(s, { execution_id: 1, seq: 1, tables: { fila: { rows } }, results: [{ id: 'r', columns: [], rows: big }],
    limits: [{ target: 'fila', message: 'x' }, { target: 'fila', message: 'x' }] });
  assert.equal(s.results[0].rows.length, MAX_RESULT_ROWS);
  assert.equal(s.results[0].truncated, true);
  assert.equal(s.tables.get('fila').size, MAX_TABLE_ROWS);
  assert.equal(s.limits.filter((l) => l.message === 'x').length, 1);
  assert.ok(s.limits.length <= MAX_LIMITS);
});

test('linhas novas além do teto são descartadas com um único aviso; atualizar linha existente continua valendo', () => {
  const s = newSession('b');
  s.tableKeys = tableKeys(UI);
  s.panel = true;
  s.loaded = true;
  const first = Array.from({ length: MAX_TABLE_ROWS }, (_, i) => ({ ficha: String(i), status: 'a' }));
  applyOp(s, { op: 'rows', table: 'fila', rows: first });
  applyOp(s, { op: 'rows', table: 'fila', rows: [{ ficha: 'extra' }] });
  const dirty = applyOp(s, { op: 'rows', table: 'fila', rows: [{ ficha: 'extra2' }, { ficha: '0', status: 'b' }] });
  assert.equal(s.tables.get('fila').size, MAX_TABLE_ROWS);
  assert.equal(s.tables.get('fila').get('0').status, 'b');
  assert.equal(s.limits.length, 1);
  assert.equal(dirty.has('limits'), false, 'aviso repetido não suja a tela');
});

test('limit repetido no evento não duplica', () => {
  const s = loaded();
  applyOp(s, { op: 'limit', target: 'fila', message: 'cheio' });
  applyOp(s, { op: 'limit', target: 'fila', message: 'cheio' });
  assert.equal(s.limits.length, 1);
});

test('evento com faixa sobreposta ao seq atual pede nova foto; contida é ignorada', () => {
  const s = loaded(); // seq 10
  assert.equal(applyEvent(s, { execution_id: 7, seq_from: 8, seq_to: 12, ops: [{ op: 'set', values: { total: 77 } }] }).outcome, 'resync');
  assert.equal(s.values.total, 3, 'nada aplicado pela metade');
  assert.equal(applyEvent(s, { execution_id: 7, seq_from: 9, seq_to: 10, ops: [] }).outcome, 'stale');
});

test('valores e tons com ids herdados do protótipo não vazam', () => {
  const s = loaded();
  applyOp(s, { op: 'set', values: { constructor: 'meu', __proto__: 'x' } });
  assert.equal(valueOf(s, 'constructor'), 'meu');
  assert.equal(valueOf(s, 'toString'), undefined);
  assert.equal(valueOf(s, 'hasOwnProperty'), undefined);
  assert.equal(toneOf({ ok: 'ok' }, 'constructor'), undefined);
  assert.equal(toneOf({ ok: 'ok' }, 'ok'), 'ok');
  const keys = tableKeys({ widgets: [{ id: 'toString', type: 'table', key: 'k' }] });
  assert.equal(keys.toString, 'k');
  assert.equal(tableKeys(UI).valueOf, undefined);
  const op = { op: 'rows', table: 'constructor', rows: [{ k: '1' }] };
  applyOp(s, op); // tabela não declarada: ignorada
  assert.equal(s.tables.has('constructor'), false);
});

test('visibleRows: sem filtro percorre só até o teto; filtro conta tudo; recentes primeiro', () => {
  const s = newSession('b');
  s.tableKeys = tableKeys(UI);
  const cols = UI.widgets[0].columns;
  applyOp(s, { op: 'rows', table: 'fila', rows: Array.from({ length: 1000 }, (_, i) => ({ ficha: String(i), nome: i % 10 === 0 ? 'Zé Teste' : 'Outro', status: 'p' })) });
  let r = visibleRows(s, 'fila', cols, { cap: 200 });
  assert.equal(r.rows.length, 200);
  assert.equal(r.total, 1000);
  assert.equal(r.rows[0].ficha, '0');
  r = visibleRows(s, 'fila', cols, { cap: 200, query: 'zé' });
  assert.equal(r.matched, 100);
  applyOp(s, { op: 'rows', table: 'fila', rows: [{ ficha: '900', status: 'ok' }] });
  r = visibleRows(s, 'fila', cols, { cap: 5, recent: true });
  assert.equal(r.rows[0].ficha, '900');
  assert.equal(visibleRows(s, 'nada', cols, { cap: 5 }).rows.length, 0);
});

test('formatCell: bordas de dinheiro, data e número', () => {
  assert.equal(formatCell('abc', 'money'), 'abc');
  assert.equal(formatCell('', 'money'), '');
  assert.equal(formatCell('2026-12-18T10:00:00Z', 'date'), '18/12/2026');
  assert.equal(formatCell('não é data', 'date'), 'não é data');
  assert.equal(formatCell('não é data', 'datetime'), 'não é data');
  assert.equal(formatCell('12', 'number'), '12');
  assert.equal(formatCell(0, 'text'), '0');
  assert.equal(formatCell(undefined, 'text'), '');
});

test('result_removed tira o resultado; truncated do resumo é mantido', () => {
  const s = loaded();
  applyOp(s, { op: 'result', result: { id: 'a', title: 'A', row_count: 5, truncated: true } });
  applyOp(s, { op: 'result', result: { id: 'b', title: 'B', row_count: 1, truncated: false } });
  assert.equal(s.results.find((r) => r.id === 'a').truncated, true);
  const dirty = applyOp(s, { op: 'result_removed', id: 'a' });
  assert.deepEqual(s.results.map((r) => r.id), ['b']);
  assert.ok(dirty.has('results'));
  applyOp(s, { op: 'result_removed', id: 'nao-existe' });
  assert.equal(s.results.length, 1);
});
