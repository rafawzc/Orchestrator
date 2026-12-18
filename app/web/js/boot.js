// Porta de entrada. Decide, antes de qualquer outra coisa, se há ponte para o host AHK:
//  - dentro do app: chrome.webview existe e o app real carrega (o mock nunca é importado);
//  - fora do app: o mock só entra com ?mock=1 ou localStorage.orchMock (modo de desenvolvimento);
//  - fora do app, sem mock: tela explicando como abrir.
import { h } from './dom.js';
import { getWebview } from './api.js';

function mockRequested() {
  if (new URLSearchParams(location.search).get('mock') === '1') return true;
  try {
    return Boolean(localStorage.getItem('orchMock'));
  } catch {
    return false;
  }
}

function showOutsideApp() {
  const app = document.getElementById('app');
  document.title = 'Abra pelo atalho · Orchestrator';
  app.className = '';
  app.appendChild(h('main', { class: 'outside' },
    h('img', { src: '/favicon.svg', alt: '', width: 64, height: 64 }),
    h('h1', { text: 'Abra pelo atalho "Abrir Orchestrator"' }),
    h('p', { class: 'muted', text: 'Esta página só funciona dentro da janela do Orchestrator. Feche esta aba e use o atalho "Abrir Orchestrator" na pasta do programa.' })));
}

async function boot() {
  if (!getWebview() && mockRequested()) await import('./mock-bridge.js');
  if (!getWebview()) {
    showOutsideApp();
    return;
  }
  await import('./main.js');
}

boot();
