// Ponto de entrada: casca do app, roteamento por hash, tema, tempo real e reserva por polling.
import { h, clear, icon } from './dom.js';
import { connect, disconnect, subscribe, onStatus } from './events.js';
import { onUnauthorized } from './api.js';
import { state, on, loadBots, loadAlerts, loadSystem, pushAlert, unreadAlerts, getPref, setPref } from './state.js';
import { refreshRelTimes, toast, errorState } from './ui.js';
import { notifyAlert } from './notify.js';

const ROUTES = [
  { path: 'painel', label: 'Painel', icon: 'painel', load: () => import('./pages/dashboard.js') },
  { path: 'bots', label: 'Bots', icon: 'bots', load: () => import('./pages/bots.js') },
  { path: 'logs', label: 'Logs', icon: 'logs', load: () => import('./pages/logs.js') },
  { path: 'historico', label: 'Histórico', icon: 'historico', load: () => import('./pages/history.js') },
  { path: 'cadeias', label: 'Cadeias', icon: 'cadeias', load: () => import('./pages/chains.js') },
  { path: 'pastas', label: 'Pastas', icon: 'pastas', load: () => import('./pages/folders.js') },
  { path: 'alertas', label: 'Alertas', icon: 'alertas', load: () => import('./pages/alerts.js') },
  { path: 'sistema', label: 'Sistema', icon: 'sistema', load: () => import('./pages/system.js') },
];
const POLL_MS = 30000;
const CLOCK_MS = 20000;

let current = null; // { route, page, token }
let navToken = 0;
const navLinks = new Map();
let alertBadge = null;
let main = null; // <main>: banner global + área da tela atual
let view = null; // conteúdo da tela atual (limpo a cada navegação)
let banner = null;
let timers = [];
let ended = false; // tela de encerramento/sessão inválida ativa: nada mais roda

function parseHash() {
  const raw = location.hash.replace(/^#\/?/, '');
  const [path, query = ''] = raw.split('?');
  const route = ROUTES.find((r) => r.path === path) || ROUTES[0];
  return { route, params: new URLSearchParams(query) };
}

function applyTheme() {
  const pref = getPref('theme');
  if (pref === 'light' || pref === 'dark') document.documentElement.dataset.theme = pref;
  else delete document.documentElement.dataset.theme;
}

function effectiveTheme() {
  return document.documentElement.dataset.theme || (matchMedia('(prefers-color-scheme: light)').matches ? 'light' : 'dark');
}

function buildSidebar() {
  const nav = h('nav', { class: 'nav', 'aria-label': 'Principal' });
  for (const route of ROUTES) {
    const link = h('a', { class: 'nav-link', href: `#/${route.path}` }, icon(route.icon), h('span', { text: route.label }));
    if (route.path === 'alertas') {
      alertBadge = h('span', { class: 'badge', hidden: true });
      link.appendChild(alertBadge);
    }
    navLinks.set(route.path, link);
    nav.appendChild(link);
  }
  const statusText = h('span', { text: 'Conectando…' });
  const statusDot = h('span', { class: 'dot', 'aria-hidden': 'true' });
  const status = h('div', { class: 'conn', role: 'status' }, statusDot, statusText);
  onStatus((ok) => {
    status.classList.toggle('conn-ok', ok);
    statusText.textContent = ok ? 'Tempo real ativo' : 'Reconectando…';
  });
  const themeBtn = h('button', { class: 'btn btn-ghost', type: 'button' });
  const paintTheme = () => {
    const light = effectiveTheme() === 'light';
    clear(themeBtn);
    themeBtn.append(icon(light ? 'moon' : 'sun', 16), light ? 'Tema escuro' : 'Tema claro');
  };
  themeBtn.addEventListener('click', () => {
    setPref('theme', effectiveTheme() === 'light' ? 'dark' : 'light');
    applyTheme();
    paintTheme();
  });
  paintTheme();
  return h('aside', { class: 'sidebar' },
    h('div', { class: 'brand' }, h('img', { src: '/favicon.svg', alt: '', width: 28, height: 28 }), h('span', { text: 'Orchestrator' })),
    nav, h('div', { class: 'sidebar-foot' }, status, themeBtn));
}

function paintBanner() {
  const err = state.system && state.system.persist_error;
  banner.hidden = !err;
  banner.textContent = err ? `Atenção: não foi possível gravar os dados no disco (${err}). O histórico pode se perder ao fechar.` : '';
}

function paintAlertBadge() {
  const n = unreadAlerts();
  alertBadge.hidden = n === 0;
  alertBadge.textContent = n > 99 ? '99+' : String(n);
  alertBadge.setAttribute('aria-label', `${n} alertas não vistos`);
}

async function navigate() {
  if (ended) return;
  const { route, params } = parseHash();
  const token = ++navToken;
  if (current && current.page && current.page.destroy) current.page.destroy();
  current = null;
  navLinks.forEach((link, path) => (path === route.path ? link.setAttribute('aria-current', 'page') : link.removeAttribute('aria-current')));
  document.title = `${route.label} · Orchestrator`;
  clear(view);
  try {
    const mod = await route.load();
    if (token !== navToken) return;
    const host = h('div', { class: 'page' });
    view.appendChild(host);
    const page = (await mod.mount(host, params)) || {};
    if (token !== navToken || ended) {
      // Navegou (ou encerrou) durante o mount: libera listeners/timers da tela antiga.
      if (page.destroy) page.destroy();
      return;
    }
    current = { route, page };
    const title = host.querySelector('#page-title');
    if (title) title.focus({ preventScroll: true });
  } catch (err) {
    if (token === navToken && !ended) view.appendChild(errorState(err, navigate));
  }
}

function poll() {
  if (ended || document.hidden) return;
  loadSystem().catch(() => {});
  if (!current || !current.page.refresh) return;
  Promise.resolve(current.page.refresh()).catch((err) => console.warn('Atualização falhou', err));
}

// Tela final (encerramento ou sessão inválida): derruba SSE, timers e a tela atual.
function showEndScreen(title, text) {
  ended = true;
  disconnect();
  navToken++;
  timers.forEach(clearInterval);
  timers = [];
  window.removeEventListener('hashchange', navigate);
  if (current && current.page && current.page.destroy) current.page.destroy();
  current = null;
  document.title = title;
  const app = document.getElementById('app');
  app.className = '';
  clear(app);
  app.appendChild(h('main', { class: 'goodbye' },
    h('img', { src: '/favicon.svg', alt: '', width: 56, height: 56 }),
    h('h1', { text: title }),
    h('p', { class: 'muted', text: text })));
}

const showShutdownScreen = () => showEndScreen('Orquestrador encerrado', 'Os bots foram parados e o servidor local foi desligado. Você já pode fechar esta janela.');
const showSessionInvalid = () => showEndScreen('Sessão inválida', 'Sessão inválida: feche esta janela e abra de novo pelo orchestrator.exe.');

async function start() {
  applyTheme();
  const app = document.getElementById('app');
  banner = h('div', { class: 'banner', role: 'alert', hidden: true });
  view = h('div');
  main = h('main', { id: 'main', class: 'main', tabindex: '-1' }, banner, view);
  document.getElementById('skip-link').addEventListener('click', (e) => {
    e.preventDefault();
    main.focus();
  });
  onUnauthorized(showSessionInvalid);
  app.className = 'shell';
  app.append(buildSidebar(), main);

  on('alerts', paintAlertBadge);
  on('system', paintBanner);
  on('shutdown', showShutdownScreen);
  window.addEventListener('hashchange', navigate);
  subscribe((evt) => {
    if (evt.type === 'alert') {
      pushAlert(evt.data);
      // O toast não repete o nome do bot: ele já aparece no título do alerta.
      toast(evt.data.title, 'warn');
      notifyAlert(evt.data);
    }
    if (current && current.page.onEvent) current.page.onEvent(evt);
  });
  // Após reconexão do SSE eventos podem ter sido perdidos: recarrega o estado global e a tela.
  let wasDown = false;
  onStatus((ok) => {
    if (ended) return;
    if (!ok) {
      wasDown = true;
      return;
    }
    if (!wasDown) return;
    wasDown = false;
    loadAlerts().catch(() => {});
    loadBots().catch(() => {});
    poll();
  });
  timers.push(setInterval(poll, POLL_MS), setInterval(() => refreshRelTimes(), CLOCK_MS));
  document.addEventListener('visibilitychange', () => {
    if (!document.hidden && !ended) {
      refreshRelTimes();
      poll();
    }
  });

  loadBots().catch(() => {});
  loadAlerts().catch(() => {});
  loadSystem().catch(() => {});
  connect();
  await navigate();
}

start();
