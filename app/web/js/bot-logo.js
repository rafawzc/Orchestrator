// Endereço do logo do bot (bot.json "logo"), servido pelo host virtual que o app mapeia para assets\logos.
// O servidor já valida o nome; aqui a regra se repete para nunca montar caminho a partir de outro texto.
const LOGO_HOST = 'https://orchestrator.logos/';
const LOGO_NAME = /^[A-Za-z0-9][A-Za-z0-9 _.-]{0,63}\.(png|jpe?g|svg|webp|gif)$/i;

/** @param {unknown} logo @returns {string} endereço do logo ou '' */
export function botLogoUrl(logo) {
  if (typeof logo !== 'string' || !LOGO_NAME.test(logo) || logo.includes('..')) return '';
  return LOGO_HOST + encodeURIComponent(logo);
}
