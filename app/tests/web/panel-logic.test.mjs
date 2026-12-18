// Testes da lógica pura do painel (sem DOM). Rodar com: node --test app/tests/web
// Só desenvolvimento: o app em produção não usa Node.
import test from 'node:test';
import assert from 'node:assert/strict';
import {
  newSession, applySnapshot, applyEvent, applyOp, rowsOf, filterRows, toTsv, statusGroups,
  effectiveState, actionEnabled, tableKeys, formatDuration, formatCell, uploadName, todayISO,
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
