// Testes do núcleo do store de painéis com dependências falsas. Rodar: node --test app/tests/web
import test from 'node:test';
import assert from 'node:assert/strict';
import { createPanelStore, QUEUE_MAX, MAX_RESYNC_LOOPS, MAX_RETRIES } from '../../web/js/panels-core.js';

const UI = { widgets: [{ id: 'fila', type: 'table', key: 'k', columns: [{ id: 'k' }] }] };
const snap = (over = {}) => ({ bot_id: 'b', execution_id: 1, seq: 5, session: 'running', state: 'running', status: { message: '', current: '' }, values: {}, tables: { fila: { rows: [{ k: '1' }] } }, log: [], results: [], prompts: [], limits: [], ...over });
const deferred = () => { let resolve; let reject; const promise = new Promise((a, b) => { resolve = a; reject = b; }); return { promise, resolve, reject }; };
const httpError = (status) => Object.assign(new Error(`http ${status}`), { status });
const flush = () => new Promise((r) => setImmediate(r));

function setup(over = {}) {
  const calls = [];
  const deps = {
    api: {
      panel: async () => snap(),
      closePanel: async () => { calls.push('delete'); return { ok: true }; },
      botAction: async (id, action) => { calls.push(action); },
      answerPrompt: async (id, pid, answer) => { calls.push(`answer:${pid}:${answer}`); },
    },
    confirm: async () => true,
    toast: (msg, kind) => calls.push(`toast:${kind}`),
    botName: (id) => id,
    getBotUi: () => UI,
    wait: async () => {},
    later: (fn) => calls.push(fn),
    logError: () => {},
    ...over,
  };
  return { store: createPanelStore(deps), calls, deps };
}

test('eventos que chegam durante o fetch ficam na fila e são reaplicados em ordem', async () => {
  const d = deferred();
  const { store } = setup({ api: { panel: () => d.promise } });
  const s = store.open('b');
  store.handleEvent({ bot_id: 'b', execution_id: 1, seq_from: 6, seq_to: 6, ops: [{ op: 'set', values: { a: 1 } }] });
  store.handleEvent({ bot_id: 'b', execution_id: 1, seq_from: 7, seq_to: 7, ops: [{ op: 'rows', table: 'fila', rows: [{ k: '2' }] }] });
  d.resolve(snap());
  await s.fetching;
  assert.equal(s.seq, 7);
  assert.equal(s.values.a, 1);
  assert.equal(s.tables.get('fila').size, 2);
});

test('evento com lacuna na fila provoca nova foto e o laço termina', async () => {
  let n = 0;
  const { store } = setup({ api: { panel: async () => { n += 1; return snap({ seq: n === 1 ? 5 : 9 }); } } });
  const s = store.open('b');
  store.handleEvent({ bot_id: 'b', execution_id: 1, seq_from: 8, seq_to: 8, ops: [] }); // pula o 6 e o 7
  await s.fetching;
  assert.equal(n, 2);
  assert.equal(s.seq, 9);
});

test('laço de resync infinito para no limite e agenda uma nova tentativa sem erro', async () => {
  let n = 0;
  const api = { panel: async () => { n += 1; await Promise.resolve(); store.handleEvent({ bot_id: 'b', execution_id: 1, seq_from: 999, seq_to: 999, ops: [] }); return snap(); } };
  const { store, calls } = setup({ api });
  const s = store.open('b'); // cada foto chega com um evento de lacuna: nunca assenta
  await s.fetching;
  assert.equal(n, MAX_RESYNC_LOOPS);
  assert.equal(s.loadError, null);
  assert.equal(calls.filter((c) => typeof c === 'function').length, 1, 'tentativa agendada');
});

test('fila estourada descarta os eventos e força nova foto', async () => {
  const d = deferred();
  let n = 0;
  const { store } = setup({ api: { panel: () => { n += 1; return n === 1 ? d.promise : Promise.resolve(snap()); } } });
  const s = store.open('b');
  for (let i = 0; i < QUEUE_MAX + 1; i++) store.handleEvent({ bot_id: 'b', execution_id: 1, seq_from: 6 + i, seq_to: 6 + i, ops: [] });
  d.resolve(snap());
  await s.fetching;
  assert.equal(n, 2);
});

test('pergunta com o mesmo id em outra execução aparece de novo; na mesma execução não repete', async () => {
  const shown = [];
  let exec = 1;
  const { store } = setup({
    confirm: async (o) => { shown.push(o.message); return true; },
    api: { panel: async () => snap({ execution_id: exec, prompts: [{ id: 'p1', title: 'T', message: `exec ${exec}` }] }), answerPrompt: async () => {} },
  });
  const s = store.open('b');
  await s.fetching;
  await flush();
  assert.deepEqual(shown, ['exec 1']);
  await store.refresh('b'); // mesma execução, pergunta já respondida localmente e relida pelo servidor
  await flush();
  assert.deepEqual(shown, ['exec 1']);
  exec = 2;
  await store.refresh('b');
  await flush();
  assert.deepEqual(shown, ['exec 1', 'exec 2']);
});

test('pergunta fechada pelo bot aborta o diálogo e não responde', async () => {
  let aborted = false;
  const answers = [];
  const { store } = setup({
    confirm: (o) => new Promise((resolve) => o.signal.addEventListener('abort', () => { aborted = true; resolve(false); })),
    api: { panel: async () => snap({ prompts: [{ id: 'p1', title: 'T', message: 'M' }] }), answerPrompt: async (...a) => answers.push(a) },
  });
  const s = store.open('b');
  await s.fetching;
  await flush();
  store.handleEvent({ bot_id: 'b', execution_id: 1, seq_from: 6, seq_to: 6, ops: [{ op: 'prompt_closed', id: 'p1' }] });
  await flush();
  assert.equal(aborted, true);
  assert.deepEqual(answers, []);
});

test('fechar aba adotada e nunca carregada lê a foto, confirma, para o bot e descarta o painel', async () => {
  let ended = false;
  const c = [];
  const { store } = setup({
    api: {
      panel: async () => snap({ session: ended ? 'ended' : 'running' }),
      botAction: async (id, a) => { c.push(a); ended = true; },
      closePanel: async () => { c.push('delete'); },
      answerPrompt: async () => {},
    },
  });
  store.syncBots([{ id: 'b', ui: UI, panel_open: true }]);
  assert.equal(store.get('b').loaded, false);
  assert.equal(await store.close('b'), true);
  assert.deepEqual(c, ['stop', 'delete']);
  assert.equal(store.isOpen('b'), false);
});

test('fechar aba com confirmação recusada não para nada', async () => {
  const c = [];
  const { store } = setup({ confirm: async () => false, api: { panel: async () => snap(), botAction: async (id, a) => c.push(a), closePanel: async () => c.push('delete') } });
  store.syncBots([{ id: 'b', ui: UI, panel_open: true }]);
  assert.equal(await store.close('b'), false);
  assert.deepEqual(c, []);
  assert.equal(store.isOpen('b'), true);
});

test('DELETE com 409 relê a foto e repete quando a sessão já terminou', async () => {
  let deletes = 0;
  let panelCalls = 0;
  const { store } = setup({
    api: {
      panel: async () => { panelCalls += 1; return snap({ session: 'ended' }); },
      closePanel: async () => { deletes += 1; if (deletes === 1) throw httpError(409); },
      botAction: async () => {},
      answerPrompt: async () => {},
    },
  });
  store.open('b');
  await store.get('b').fetching;
  assert.equal(await store.close('b'), true);
  assert.equal(deletes, 2);
  assert.ok(panelCalls >= 2, 'releu a foto após o 409');
});

test('DELETE com 409 e a sessão voltando a rodar não fecha a aba', async () => {
  let n = 0;
  const { store, calls } = setup({
    confirm: async () => true,
    api: {
      panel: async () => { n += 1; return snap({ session: n === 1 ? 'ended' : 'running' }); },
      closePanel: async () => { throw httpError(409); },
      botAction: async () => {},
      answerPrompt: async () => {},
    },
    wait: async () => {},
  });
  store.open('b');
  await store.get('b').fetching;
  assert.equal(await store.close('b'), false);
  assert.ok(calls.includes('toast:warn'));
  assert.equal(store.isOpen('b'), true);
});

test('painel inexistente (404) vira sessão sem painel e fechar não chama DELETE', async () => {
  const c = [];
  const { store } = setup({ api: { panel: async () => { throw httpError(404); }, closePanel: async () => c.push('delete') } });
  const s = store.open('b');
  await s.fetching;
  assert.equal(s.panel, false);
  assert.equal(await store.close('b'), true);
  assert.deepEqual(c, []);
});

test('evento de sessão adotada e não carregada é ignorado até abrir', async () => {
  let n = 0;
  const { store } = setup({ api: { panel: async () => { n += 1; return snap(); } } });
  store.syncBots([{ id: 'b', ui: UI, panel_open: true }]);
  store.handleEvent({ bot_id: 'b', execution_id: 1, seq_from: 1, seq_to: 1, ops: [] });
  await flush();
  assert.equal(n, 0);
});

test('retentativas agendadas têm teto: depois de MAX_RETRIES vira erro de carga', async () => {
  const api = { panel: async () => { await Promise.resolve(); store.handleEvent({ bot_id: 'b', execution_id: 1, seq_from: 999, seq_to: 999, ops: [] }); return snap(); } };
  const { store, calls } = setup({ api });
  const s = store.open('b');
  await s.fetching;
  let rounds = 0;
  while (s.loadError === null && rounds < MAX_RETRIES + 5) {
    const retry = calls.filter((c) => typeof c === 'function').pop();
    calls.length = 0;
    retry();
    await s.fetching;
    rounds += 1;
  }
  assert.ok(s.loadError, 'desistiu com erro');
  assert.ok(rounds <= MAX_RETRIES + 1);
});

test('watchExisting não recria sessão fechada', async () => {
  const { store } = setup({ api: { panel: async () => snap({ session: 'ended' }), closePanel: async () => {}, botAction: async () => {} } });
  store.open('b');
  await store.get('b').fetching;
  await store.close('b');
  const off = store.watchExisting('b', () => {});
  assert.equal(store.isOpen('b'), false);
  off();
});
