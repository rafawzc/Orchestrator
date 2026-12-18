// Página "Bots" com abas como as de um navegador: a primeira ("Bots") é fixa e mostra os cards;
// cada bot aberto ganha uma aba com o painel dele. As sessões vivem em panels.js, então trocar de
// página do app e voltar não perde nada. Rotas: #/bots (lista) e #/bot?id=<bot> (aba do bot).
import { h, replace, icon } from '../dom.js';
import { state } from '../state.js';
import * as panels from '../panels.js';

const MIDDLE_BUTTON = 1;

function tabBar(activeId) {
  const el = h('nav', { class: 'tabbar', 'aria-label': 'Abas de bots' });

  const closeTab = async (id) => {
    if (await panels.close(id) && id === activeId) location.hash = '#/bots';
  };

  const botTab = (s) => {
    const name = (state.bots.find((b) => b.id === s.botId) || { name: s.botId }).name;
    const tab = h('div', { class: `tab${s.botId === activeId ? ' is-active' : ''}`, title: name },
      h('a', { class: 'tab-link', href: `#/bot?id=${encodeURIComponent(s.botId)}`, 'aria-current': s.botId === activeId ? 'page' : null },
        h('span', { class: `tab-dot tone-${panels.tone(s)}`, 'aria-hidden': 'true' }), h('span', { class: 'tab-name', text: name })),
      h('button', { class: 'icon-btn tab-close', type: 'button', 'aria-label': `Fechar a aba de ${name}`, onclick: () => closeTab(s.botId) }, icon('close', 14)));
    tab.addEventListener('auxclick', (e) => {
      if (e.button !== MIDDLE_BUTTON) return;
      e.preventDefault();
      closeTab(s.botId);
    });
    return tab;
  };

  const paint = () => {
    replace(el,
      h('a', { class: `tab tab-fixed${activeId ? '' : ' is-active'}`, href: '#/bots', 'aria-current': activeId ? null : 'page' }, icon('bots', 14), h('span', { class: 'tab-name', text: 'Bots' })),
      panels.list().map(botTab));
    const active = el.querySelector('.tab.is-active');
    if (active) active.scrollIntoView({ block: 'nearest', inline: 'nearest' });
  };
  paint();
  return { el, paint };
}

export async function mount(host, params) {
  const activeId = params.get('id') || '';
  const bar = tabBar(activeId);
  const content = h('div', { class: 'page tab-content' });
  host.append(bar.el, content);
  const unwatch = panels.watchList(bar.paint);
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
}
