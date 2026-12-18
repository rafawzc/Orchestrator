// Cadeias: lista, editor de passos ordenáveis, execução e linha do tempo ao vivo.
import { h, replace, icon } from '../dom.js';
import { api } from '../api.js';
import { state, setBots, botName } from '../state.js';
import { fmtDuration } from '../format.js';
import { pageHeader, loadingState, errorState, emptyState, statusPill, attempt, confirmDialog, timeEl, field } from '../ui.js';

const RUNS_LIMIT = 15;
const move = (arr, from, to) => {
  const next = [...arr];
  next.splice(to, 0, next.splice(from, 1)[0]);
  return next;
};

export async function mount(host) {
  if (!state.bots.length) {
    try { setBots(await api.bots()); } catch { /* o editor avisa se faltar bot */ }
  }
  let chains = [];
  let runs = [];
  let draft = null; // { id?, name, steps, stop_on_error }
  const listHost = h('div');
  const editorHost = h('div');
  const runsHost = h('div');
  const newBtn = h('button', { class: 'btn btn-primary', type: 'button', text: 'Nova cadeia' });
  host.append(pageHeader('Cadeias', 'Execute bots em sequência: A → B → C', newBtn), editorHost, listHost,
    h('section', { class: 'card' }, h('h2', { text: 'Execuções' }), runsHost));

  const flow = (steps) => (steps.length === 0
    ? h('p', { class: 'muted', text: 'sem passos' })
    : h('ol', { class: 'flow-chips', 'aria-label': 'Ordem dos passos' }, steps.map((id, i) => h('li', null, i > 0 ? icon('arrow', 14) : null, h('span', { class: 'flow-chip', text: botName(id) })))));

  function renderList() {
    replace(listHost, chains.length === 0
      ? h('section', { class: 'card' }, emptyState('Nenhuma cadeia criada', 'Crie uma para encadear bots, por exemplo coletar → processar → enviar.'))
      : h('div', { class: 'cards' }, chains.map(chainCard)));
  }

  function chainCard(c) {
    const run = h('button', { class: 'btn btn-primary', type: 'button', text: 'Executar', 'aria-label': `Executar cadeia ${c.name}` });
    run.addEventListener('click', async () => {
      run.disabled = true;
      const r = await attempt(() => api.runChain(c.id), `Cadeia ${c.name} iniciada.`);
      run.disabled = false;
      if (r && r.id) upsertRun(r);
    });
    const edit = h('button', { class: 'btn', type: 'button', text: 'Editar', 'aria-label': `Editar cadeia ${c.name}`, onclick: () => openEditor(c) });
    const del = h('button', { class: 'btn btn-danger-ghost', type: 'button', text: 'Excluir', 'aria-label': `Excluir cadeia ${c.name}` });
    del.addEventListener('click', async () => {
      const yes = await confirmDialog({ title: 'Excluir cadeia', message: `Excluir a cadeia "${c.name}"? Os bots não são afetados.`, confirmLabel: 'Excluir', danger: true });
      if (yes && (await attempt(() => api.deleteChain(c.id), 'Cadeia excluída.'))) await load();
    });
    return h('article', { class: 'card' }, h('h2', { text: c.name }), flow(c.steps),
      h('p', { class: 'muted small', text: c.stop_on_error ? 'Para no primeiro erro' : 'Continua mesmo com erro' }),
      h('div', { class: 'actions' }, run, edit, del));
  }

  function openEditor(chain) {
    draft = chain ? { id: chain.id, name: chain.name, steps: [...chain.steps], stop_on_error: chain.stop_on_error }
      : { name: '', steps: [state.bots[0] ? state.bots[0].id : ''].filter(Boolean), stop_on_error: true };
    renderEditor();
    editorHost.querySelector('input')?.focus();
  }

  function stepRow(id, i) {
    const sel = h('select', { class: 'input', 'aria-label': `Passo ${i + 1}` },
      state.bots.map((b) => h('option', { value: b.id, text: b.name, selected: b.id === id })),
      state.bots.some((b) => b.id === id) ? null : h('option', { value: id, text: `${id} (não encontrado)`, selected: true }));
    sel.addEventListener('change', () => { draft.steps[i] = sel.value; });
    const btn = (label, name, disabled, fn) => h('button', { class: 'icon-btn', type: 'button', 'aria-label': `${label} passo ${i + 1}`, disabled, onclick: fn }, icon(name, 16));
    return h('li', { class: 'step-row' }, h('span', { class: 'step-n', text: String(i + 1) }), sel,
      btn('Subir', 'up', i === 0, () => { draft.steps = move(draft.steps, i, i - 1); renderEditor(); }),
      btn('Descer', 'down', i === draft.steps.length - 1, () => { draft.steps = move(draft.steps, i, i + 1); renderEditor(); }),
      btn('Remover', 'close', false, () => { draft.steps = draft.steps.filter((_, j) => j !== i); renderEditor(); }));
  }

  function renderEditor() {
    if (!draft) return replace(editorHost);
    const name = h('input', { class: 'input', type: 'text', maxlength: '80', required: true, value: draft.name });
    name.addEventListener('input', () => { draft.name = name.value; });
    const stop = h('input', { type: 'checkbox', checked: draft.stop_on_error });
    stop.addEventListener('change', () => { draft.stop_on_error = stop.checked; });
    const add = h('button', { class: 'btn', type: 'button', text: 'Adicionar passo', disabled: state.bots.length === 0,
      onclick: () => { draft.steps = [...draft.steps, state.bots[0].id]; renderEditor(); } });
    const form = h('form', { class: 'card editor', novalidate: true },
      h('h2', { text: draft.id ? 'Editar cadeia' : 'Nova cadeia' }),
      field('Nome', name),
      h('fieldset', { class: 'steps' }, h('legend', { text: 'Passos, na ordem de execução' }),
        draft.steps.length ? h('ol', { class: 'step-list' }, draft.steps.map(stepRow)) : h('p', { class: 'muted', text: 'Adicione ao menos um passo.' }), add),
      h('label', { class: 'check' }, stop, 'Parar no primeiro erro'),
      h('div', { class: 'actions' }, h('button', { class: 'btn btn-primary', type: 'submit', text: 'Salvar cadeia' }),
        h('button', { class: 'btn', type: 'button', text: 'Cancelar', onclick: () => { draft = null; renderEditor(); } })));
    form.addEventListener('submit', async (e) => {
      e.preventDefault();
      const payload = { name: draft.name.trim(), steps: draft.steps, stop_on_error: draft.stop_on_error };
      if (!payload.name || payload.steps.length === 0) {
        await attempt(async () => { throw new Error('Informe um nome e ao menos um passo.'); });
        return;
      }
      const saved = await attempt(() => (draft.id ? api.updateChain(draft.id, { ...payload, id: draft.id }) : api.createChain(payload)), 'Cadeia salva.');
      if (saved) { draft = null; renderEditor(); await load(); }
    });
    replace(editorHost, form);
  }

  function runView(r) {
    // Mostra os passos da própria execução (não a definição atual, que pode ter mudado).
    const steps = r.steps || [];
    return h('li', { class: 'run' },
      h('div', { class: 'run-head' }, h('strong', { text: r.chain_name || r.chain_id }), statusPill(r.status), timeEl(r.started_at)),
      h('ol', { class: 'timeline' }, steps.map((s, i) => h('li', { class: `tl-step tl-${s.status}` },
        h('span', { class: 'tl-node', 'aria-hidden': 'true', text: String(i + 1) }),
        h('span', { class: 'tl-name', text: botName(s.bot_id) }), statusPill(s.status),
        h('span', { class: 'muted small mono', text: s.duration_ms > 0 ? fmtDuration(s.duration_ms) : '' })))),
      r.error ? h('p', { class: 'error-text', text: r.error }) : null);
  }

  function renderRuns() {
    replace(runsHost, runs.length === 0 ? emptyState('Nenhuma execução ainda', 'Use Executar em uma cadeia para ver a linha do tempo aqui.') : h('ul', { class: 'plain-list runs' }, runs.map(runView)));
  }

  function upsertRun(r) {
    runs = [r, ...runs.filter((x) => x.id !== r.id)].slice(0, RUNS_LIMIT);
    renderRuns();
  }

  async function load() {
    try {
      [chains, runs] = await Promise.all([api.chains().then((c) => c || []), api.chainRuns({ limit: RUNS_LIMIT }).then((r) => r || [])]);
      renderList();
      renderRuns();
    } catch (err) {
      replace(listHost, errorState(err, load));
    }
  }
  newBtn.addEventListener('click', () => openEditor(null));
  listHost.appendChild(loadingState());
  await load();
  return {
    refresh: () => { if (!draft) return load(); },
    onEvent: (evt) => { if (evt.type === 'chain') upsertRun(evt.data); },
  };
}
