// Editor de mensagens (widget message_editor): modelos (criar/editar/duplicar/excluir/usar),
// editor de texto, variáveis que entram na posição do cursor e prévia calculada pelo bot.
// Usa as ações geradas <w>.save, <w>.delete, <w>.select e <w>.preview (docs/BOT-PANEL.md, seção 6).
import { h, replace, debounce } from './dom.js';
import { api } from './api.js';
import { toast, confirmDialog, openModal, field } from './ui.js';
import { describeError } from './panel-fields.js';
import { valueOf } from './panel-logic.js';

const PREVIEW_DEBOUNCE_MS = 500;
const NAME_MAX = 60;
const NEW_NAME = 'Novo modelo';

const sameName = (a, b) => a.trim().toLowerCase() === b.trim().toLowerCase();

export function openMessageEditor(ctx, def) {
  const maxLength = def.max_length || 5000;
  const valueNow = () => ({ presets: [], variables: [], ...(valueOf(ctx.getSession(), def.id) || {}) });
  let editingId = null; // null = modelo novo (ainda não salvo)
  let previewToken = 0;
  let busy = false;

  const nameInput = h('input', { class: 'input', type: 'text', maxlength: NAME_MAX, value: NEW_NAME, autocomplete: 'off' });
  const textArea = h('textarea', { class: 'input editor-text', rows: 9, maxlength: maxLength, spellcheck: 'false', 'aria-label': 'Texto da mensagem' });
  const counter = h('span', { class: 'count', text: `0/${maxLength}` });
  const list = h('ul', { class: 'preset-list' });
  const chips = h('div', { class: 'chips' });
  const hint = h('p', { class: 'hint' });
  const preview = h('div', { class: 'preview', 'aria-live': 'polite' });
  const buttons = {
    save: h('button', { class: 'btn btn-primary', type: 'button', text: 'Salvar modelo' }),
    use: h('button', { class: 'btn', type: 'button', text: 'Usar este modelo' }),
    dup: h('button', { class: 'btn', type: 'button', text: 'Duplicar' }),
    del: h('button', { class: 'btn btn-danger-ghost', type: 'button', text: 'Excluir' }),
    add: h('button', { class: 'btn', type: 'button', text: 'Novo modelo' }),
  };

  function paintButtons() {
    const saved = editingId !== null;
    buttons.save.disabled = busy;
    buttons.use.disabled = busy || !saved;
    buttons.dup.disabled = busy || !saved;
    buttons.del.disabled = busy || !saved;
    buttons.add.disabled = busy;
  }

  const command = async (suffix, args) => {
    try {
      return (await api.command(ctx.botId, `${def.id}.${suffix}`, args)) || {};
    } catch (err) {
      toast(describeError(err), 'error');
      return null;
    }
  };

  // Trava os botões desde o clique (inclusive durante a confirmação), para não abrir dois diálogos.
  const guarded = (fn) => async (...args) => {
    if (busy) return;
    busy = true;
    paintButtons();
    try {
      await fn(...args);
    } finally {
      busy = false;
      paintButtons();
    }
  };

  const confirmDiscard = () => confirmDialog({ title: 'Descartar alterações?', message: 'O modelo aberto tem alterações que ainda não foram salvas.', confirmLabel: 'Descartar' });

  function isDirty() {
    const current = valueNow().presets.find((p) => p.id === editingId);
    if (!current) return textArea.value.trim() !== '';
    return current.name !== nameInput.value || current.text !== textArea.value;
  }

  function paintList() {
    const { presets = [] } = valueNow();
    replace(list, presets.length
      ? presets.map((p) => h('li', null, h('button', {
        class: `preset-item${p.id === editingId ? ' is-active' : ''}`, type: 'button', 'aria-current': p.id === editingId ? 'true' : null,
        onclick: () => selectPreset(p),
      }, h('span', { text: p.name }), p.selected ? h('span', { class: 'tag tag-medido', text: 'em uso' }) : null)))
      : h('li', { class: 'muted small', text: 'Nenhum modelo salvo.' }));
  }

  function paintChips() {
    const { variables = [], syntax_hint: syntax } = valueNow();
    replace(chips, variables.map((v) => h('button', {
      class: 'chip', type: 'button', title: v.description || v.placeholder, text: v.placeholder, onclick: () => insertAtCursor(v.placeholder),
    })));
    hint.textContent = [def.hint, syntax].filter(Boolean).join(' ');
    hint.hidden = !hint.textContent;
  }

  async function requestPreview() {
    const token = ++previewToken;
    const text = textArea.value;
    if (!text.trim()) {
      replace(preview, h('span', { class: 'muted', text: 'Escreva a mensagem para ver a prévia.' }));
      return;
    }
    try {
      const res = await api.command(ctx.botId, `${def.id}.preview`, { text });
      if (token !== previewToken) return;
      const data = (res && res.data) || {};
      replace(preview, data.error ? h('span', { class: 'error-text', text: data.error }) : h('pre', { class: 'preview-text', text: data.text || '' }));
    } catch (err) {
      if (token !== previewToken) return;
      const off = err.status === 409;
      replace(preview, h('span', { class: off ? 'muted' : 'error-text', text: off ? 'A prévia aparece quando a sessão do bot está ativa.' : describeError(err) }));
    }
  }
  const previewSoon = debounce(requestPreview, PREVIEW_DEBOUNCE_MS);

  function onTextChanged() {
    counter.textContent = `${textArea.value.length}/${maxLength}`;
    previewSoon();
  }

  function load(preset) {
    editingId = preset ? preset.id : null;
    nameInput.value = preset ? preset.name : NEW_NAME;
    textArea.value = preset ? preset.text : '';
    paintList();
    paintButtons();
    onTextChanged();
  }

  const selectPreset = guarded(async (preset) => {
    if (preset.id === editingId) return;
    if (isDirty() && !(await confirmDiscard())) return;
    load(preset);
  });

  function insertAtCursor(text) {
    const start = textArea.selectionStart ?? textArea.value.length;
    const end = textArea.selectionEnd ?? start;
    const next = textArea.value.slice(0, start) + text + textArea.value.slice(end);
    if (next.length > maxLength) {
      toast(`A mensagem passa de ${maxLength} caracteres.`, 'warn');
      return;
    }
    textArea.value = next;
    textArea.focus();
    textArea.setSelectionRange(start + text.length, start + text.length);
    onTextChanged();
  }

  const save = guarded(async () => {
    const name = nameInput.value.trim();
    const text = textArea.value;
    if (!name || name.length > NAME_MAX) return toast(`Dê um nome ao modelo (até ${NAME_MAX} caracteres).`, 'warn');
    if (!text.trim()) return toast('Escreva o texto da mensagem.', 'warn');
    const { presets = [] } = valueNow();
    let id = editingId;
    const clash = id === null ? presets.find((p) => sameName(p.name, name)) : null;
    if (clash) id = clash.id;
    if (id !== null) {
      const target = presets.find((p) => p.id === id);
      const ok = await confirmDialog({ title: 'Sobrescrever o modelo?', message: `O modelo "${target ? target.name : name}" será substituído pelo texto desta tela.`, confirmLabel: 'Sobrescrever' });
      if (!ok) return undefined;
    }
    const res = await command('save', { preset_id: id, name, text });
    if (!res) return undefined;
    editingId = (res.data && res.data.preset_id) || id;
    toast('Modelo salvo.', 'success');
    paintList();
    return undefined;
  });

  const remove = guarded(async () => {
    const target = valueNow().presets.find((p) => p.id === editingId);
    if (!target) return;
    const ok = await confirmDialog({ title: 'Excluir modelo?', message: `O modelo "${target.name}" será excluído.`, confirmLabel: 'Excluir', danger: true });
    if (!ok) return;
    if (await command('delete', { preset_id: target.id })) {
      toast('Modelo excluído.', 'success');
      load(null);
    }
  });

  const use = guarded(async () => {
    if (editingId === null) return;
    if (isDirty() && !(await confirmDialog({ title: 'Usar sem salvar?', message: 'O bot vai usar a versão salva do modelo, sem as alterações desta tela.', confirmLabel: 'Usar assim mesmo' }))) return;
    if (await command('select', { preset_id: editingId })) toast('Modelo definido como o que o bot usa.', 'success');
  });

  function duplicate() {
    const current = valueNow().presets.find((p) => p.id === editingId);
    if (!current) return;
    editingId = null;
    nameInput.value = `Cópia de ${current.name}`.slice(0, NAME_MAX);
    paintList();
    paintButtons();
  }

  textArea.addEventListener('input', onTextChanged);
  buttons.save.addEventListener('click', save);
  buttons.del.addEventListener('click', remove);
  buttons.use.addEventListener('click', use);
  buttons.dup.addEventListener('click', duplicate);
  buttons.add.addEventListener('click', guarded(async () => {
    if (isDirty() && !(await confirmDiscard())) return;
    load(null);
  }));

  const content = h('div', { class: 'editor-layout' },
    h('aside', { class: 'editor-side' }, h('div', { class: 'eyebrow', text: 'Modelos' }), list, buttons.add),
    h('div', { class: 'editor-main' },
      field('Nome do modelo', nameInput),
      h('div', { class: 'field' }, h('span', { class: 'field-label' }, 'Mensagem ', counter), textArea, hint),
      h('div', null, h('div', { class: 'eyebrow', text: 'Variáveis (clique para inserir no cursor)' }), chips),
      h('div', null, h('div', { class: 'eyebrow', text: 'Prévia' }), preview),
      h('div', { class: 'actions' }, buttons.save, buttons.use, buttons.dup, buttons.del)));

  let unwatch = () => {};
  const modal = openModal({ title: def.label || 'Mensagem', content, wide: true, onClose: () => { unwatch(); previewSoon.cancel(); previewToken++; } });
  // O bot reenvia o valor depois de salvar/excluir/usar: a lista e as variáveis acompanham.
  unwatch = ctx.watch((dirty) => {
    if (!dirty.has('values') && !dirty.has('*')) return;
    paintList();
    paintChips();
  });
  const first = valueNow().presets;
  paintChips();
  load(first.find((p) => p.selected) || first[0] || null);
  nameInput.addEventListener('input', paintButtons);
  textArea.focus();
  return modal;
}
