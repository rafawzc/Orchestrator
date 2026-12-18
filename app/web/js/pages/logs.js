// Logs: terminal ao vivo com filtros, cabeçalho por execução, rolagem automática e cópia.
import { h, clear, debounce } from '../dom.js';
import { api } from '../api.js';
import { subscribe } from '../events.js';
import { state, botName, setBots } from '../state.js';
import { fmtClock } from '../format.js';
import { pageHeader, toast } from '../ui.js';

const INITIAL_LIMIT = 500;
const REFRESH_LIMIT = 1000;
const MAX_LINES = 5000; // linhas (e ids vistos) mantidas na memória
const LEVELS = ['DEBUG', 'INFO', 'WARN', 'ERROR'];
const LEVEL_CLASS = { DEBUG: 'lv-debug', INFO: 'lv-info', WARN: 'lv-warn', WARNING: 'lv-warn', ERROR: 'lv-err', ERRO: 'lv-err', FATAL: 'lv-err' };
const BOTTOM_SLACK_PX = 24;
const SEARCH_DEBOUNCE_MS = 300;

const levelOf = (e) => String(e.level || 'INFO').toUpperCase();
const isError = (lv) => LEVEL_CLASS[lv] === 'lv-err';
const isWarn = (lv) => LEVEL_CLASS[lv] === 'lv-warn';

export async function mount(host, params) {
  const filters = { bot: params.get('bot') || '', execution: params.get('execution') || '', level: '', q: '' };
  let follow = true;
  let lastExec = null;
  let lineCount = 0;
  let entryCount = 0;
  let errorCount = 0;
  let warnCount = 0;
  let lastId = 0;
  let seenIds = new Set();
  let failed = false;
  let requestToken = 0;
  let ready = false; // false durante o mount: eventos da ponte ficam no buffer
  let raf = 0;
  let destroyed = false;
  const pending = [];

  if (!state.bots.length) {
    try { setBots(await api.bots()); } catch { /* a lista de bots só alimenta o filtro */ }
  }
  const botSel = h('select', { class: 'input', 'aria-label': 'Filtrar por bot' }, h('option', { value: '', text: 'Todos os bots' }),
    state.bots.map((b) => h('option', { value: b.id, text: b.name, selected: b.id === filters.bot })));
  const levelSel = h('select', { class: 'input', 'aria-label': 'Filtrar por nível' }, h('option', { value: '', text: 'Todos os níveis' }),
    LEVELS.map((l) => h('option', { value: l, text: l })));
  const search = h('input', { class: 'input', type: 'search', placeholder: 'Buscar no texto…', 'aria-label': 'Buscar no texto dos logs' });
  const execChip = h('button', { class: 'chip', type: 'button', hidden: true });
  const followBtn = h('button', { class: 'btn', type: 'button' });
  const copyBtn = h('button', { class: 'btn', type: 'button', text: 'Copiar' });
  const clearBtn = h('button', { class: 'btn btn-ghost', type: 'button', text: 'Limpar tela' });
  // aria-live="off": leitor de tela não narra cada linha; o resumo abaixo é o aviso acessível.
  const term = h('div', { class: 'terminal', role: 'log', 'aria-live': 'off', 'aria-label': 'Logs dos bots', tabindex: 0 });
  const summary = h('p', { class: 'sr-only', role: 'status' });
  const liveTag = h('span', { class: 'term-live' });
  const termCount = h('span', { class: 'term-count' });
  const termFrame = h('div', { class: 'term-frame' },
    h('div', { class: 'term-bar' }, h('span', { class: 'term-dots', 'aria-hidden': 'true' }, h('i'), h('i'), h('i')), h('span', { class: 'term-title', text: 'orchestrator ~ logs' }), h('span', { class: 'spacer' }), termCount, liveTag), term);

  host.append(
    pageHeader('Logs', 'Saída dos bots em tempo real'),
    h('div', { class: 'toolbar' }, botSel, levelSel, search, execChip, h('span', { class: 'spacer' }), followBtn, copyBtn, clearBtn),
    termFrame, summary,
    h('p', { class: 'muted small foot', text: 'Dados pessoais são mascarados e os logs são apagados após 24 h.' }));

  const paintFollow = () => {
    followBtn.textContent = follow ? 'Pausar rolagem' : 'Retomar rolagem';
    liveTag.textContent = follow ? 'ao vivo' : 'pausado';
    liveTag.classList.toggle('is-paused', !follow);
  };
  const paintChip = () => {
    execChip.hidden = !filters.execution;
    execChip.textContent = `Execução #${filters.execution} ✕`;
    execChip.setAttribute('aria-label', `Remover filtro da execução ${filters.execution}`);
  };
  const scrollDown = () => { term.scrollTop = term.scrollHeight; };
  const paintSummary = () => {
    termCount.textContent = `${entryCount} linhas`;
    summary.textContent = entryCount === 0 ? 'Nenhum log exibido.' : `${entryCount} linhas de log exibidas, ${errorCount} erros e ${warnCount} avisos.`;
  };

  function placeholder(...nodes) {
    clear(term);
    term.appendChild(h('div', { class: 'terminal-empty muted' }, ...nodes));
  }
  const showEmpty = () => placeholder('Nenhum log para estes filtros.');
  const showError = (message) => placeholder(
    h('strong', { class: 'error-text', text: 'Não foi possível carregar os logs.' }), h('span', { class: 'block', text: message }),
    h('button', { class: 'btn', type: 'button', text: 'Tentar de novo', onclick: () => reloadAll() }));

  function matches(e) {
    if (filters.bot && e.bot_id !== filters.bot) return false;
    if (filters.execution && String(e.execution_id) !== filters.execution) return false;
    if (filters.level && levelOf(e) !== filters.level) return false;
    if (filters.q && !String(e.message).toLowerCase().includes(filters.q.toLowerCase())) return false;
    return true;
  }

  function lineEl(e) {
    const lv = levelOf(e);
    return h('div', { class: `log-line ${LEVEL_CLASS[lv] || 'lv-info'}`, dataset: { copy: `${fmtClock(e.ts)} ${lv} ${e.message}` } },
      h('span', { class: 'log-ts', text: fmtClock(e.ts) }),
      h('span', { class: 'log-lv', text: lv }),
      h('span', { class: 'log-msg', text: e.message }));
  }

  function trim() {
    while (lineCount > MAX_LINES && term.firstChild) {
      term.removeChild(term.firstChild);
      lineCount--;
    }
    // Ids vistos: Set mantém a ordem de inserção, então descartamos os mais antigos.
    while (seenIds.size > MAX_LINES) seenIds.delete(seenIds.values().next().value);
  }

  function append(entries) {
    const fresh = entries.filter((e) => !seenIds.has(e.id));
    if (fresh.length === 0) return;
    if (!term.querySelector('.log-line, .log-group')) clear(term);
    const frag = document.createDocumentFragment();
    for (const e of fresh) {
      seenIds.add(e.id);
      if (Number(e.id) > lastId) lastId = Number(e.id);
      if (e.execution_id !== lastExec) {
        lastExec = e.execution_id;
        const title = `${botName(e.bot_id)} · execução #${e.execution_id}`;
        frag.appendChild(h('div', { class: 'log-group', dataset: { copy: `--- ${title} ---` }, text: title }));
        lineCount++;
      }
      frag.appendChild(lineEl(e));
      lineCount++;
      entryCount++;
      const lv = levelOf(e);
      if (isError(lv)) errorCount++;
      else if (isWarn(lv)) warnCount++;
    }
    term.appendChild(frag);
    trim();
    if (follow) scrollDown();
  }

  const query = (extra) => ({ bot: filters.bot, execution: filters.execution, level: filters.level, q: filters.q, ...extra });

  async function reloadAll() {
    const token = ++requestToken;
    seenIds = new Set();
    lastExec = null;
    lineCount = 0;
    entryCount = 0;
    errorCount = 0;
    warnCount = 0;
    lastId = 0;
    failed = false;
    placeholder('Carregando…');
    let entries;
    try {
      entries = (await api.logs(query({ limit: INITIAL_LIMIT }))) || [];
    } catch (err) {
      if (token !== requestToken || destroyed) return; // resposta antiga: descartada
      failed = true;
      showError(err.message);
      return;
    }
    if (token !== requestToken || destroyed) return;
    if (entries.length === 0) showEmpty();
    else append(entries);
    follow = true;
    paintFollow();
    scrollDown();
    // Eventos que chegaram durante a carga entram agora (duplicatas são filtradas por id).
    flush();
    paintSummary();
  }

  // Busca só o que é mais novo que o último id (reserva dos eventos).
  async function refresh() {
    if (!ready) return;
    if (failed) return reloadAll();
    const token = requestToken;
    const entries = await api.logs(query({ since: lastId, limit: REFRESH_LIMIT }));
    if (token !== requestToken || destroyed) return;
    append(entries || []);
    paintSummary();
  }

  function flush() {
    raf = 0;
    const batch = pending.splice(0).filter(matches);
    if (batch.length) append(batch);
  }

  function applyFilters() {
    filters.bot = botSel.value;
    filters.level = levelSel.value;
    filters.q = search.value.trim();
    paintChip();
    reloadAll();
  }
  const applyDebounced = debounce(applyFilters, SEARCH_DEBOUNCE_MS);
  botSel.addEventListener('change', applyFilters);
  levelSel.addEventListener('change', applyFilters);
  search.addEventListener('input', applyDebounced);
  execChip.addEventListener('click', () => { filters.execution = ''; applyFilters(); });
  term.addEventListener('scroll', () => {
    const atBottom = term.scrollHeight - term.scrollTop - term.clientHeight < BOTTOM_SLACK_PX;
    if (atBottom !== follow) { follow = atBottom; paintFollow(); }
  });
  followBtn.addEventListener('click', () => {
    follow = !follow;
    paintFollow();
    if (follow) scrollDown();
  });
  clearBtn.addEventListener('click', () => {
    showEmpty();
    lineCount = 0;
    entryCount = 0;
    errorCount = 0;
    warnCount = 0;
    lastExec = null;
    paintSummary();
  });
  copyBtn.addEventListener('click', async () => {
    const text = [...term.querySelectorAll('.log-line, .log-group')].map((n) => n.dataset.copy).join('\n');
    try {
      await navigator.clipboard.writeText(text);
      toast('Logs copiados.', 'success');
    } catch {
      toast('Não foi possível copiar. Selecione o texto e use Ctrl+C.', 'error');
    }
  });

  // Assina os eventos já no mount: o que chegar durante a carga inicial fica em `pending`.
  const unsubscribe = subscribe((evt) => {
    if (evt.type !== 'log' || destroyed) return;
    pending.push(evt.data);
    if (ready && !raf) raf = requestAnimationFrame(flush);
  });

  paintFollow();
  paintChip();
  levelSel.value = '';
  await reloadAll();
  ready = true;
  if (pending.length && !raf) raf = requestAnimationFrame(flush);

  return {
    refresh,
    destroy: () => {
      destroyed = true;
      unsubscribe();
      applyDebounced.cancel();
      if (raf) cancelAnimationFrame(raf);
    },
  };
}
