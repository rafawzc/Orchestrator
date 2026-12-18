// Bots: status, itens ao vivo, controles e painel de ganho (minutos por execução/por item, timeout).
import { h, replace, debounce } from '../dom.js';
import { api } from '../api.js';
import { state, setBots } from '../state.js';
import * as panels from '../panels.js';
import { fmtInt, fmtPct, fmtMinutes } from '../format.js';
import { pageHeader, loadingState, errorState, emptyState, statusPill, gainBadge, timeEl, attempt, field, toast } from '../ui.js';
import { describeError } from '../panel-fields.js';
import { openSettings } from '../settings-form.js';

const MAX_TIMEOUT_S = 604800; // 7 dias; 0 = sem limite
const RELOAD_DEBOUNCE_MS = 800;
const STATUS_INVALID = 422;

function metric(label, ...value) {
  return h('div', { class: 'metric' }, h('dt', { text: label }), h('dd', null, ...value));
}

function numberInput(value, { step = '0.1', min = '0', max } = {}) {
  return h('input', { class: 'input', type: 'number', inputmode: 'decimal', step, min, max, value: String(value ?? 0) });
}

function gainPanel(bot, onSaved) {
  const perRun = numberInput(bot.minutes_saved);
  const perItem = numberInput(bot.minutes_per_item);
  const timeout = numberInput(bot.timeout_seconds, { step: '1', min: '0', max: String(MAX_TIMEOUT_S) });
  const save = h('button', { class: 'btn btn-primary', type: 'submit', text: 'Salvar ganho' });
  const form = h('form', { class: 'gain-form', novalidate: true },
    h('p', { class: 'muted small', text: 'Ganho medido = itens informados pelo bot × minutos por item. Sem itens informados, o ganho é estimado: os minutos por execução, contados só quando ela termina com sucesso.' }),
    h('div', { class: 'grid-3' },
      field('Minutos por execução (estimado)', perRun),
      field('Minutos por item (medido)', perItem),
      field('Timeout (segundos)', timeout, '0 = sem limite; máximo 604800 (7 dias).')),
    h('div', { class: 'actions' }, save));
  form.addEventListener('submit', async (e) => {
    e.preventDefault();
    const payload = { minutes_saved: Number(perRun.value), minutes_per_item: Number(perItem.value), timeout_seconds: Math.round(Number(timeout.value)) };
    if (Object.values(payload).some((n) => !Number.isFinite(n) || n < 0)) {
      await attempt(async () => { throw new Error('Use apenas números maiores ou iguais a zero.'); });
      return;
    }
    if (payload.timeout_seconds > MAX_TIMEOUT_S) {
      await attempt(async () => { throw new Error('O timeout máximo é 604800 segundos (7 dias). Use 0 para não limitar.'); });
      return;
    }
    save.disabled = true;
    const updated = await attempt(() => api.saveBotSettings(bot.id, payload), `Ganho de ${bot.name} salvo.`);
    save.disabled = false;
    if (updated) onSaved(updated);
  });
  return form;
}

function botCard(initial, reload) {
  let bot = initial;
  const statusHost = h('div', { class: 'card-status' });
  const liveHost = h('div', { class: 'bot-live' });
  let card = null;
  const metrics = h('dl', { class: 'metrics' });
  const btnStart = h('button', { class: 'btn btn-primary', type: 'button', text: 'Iniciar' });
  const btnStop = h('button', { class: 'btn', type: 'button', text: 'Parar' });
  const btnRestart = h('button', { class: 'btn', type: 'button', text: 'Reiniciar' });
  const btnGain = h('button', { class: 'btn btn-ghost', type: 'button', 'aria-expanded': 'false', text: 'Ganho' });
  const btnSettings = h('button', { class: 'btn', type: 'button', text: 'Configurações', hidden: true });
  const pendingHint = h('p', { class: 'tag tag-estimado card-pending', role: 'status', text: 'Configuração pendente', hidden: true });
  const panelHost = h('div', { hidden: true });
  let panelBuilt = false;

  const openConfig = (missing) => openSettings(bot, { missing, onSaved: () => reload() });
  btnSettings.addEventListener('click', () => openConfig([]));
  // Configuração obrigatória pendente: abre o formulário em vez de iniciar. Devolve true se abriu.
  const configBlocksStart = () => {
    const missing = bot.config_missing || [];
    if (!bot.has_settings || !missing.length) return false;
    toast('Preencha as configurações obrigatórias antes de iniciar.', 'error');
    openConfig(missing);
    return true;
  };
  // 422 do host no start (esquema mudou ou a lista estava velha): mostra o formulário.
  const startRejected = (err) => {
    if (!bot.has_settings || !err || err.status !== STATUS_INVALID) return false;
    toast(describeError(err), 'error');
    openConfig((err.details || []).map((d) => d.field).filter(Boolean));
    return true;
  };

  const act = (action, msg) => async () => {
    if (action === 'start' && configBlocksStart()) return;
    [btnStart, btnStop, btnRestart].forEach((b) => (b.disabled = true));
    try {
      await api.botAction(bot.id, action);
      toast(msg, 'success');
    } catch (err) {
      if (!(action === 'start' && startRejected(err))) toast(err.message || 'Algo deu errado.', 'error');
    }
    await reload();
  };
  // Bot com painel: iniciar abre (ou foca) a aba dele e a sessão nasce lá dentro.
  // Se o início falha (ex.: 422 de configuração obrigatória), mostra o motivo e não deixa aba vazia.
  const startWithPanel = async () => {
    if (configBlocksStart()) return;
    [btnStart, btnStop, btnRestart].forEach((b) => (b.disabled = true));
    const wasOpen = panels.isOpen(bot.id);
    panels.open(bot.id);
    try {
      await panels.startSession(bot.id);
      toast(`${bot.name} iniciado.`, 'success');
      location.hash = `#/bot?id=${encodeURIComponent(bot.id)}`;
    } catch (err) {
      if (!startRejected(err)) toast(describeError(err), 'error');
      if (!wasOpen && !panels.hasPanel(bot.id)) await panels.close(bot.id);
    } finally {
      update(bot);
      await reload();
    }
  };
  btnStart.addEventListener('click', bot.ui ? startWithPanel : act('start', `${bot.name} iniciado.`));
  btnStop.addEventListener('click', act('stop', `${bot.name} parado.`));
  btnRestart.addEventListener('click', act('restart', `${bot.name} reiniciado.`));
  btnGain.addEventListener('click', () => {
    if (!panelBuilt) {
      panelHost.appendChild(gainPanel(bot, (u) => { bot = u; update(u); }));
      panelBuilt = true;
    }
    const open = panelHost.hidden;
    panelHost.hidden = !open;
    btnGain.setAttribute('aria-expanded', String(open));
  });

  function update(next) {
    bot = next;
    const last = bot.last;
    replace(statusHost, bot.running ? statusPill('running') : last ? statusPill(last.status) : h('span', { class: 'pill pill-muted' }, h('span', { class: 'dot', 'aria-hidden': 'true' }), 'Parado'));
    const week = bot.week || { runs: 0, success_rate: 0 };
    if (card) card.classList.toggle('is-running', bot.running);
    replace(liveHost, bot.running && bot.current
      ? [h('span', { class: 'live-count', text: fmtInt(bot.current.items) }), h('span', { class: 'live-caption' }, h('strong', { text: 'itens processados' }), h('span', { class: 'muted small' }, 'em execução desde ', timeEl(bot.current.started_at)))]
      : [h('span', { class: 'live-count is-idle', text: '—' }), h('span', { class: 'live-caption' }, h('strong', { text: 'Ocioso' }), h('span', { class: 'muted small' }, 'última execução ', last ? timeEl(last.started_at) : 'nunca'))]);
    replace(metrics,
      metric('Último sinal', bot.last_beat ? timeEl(bot.last_beat) : '—'),
      metric('Sucesso 7 dias', week.runs > 0 ? `${fmtPct(week.success_rate)} (${fmtInt(week.runs)})` : '—'),
      metric('Ganho 7 dias', fmtMinutes(week.minutes), ' ', gainBadge(week.gain_mode || bot.gain_mode)));
    btnStart.disabled = bot.running;
    btnStop.disabled = !bot.running;
    btnRestart.disabled = false;
    btnSettings.hidden = !bot.has_settings;
    pendingHint.hidden = !(bot.has_settings && (bot.config_missing || []).length);
  }
  update(bot);

  card = h('article', { class: 'card bot-card', dataset: { bot: bot.id } },
    h('header', { class: 'bot-head' },
      h('div', null, h('h2', { text: bot.name }), h('p', { class: 'muted small', text: [bot.version ? `v${bot.version}` : '', bot.type].filter(Boolean).join(' · ') })),
      statusHost),
    bot.description ? h('p', { class: 'muted bot-desc', text: bot.description }) : null,
    liveHost,
    pendingHint,
    metrics,
    h('div', { class: 'actions' }, btnStart, btnStop, btnRestart,
      bot.ui ? h('a', { class: 'btn', href: `#/bot?id=${encodeURIComponent(bot.id)}`, text: 'Abrir painel' }) : null, btnSettings, btnGain,
      h('a', { class: 'btn btn-ghost', href: `#/logs?bot=${encodeURIComponent(bot.id)}`, text: 'Logs' })),
    panelHost);
  card.classList.toggle('is-running', bot.running);
  return { el: card, id: bot.id, update };
}

export async function mount(host) {
  const grid = h('div', { class: 'cards' });
  const body = h('div');
  const refreshBtn = h('button', { class: 'btn', type: 'button', text: 'Recarregar bots' });
  host.append(pageHeader('Bots', 'Controle, acompanhe e ajuste o ganho de cada bot', refreshBtn), body);
  let cards = new Map();

  function render(bots) {
    setBots(bots);
    const sameSet = bots.length === cards.size && bots.every((b) => cards.has(b.id));
    if (sameSet && grid.isConnected) {
      bots.forEach((b) => cards.get(b.id).update(b));
      return;
    }
    cards = new Map(bots.map((b) => [b.id, botCard(b, reload)]));
    replace(grid, [...cards.values()].map((c) => c.el));
    replace(body, bots.length === 0 ? emptyState('Nenhum bot encontrado', 'Coloque a pasta do bot em bots/ e clique em Recarregar bots.') : grid);
  }

  async function reload() {
    try {
      render((await api.bots()) || []);
    } catch (err) {
      if (!cards.size) replace(body, errorState(err, reload));
    }
  }

  refreshBtn.addEventListener('click', async () => {
    refreshBtn.disabled = true;
    const bots = await attempt(() => api.refreshBots(), 'Bots recarregados.');
    refreshBtn.disabled = false;
    if (bots) {
      cards = new Map();
      render(bots);
    }
  });

  body.appendChild(loadingState());
  await reload();
  const reloadSoon = debounce(reload, RELOAD_DEBOUNCE_MS);
  return {
    refresh: reload,
    destroy: () => reloadSoon.cancel(),
    onEvent: (evt) => {
      if (evt.type === 'execution') reloadSoon();
      if (evt.type === 'progress') {
        const bot = state.bots.find((b) => b.id === evt.data.bot_id);
        const card = cards.get(evt.data.bot_id);
        if (bot && bot.current && card) {
          bot.current = { ...bot.current, items: evt.data.items, items_failed: evt.data.items_failed };
          card.update(bot);
        }
      }
    },
  };
}
