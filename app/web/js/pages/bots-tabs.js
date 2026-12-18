// Página "Bots" com abas como as de um navegador: a primeira ("Bots") é fixa e mostra os cards;
// cada bot aberto ganha uma aba com o painel dele. As sessões vivem em panels.js, então trocar de
// página do app e voltar não perde nada. Rotas: #/bots (lista) e #/bot?id=<bot> (aba do bot).
import { h, icon } from '../dom.js';
import { state } from '../state.js';
import * as panels from '../panels.js';

const MIDDLE_BUTTON = 1;
const LIST_KEY = '__lista';

function tabBar(activeId) {
  const el = h('nav', { class: 'tabbar', role: 'tablist', 'aria-label': 'Abas de bots' });
  const entries = new Map(); // chave -> { el, link, dot, name }

  const closeTab = async (id) => {
    if (await panels.close(id) && id === activeId) location.hash = '#/bots';
  };

  const nameOf = (id) => (state.bots.find((b) => b.id === id) || { name: id }).name;

  function createBotTab(id) {
    const dot = h('span', { class: 'tab-dot', 'aria-hidden': 'true' });
    const name = h('span', { class: 'tab-name' });
    const link = h('a', { class: 'tab-link', role: 'tab', href: `#/bot?id=${encodeURIComponent(id)}`, dataset: { tab: id } }, dot, name);
    const close = h('button', { class: 'icon-btn tab-close', type: 'button', tabindex: '-1', onclick: () => closeTab(id) }, icon('close', 14));
    const tab = h('div', { class: 'tab', role: 'presentation' }, link, close);
    tab.addEventListener('auxclick', (e) => {
      if (e.button !== MIDDLE_BUTTON) return;
      e.preventDefault();
      closeTab(id);
    });
    return { el: tab, link, dot, name, close };
  }

  function createListTab() {
    const link = h('a', { class: 'tab tab-fixed', role: 'tab', href: '#/bots', dataset: { tab: LIST_KEY } }, icon('bots', 14), h('span', { class: 'tab-name', text: 'Bots' }));
    return { el: link, link };
  }

  // Atualiza as abas no lugar (por chave): foco, rolagem manual e cliques em andamento não se perdem.
  function paint() {
    const sessions = panels.list();
    const wanted = [LIST_KEY, ...sessions.map((s) => s.botId)];
    for (const key of [...entries.keys()]) {
      if (wanted.includes(key)) continue;
      entries.get(key).el.remove();
      entries.delete(key);
    }
    wanted.forEach((key, i) => {
      let entry = entries.get(key);
      if (!entry) {
        entry = key === LIST_KEY ? createListTab() : createBotTab(key);
        entries.set(key, entry);
      }
      if (el.children[i] !== entry.el) el.insertBefore(entry.el, el.children[i] || null);
      const active = key === LIST_KEY ? !activeId : key === activeId;
      entry.link.setAttribute('aria-selected', String(active));
      entry.link.tabIndex = active ? 0 : -1;
      if (active) entry.link.setAttribute('aria-current', 'page');
      else entry.link.removeAttribute('aria-current');
      entry.el.classList.toggle('is-active', active);
      if (key === LIST_KEY) return;
      const session = sessions[i - 1];
      const name = nameOf(key);
      entry.name.textContent = name;
      entry.el.title = name;
      entry.dot.className = `tab-dot tone-${panels.tone(session)}`;
      entry.close.setAttribute('aria-label', `Fechar a aba de ${name}`);
    });
  }

  // Setas/Home/End movem o foco entre as abas (o Enter abre); Delete fecha a aba em foco.
  el.addEventListener('keydown', (e) => {
    const links = [...el.querySelectorAll('[role=tab]')];
    const at = links.indexOf(document.activeElement);
    if (at < 0) return;
    const move = { ArrowRight: at + 1, ArrowLeft: at - 1, Home: 0, End: links.length - 1 }[e.key];
    if (move !== undefined) {
      e.preventDefault();
      links[(move + links.length) % links.length].focus();
    } else if (e.key === 'Delete' && links[at].dataset.tab !== LIST_KEY) {
      e.preventDefault();
      closeTab(links[at].dataset.tab);
    }
  });

  paint();
  const active = el.querySelector('.tab.is-active');
  if (active) queueMicrotask(() => active.scrollIntoView({ block: 'nearest', inline: 'nearest' })); // só ao abrir a página
  return { el, paint };
}

export async function mount(host, params) {
  const activeId = params.get('id') || '';
  const bar = tabBar(activeId);
  const content = h('div', { class: 'page tab-content', role: 'tabpanel' });
  host.append(bar.el, content);
  const unwatch = panels.watchList(bar.paint);
  try {
    const mod = await (activeId ? import('./bot-panel.js') : import('./bots.js'));
    const inner = (await mod.mount(content, params)) || {};
    return {
      refresh: inner.refresh,
      onEvent: inner.onEvent,
      destroy: () => {
        unwatch();
        if (inner.destroy) inner.destroy();
      },
    };
  } catch (err) {
    unwatch(); // sem isso o ouvinte da lista ficaria preso a uma tela que nunca existiu
    throw err;
  }
}
