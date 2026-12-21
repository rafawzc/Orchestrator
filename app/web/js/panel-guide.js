// "Como usar": manual do bot (bot.json ui.guide) num modal. Só texto, validado no host
// (panel_schema.ahk); aqui entra sempre por textContent, nunca como HTML.
import { h } from './dom.js';
import { openModal } from './ui.js';

export function guideContent(guide) {
  return h('div', { class: 'stack guide' },
    guide.intro ? h('p', { class: 'guide-intro', text: guide.intro }) : null,
    (guide.sections || []).map((sec) => h('section', { class: 'guide-section' },
      h('h3', { text: sec.title }),
      h('ol', { class: 'guide-steps' }, (sec.steps || []).map((step) => h('li', { text: step }))))));
}

export function openGuide(botName, guide) {
  return openModal({ title: `${guide.label || 'Como usar'} · ${botName}`, content: guideContent(guide), wide: true });
}
