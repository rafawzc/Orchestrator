// Aba de um bot (#/bot?id=...): barra de ações, widgets e menu lateral desenhados a partir do
// esquema `ui` do bot.json. Os dados vêm da sessão em panels.js, que vive fora da tela.
// O DOM do painel de cada bot é guardado e reaproveitado ao trocar de aba ou de página: rascunhos
// (contatos colados, data e arquivo escolhidos), filtros e rolagem continuam como o operador deixou.
import { h, replace } from '../dom.js';
import { state, loadBots } from '../state.js';
import { describeError } from '../panel-fields.js';
import { pageHeader, loadingState, errorState, emptyState, confirmDialog, attempt, toast } from '../ui.js';
import * as panels from '../panels.js';
import { effectiveState } from '../panel-logic.js';
import { createWidget, actionButton, statePill } from '../panel-widgets.js';
import { openResults } from '../panel-results.js';
import { openGuide } from '../panel-guide.js';
import { openBotSettings, configBlocksStart, startRejected } from '../settings-form.js';

const PAINT_DELAY_MS = 120; // junta vários eventos (lotes de ~300 ms) num único repaint
const SCROLL_BOXES = '.panel-table, .terminal';
const sectionByBot = new Map(); // seção escolhida por bot; só em memória
const views = new Map(); // botId -> visão viva (DOM + assinatura do esquema)
let pruneHooked = false;

const wants = (dirty, keys) => dirty.has('*') || keys.some((k) => dirty.has(k));

function info(title, text) {
  return [pageHeader(title), emptyState(title, text)];
}

// Visões de abas fechadas não ficam na memória.
function hookPrune() {
  if (pruneHooked) return;
  pruneHooked = true;
  panels.watchList(() => {
    for (const [id, view] of views) {
      if (!panels.isOpen(id)) {
        view.dispose();
        views.delete(id);
      }
    }
  });
}

function createView(bot) {
  const id = bot.id;
  const ui = bot.ui;
  const actions = new Map(ui.actions.map((a) => [a.id, a]));
  const session = panels.open(id);
  const ctx = { botId: id, actions, getSession: () => panels.get(id) || session, watch: (fn) => panels.watchExisting(id, fn) };

  const headHost = h('div');
  const bodyHost = h('div', { class: 'panel-body' });
  const root = h('div', { class: 'panel-root' }, headHost, bodyHost);

  let built = null; // { toolbar, widgets, banner, limits } enquanto o painel existe
  let timer = 0;
  let attached = false;
  let disposed = false;
  let scrolls = null;
  const pending = new Set();

  const current = () => state.bots.find((b) => b.id === id) || bot; // has_settings pode mudar com a lista
  const reloadBots = () => loadBots().catch(() => {});
  const paintHead = () => {
    const s = ctx.getSession();
    const live = panels.isLive(s);
    const buttons = [];
    if (ui.guide) buttons.push(h('button', { class: 'btn', type: 'button', text: ui.guide.label || 'Como usar', onclick: () => openGuide(bot.name, ui.guide) }));
    if (current().has_settings) buttons.push(h('button', { class: 'btn', type: 'button', text: 'Configurações', onclick: () => openBotSettings(current(), reloadBots) }));
    if (ui.results && s.results.some((r) => r.truncated)) buttons.push(h('span', { class: 'tag tag-estimado', title: 'Algumas linhas passaram do limite e foram descartadas.', text: 'Resultado incompleto: limite atingido' }));
    if (ui.results && s.results.length) buttons.push(h('button', { class: 'btn', type: 'button', text: ui.results.label || 'Ver resultados', onclick: () => openResults(id, ui) }));
    if (live) buttons.push(h('button', { class: 'btn btn-danger-ghost', type: 'button', text: 'Encerrar sessão', onclick: endSession }));
    else buttons.push(h('button', { class: 'btn btn-primary', type: 'button', text: s.panel ? 'Nova sessão' : 'Iniciar sessão', onclick: startSession }));
    replace(headHost, pageHeader(bot.name, null, statePill(effectiveState(s)), ...buttons));
  };

  async function startSession() {
    const fresh = current();
    if (configBlocksStart(fresh, reloadBots)) return;
    try {
      await panels.startSession(id);
    } catch (err) {
      if (!startRejected(fresh, err, reloadBots)) toast(describeError(err), 'error');
    }
  }

  async function endSession() {
    const ok = await confirmDialog({ title: 'Encerrar a sessão?', message: `${bot.name} vai parar. Os dados da tela continuam aqui até você fechar a aba.`, confirmLabel: 'Encerrar', danger: true });
    if (ok) await attempt(() => panels.stopSession(id));
  }

  function buildToolbar() {
    const parts = (ui.toolbar || []).map((aid) => actions.get(aid)).filter(Boolean).map((a) => actionButton(ctx, a));
    return { el: h('div', { class: 'panel-toolbar', role: 'toolbar', 'aria-label': 'Ações do bot' }, parts.map((p) => p.el)), update: (s) => parts.forEach((p) => p.update(s)) };
  }

  function buildLayout(widgets) {
    if (!ui.sections || !ui.sections.length) return h('div', { class: 'panel-widgets' }, ui.widgets.map((d) => widgets.get(d.id).el));
    const chosen = sectionByBot.get(id);
    const active = ui.sections.some((sec) => sec.id === chosen) ? chosen : ui.sections[0].id;
    const pages = new Map(ui.sections.map((sec) => [sec.id, h('div', { class: 'panel-widgets' }, sec.widgets.map((wid) => widgets.get(wid)).filter(Boolean).map((w) => w.el))]));
    const buttons = new Map(ui.sections.map((sec) => [sec.id, h('button', { class: 'side-link', type: 'button', text: sec.label, onclick: () => select(sec.id) })]));
    function select(secId) {
      sectionByBot.set(id, secId);
      pages.forEach((el, key) => { el.hidden = key !== secId; });
      buttons.forEach((el, key) => (key === secId ? el.setAttribute('aria-current', 'true') : el.removeAttribute('aria-current')));
    }
    select(active);
    return h('div', { class: 'panel-sections' }, h('nav', { class: 'panel-side', 'aria-label': 'Seções do bot' }, [...buttons.values()]), h('div', { class: 'panel-pages' }, [...pages.values()]));
  }

  function build() {
    const toolbar = buildToolbar();
    const widgets = new Map(ui.widgets.map((def) => [def.id, createWidget(def, ctx)]));
    const banner = h('div', { class: 'warn-box', role: 'status', hidden: true });
    const limits = h('div', { class: 'panel-limits' });
    replace(bodyHost, toolbar.el, banner, limits, buildLayout(widgets));
    built = { toolbar, widgets, banner, limits };
  }

  function paintBanner(s) {
    const ended = s.session === 'ended';
    built.banner.hidden = !ended;
    built.banner.textContent = ended ? `A sessão terminou${s.endStatus ? ` (${s.endStatus})` : ''}. Os dados continuam aqui até você fechar a aba; use "Nova sessão" para recomeçar.` : '';
  }

  function paint(dirty) {
    const s = ctx.getSession();
    if (!s.loaded) {
      built = null;
      replace(bodyHost, s.loadError ? errorState(s.loadError, () => panels.refresh(id)) : loadingState());
      paintHead();
      return;
    }
    if (!s.panel) {
      built = null;
      paintHead();
      replace(bodyHost, h('div', { class: 'card' }, emptyState('Nenhuma sessão ativa', `Inicie uma sessão para usar ${bot.name} por aqui.`)));
      return;
    }
    const fresh = !built;
    if (fresh) build();
    const all = fresh || dirty.has('*');
    if (all || wants(dirty, ['status', 'session', 'results'])) paintHead();
    if (all || wants(dirty, ['status', 'session'])) {
      built.toolbar.update(s);
      paintBanner(s);
    }
    if (all || dirty.has('limits')) replace(built.limits, s.limits.map((l) => h('p', { class: 'muted small', text: l.message })));
    for (const w of built.widgets.values()) if (all || w.watch.some((k) => dirty.has(k))) w.update(s);
  }

  // Aba em segundo plano: só acumula o que mudou; ao voltar, um repaint completo (sem recriar o DOM).
  const schedule = (dirty) => {
    dirty.forEach((k) => pending.add(k));
    if (timer || !attached) return;
    timer = setTimeout(() => {
      timer = 0;
      const batch = new Set(pending);
      pending.clear();
      paint(batch);
    }, PAINT_DELAY_MS);
  };

  const unwatch = panels.watch(id, schedule);
  paint(new Set(['*']));

  return {
    root,
    sig: JSON.stringify(ui),
    attach() {
      if (disposed) return;
      attached = true;
      pending.clear();
      paint(new Set(['*']));
      if (scrolls) {
        scrolls.boxes.forEach(([el, top]) => { el.scrollTop = top; });
        window.scrollTo(0, scrolls.page);
      }
    },
    detach() {
      if (disposed) return; // a aba já foi fechada: nada a guardar
      attached = false;
      clearTimeout(timer);
      timer = 0;
      scrolls = { page: window.scrollY, boxes: [...root.querySelectorAll(SCROLL_BOXES)].map((el) => [el, el.scrollTop]) };
    },
    dispose() {
      disposed = true;
      attached = false;
      clearTimeout(timer);
      unwatch();
    },
  };
}

export async function mount(host, params) {
  const id = params.get('id');
  if (!state.bots.length) await loadBots().catch(() => {});
  const bot = state.bots.find((b) => b.id === id);
  if (!bot) {
    host.append(...info('Bot não encontrado', 'Volte para a lista de bots e abra o painel de novo.'));
    return {};
  }
  if (!bot.ui) {
    host.append(...info(bot.name, bot.ui_error ? `O painel deste bot tem um erro no bot.json: ${bot.ui_error}` : 'Este bot não tem painel. Ele continua rodando pelos botões do card.'));
    return {};
  }
  document.title = `${bot.name} · Orchestrator`;
  hookPrune();
  let view = views.get(id);
  if (view && view.sig !== JSON.stringify(bot.ui)) { // o bot.json mudou: refaz a tela do zero
    view.dispose();
    view = null;
  }
  if (!view) {
    view = createView(bot);
    views.set(id, view);
  }
  host.appendChild(view.root);
  view.attach();
  return { destroy: () => view.detach() };
}
