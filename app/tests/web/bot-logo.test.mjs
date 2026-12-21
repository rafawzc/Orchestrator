// Testes do endereço do logo do bot (sem DOM). Rodar com: node --test app/tests/web
import test from 'node:test';
import assert from 'node:assert/strict';
import { botLogoUrl } from '../../web/js/bot-logo.js';

test('nome de arquivo de imagem vira endereço do host de logos', () => {
  assert.equal(botLogoUrl('whatsapp-logo.png'), 'https://orchestrator.logos/whatsapp-logo.png');
  assert.equal(botLogoUrl('Pix 1.SVG'), 'https://orchestrator.logos/Pix%201.SVG');
});

test('sem logo ou com caminho/extensão estranha devolve vazio', () => {
  for (const v of [null, undefined, '', 5, '../x.png', 'a/b.png', 'a\\b.png', 'logo.exe', '.png', 'x.png?y']) {
    assert.equal(botLogoUrl(v), '', String(v));
  }
});
