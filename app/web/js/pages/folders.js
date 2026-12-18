// Pastas: inbox/outbox/done/error de cada bot, envio de arquivo e reprocessamento.
import { h, replace } from '../dom.js';
import { api, MAX_UPLOAD_BYTES } from '../api.js';
import { state, setBots } from '../state.js';
import { fmtInt, fmtBytes, fmtDateTime } from '../format.js';
import { pageHeader, loadingState, errorState, emptyState, attempt, toast, field } from '../ui.js';

const FOLDERS = {
  inbox: ['Entrada', 'Arquivos que o bot vai processar'],
  outbox: ['Saída', 'Arquivos gerados pelo bot'],
  done: ['Concluídos', 'Já processados com sucesso'],
  error: ['Erro', 'Falharam no processamento'],
};
const ORDER = ['inbox', 'outbox', 'done', 'error'];

export async function mount(host, params) {
  if (!state.bots.length) {
    try { setBots(await api.bots()); } catch { /* tratado abaixo */ }
  }
  const wanted = params.get('bot');
  const botSel = h('select', { class: 'input', 'aria-label': 'Escolher bot' },
    state.bots.map((b) => h('option', { value: b.id, text: b.name, selected: b.id === wanted })));
  const body = h('div');
  const fileInput = h('input', { class: 'input', type: 'file' });
  const sendBtn = h('button', { class: 'btn btn-primary', type: 'submit', text: 'Enviar para a entrada' });
  const form = h('form', { class: 'upload card' }, field('Enviar arquivo para a entrada do bot', fileInput, 'Tamanho máximo: 10 MB.'), sendBtn);
  host.append(pageHeader('Pastas', 'Arquivos que entram e saem de cada bot', botSel), form, body);

  async function load() {
    const bot = botSel.value;
    if (!bot) {
      replace(body, emptyState('Nenhum bot disponível'));
      form.hidden = true;
      return;
    }
    form.hidden = false;
    if (!body.hasChildNodes()) body.appendChild(loadingState());
    try {
      const summaries = (await api.handoff(bot)) || [];
      replace(body, h('div', { class: 'grid-2' }, ORDER.map((name) => folderCard(bot, name, summaries.find((s) => s.folder === name)))));
    } catch (err) {
      replace(body, errorState(err, load));
    }
  }

  function folderCard(bot, name, summary) {
    const files = summary ? summary.files || [] : [];
    const [label, hint] = FOLDERS[name];
    const list = files.length === 0
      ? emptyState('Pasta vazia')
      : h('div', { class: 'table-wrap' }, h('table', { class: 'table compact' },
        h('caption', { class: 'sr-only', text: `Arquivos em ${label}` }),
        h('thead', null, h('tr', null, h('th', { scope: 'col', text: 'Nome' }), h('th', { scope: 'col', class: 'num', text: 'Tamanho' }), h('th', { scope: 'col', text: 'Data' }), name === 'error' ? h('th', { scope: 'col', text: 'Ação' }) : null)),
        h('tbody', null, files.map((f) => h('tr', null,
          h('th', { scope: 'row', class: 'break', text: f.display || f.name }),
          h('td', { class: 'num', text: fmtBytes(f.size) }),
          h('td', { text: fmtDateTime(f.mod_time) }),
          name === 'error' ? h('td', null, reprocessBtn(bot, f.name, f.display)) : null)))));
    const count = summary ? summary.count : 0;
    return h('section', { class: name === 'error' ? 'card folder-card is-error' : 'card folder-card' },
      h('h2', null, label, ' ', h('span', { class: 'count', text: fmtInt(count) })),
      h('p', { class: 'muted small', text: hint }),
      list,
      count > files.length ? h('p', { class: 'muted small', text: `Mostrando ${fmtInt(files.length)} de ${fmtInt(count)} arquivos.` }) : null);
  }

  function reprocessBtn(bot, name, display) {
    const btn = h('button', { class: 'btn', type: 'button', text: 'Reprocessar', 'aria-label': `Reprocessar ${display || name}` });
    btn.addEventListener('click', async () => {
      btn.disabled = true;
      const ok = await attempt(() => api.moveFile(bot, 'error', 'inbox', name), 'Arquivo movido para a entrada.');
      if (ok) await load();
      else btn.disabled = false;
    });
    return btn;
  }

  form.addEventListener('submit', async (e) => {
    e.preventDefault();
    const file = fileInput.files[0];
    if (!file) return toast('Escolha um arquivo primeiro.', 'error');
    if (file.size > MAX_UPLOAD_BYTES) return toast('O arquivo passa do limite de 10 MB.', 'error');
    sendBtn.disabled = true;
    const ok = await attempt(() => api.upload(botSel.value, file), 'Arquivo enviado para a entrada.');
    sendBtn.disabled = false;
    if (ok) {
      fileInput.value = '';
      await load();
    }
  });
  botSel.addEventListener('change', load);
  await load();
  return {
    refresh: load,
    onEvent: (evt) => { if (evt.type === 'execution' && evt.data.bot_id === botSel.value && evt.data.status !== 'running') load(); },
  };
}
