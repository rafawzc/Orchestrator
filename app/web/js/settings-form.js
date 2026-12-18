// Formulário de configurações de um bot, montado a partir do esquema `settings` devolvido por
// GET /api/bots/{id}/config. Só h()/textContent: o esquema vem de arquivo de terceiro.
// Segredos são só de escrita: nunca voltam do host, e o campo some da tela depois de salvar.
import { h, replace } from './dom.js';
import { api } from './api.js';
import { state } from './state.js';
import { toast, openModal, confirmDialog, loadingState } from './ui.js';
import { buildControl, wrapControl } from './panel-fields.js';
import {
  isEnabled, isSecret, initialValues, validateSettings, buildPayload, confirmMessages, groupFields, detailsByField, isDirty,
} from './settings-logic.js';

const APPLYING_TEXT = 'Aplicando no bot...';
const STATUS_BOT_TIMEOUT = 504;
const STATUS_INVALID = 422;
const openFor = new Set(); // um formulário por bot

const readRaw = (def, control) => (def.type === 'checkbox' ? control.checked : control.value);

function writeRaw(def, control, value) {
  if (def.type === 'checkbox') control.checked = Boolean(value);
  else control.value = value === undefined || value === null ? '' : String(value);
}

// Campo secret: senha salva (selo + Alterar/Apagar) ou entrada de senha. O texto digitado só existe aqui.
function secretField(def, hasValue) {
  const st = { hasValue, text: '', clear: false };
  let editing = !hasValue;
  let disabled = false;
  const input = h('input', { class: 'input', type: 'password', autocomplete: 'new-password', spellcheck: 'false', maxlength: def.max_length || 200, 'aria-label': def.label });
  input.addEventListener('input', () => { st.text = input.value; });
  const host = h('div', { class: 'secret-box' });
  const btn = (text, onclick, cls = 'btn') => h('button', { class: cls, type: 'button', text, disabled: disabled || null, onclick });
  const paint = () => {
    if (st.clear) {
      replace(host, h('span', { class: 'tag tag-estimado', text: 'Será apagada ao salvar' }), btn('Desfazer', () => { st.clear = false; editing = !st.hasValue; paint(); }));
    } else if (editing) {
      input.disabled = disabled;
      replace(host, input, st.hasValue ? btn('Cancelar', () => { editing = false; st.text = ''; input.value = ''; paint(); }) : null);
    } else {
      replace(host, h('span', { class: 'tag tag-medido', text: 'Senha salva' }), btn('Alterar', () => { editing = true; paint(); input.focus(); }), btn('Apagar', () => { st.clear = true; st.text = ''; input.value = ''; paint(); }, 'btn btn-danger-ghost'));
    }
  };
  paint();
  return {
    el: host,
    state: st,
    setDisabled: (value) => { disabled = value; paint(); },
  };
}

function describeSaveError(err) {
  if (err && err.status === STATUS_BOT_TIMEOUT) return 'O bot não respondeu a tempo e nada foi salvo. Tente de novo.';
  return (err && err.message) || 'Não foi possível salvar.';
}

// Monta o conteúdo do formulário. Devolve { el, snapshot, save, ... } para o modal usar.
function buildForm(bot, cfg, missing) {
  const schema = cfg.schema || {};
  const fields = schema.fields || [];
  const rows = new Map(); // id -> { def, control | secret, errorEl }
  const saved = cfg.values || {};
  const values = initialValues(fields, saved);

  const current = () => Object.fromEntries([...rows].filter(([, r]) => r.control).map(([id, r]) => [id, readRaw(r.def, r.control)]));
  const secretStates = () => Object.fromEntries([...rows].filter(([, r]) => r.secret).map(([id, r]) => [id, r.secret.state]));
  const refreshEnabled = () => {
    const now = current();
    for (const { def, control, secret } of rows.values()) {
      const on = isEnabled(def, now);
      if (control) control.disabled = !on;
      if (secret) secret.setDisabled(!on);
    }
  };

  const groups = groupFields(schema).map((group) => h('fieldset', { class: 'settings-group' },
    h('legend', { text: group.label }),
    h('div', { class: 'form-grid' }, group.fields.map((def) => {
      const errorEl = h('p', { class: 'error-text small', role: 'alert', hidden: true });
      if (isSecret(def)) {
        const secret = secretField(def, Boolean(saved[def.id] && saved[def.id].has_value));
        rows.set(def.id, { def, secret, errorEl });
        return h('div', { class: 'field' }, h('span', { class: 'field-label', text: def.label + (def.required ? ' *' : '') }), secret.el,
          def.help ? h('span', { class: 'hint', text: def.help }) : null, errorEl);
      }
      const control = buildControl(def);
      writeRaw(def, control, values[def.id]);
      control.addEventListener('input', refreshEnabled);
      control.addEventListener('change', refreshEnabled);
      rows.set(def.id, { def, control, errorEl });
      const wrap = wrapControl(def, control);
      wrap.appendChild(errorEl);
      return wrap;
    }))));

  const generalErr = h('p', { class: 'error-text', role: 'alert', hidden: true });
  const missingNote = missing.length
    ? h('p', { class: 'tag tag-estimado', text: `Preencha: ${missing.map((id) => (rows.get(id) ? rows.get(id).def.label : id)).join(', ')}` })
    : null;
  refreshEnabled();

  const snapshot = () => ({ values: current(), secrets: Object.fromEntries(Object.entries(secretStates()).map(([k, s]) => [k, { text: s.text, clear: s.clear }])) });
  const initial = snapshot();

  const showErrors = (byField, general) => {
    for (const [id, row] of rows) {
      const msg = byField[id];
      row.errorEl.textContent = msg || '';
      row.errorEl.hidden = !msg;
    }
    generalErr.textContent = general.join(' ');
    generalErr.hidden = general.length === 0;
  };

  const el = h('div', { class: 'stack' }, missingNote, groups, generalErr);
  return {
    el,
    fields,
    isDirty: () => isDirty(initial, snapshot()),
    // Valida e confirma. Devolve o corpo do PUT, ou null (erro mostrado / confirmação recusada).
    async prepare() {
      const now = current();
      const errors = validateSettings(fields, now, secretStates());
      if (errors.length) {
        showErrors(Object.fromEntries(errors.map((e) => [e.field, e.message])), []);
        const first = rows.get(errors[0].field);
        if (first && first.control) first.control.focus();
        return null;
      }
      showErrors({}, []);
      for (const message of confirmMessages(fields, now)) {
        const ok = await confirmDialog({ title: 'Confirmar configuração', message, confirmLabel: 'Confirmar e salvar' });
        if (!ok) return null;
      }
      return buildPayload(fields, now, secretStates()).values;
    },
    showHostError(err) {
      const { byField, general } = detailsByField(err && err.details, fields);
      if (err && err.status === STATUS_INVALID && Object.keys(byField).length + general.length === 0) general.push(err.message);
      else if (!(err && err.status === STATUS_INVALID)) general.push(describeSaveError(err));
      showErrors(byField, general);
    },
  };
}

// Abre o formulário. onSaved(cfg) roda depois de gravar (ex.: recarregar a lista de bots).
// missing: ids obrigatórios pendentes (destacados no topo).
export function openSettings(bot, { onSaved, missing = [] } = {}) {
  if (openFor.has(bot.id)) return;
  openFor.add(bot.id);
  const body = h('div', null, loadingState('Carregando configurações…'));
  let form = null;
  let saving = false;
  const modal = openModal({
    title: `Configurações · ${bot.name}`, content: body, wide: true,
    onClose: () => openFor.delete(bot.id),
    canClose: async () => {
      if (saving) return false;
      if (!form || !form.isDirty()) return true;
      return confirmDialog({ title: 'Descartar alterações?', message: 'Há configurações não salvas. Se fechar agora, elas serão perdidas.', confirmLabel: 'Descartar', danger: true });
    },
  });

  api.getConfig(bot.id).then((cfg) => {
    form = buildForm(bot, cfg || {}, missing.length ? missing : (cfg && cfg.missing) || []);
    const status = h('span', { class: 'muted small', role: 'status' });
    const save = h('button', { class: 'btn btn-primary', type: 'submit', text: 'Salvar' });
    const cancel = h('button', { class: 'btn', type: 'button', text: 'Cancelar', onclick: () => modal.requestClose() });
    const running = () => Boolean((state.bots.find((b) => b.id === bot.id) || bot).running);
    const root = h('form', { class: 'stack', novalidate: true, onsubmit: async (e) => {
      e.preventDefault();
      if (saving) return;
      const payload = await form.prepare();
      if (!payload) return;
      saving = true;
      save.disabled = true;
      cancel.disabled = true;
      status.textContent = running() ? APPLYING_TEXT : 'Salvando...';
      try {
        const saved = await api.putConfig(bot.id, payload);
        saving = false;
        toast('Configurações salvas.', 'success');
        modal.close();
        if (onSaved) onSaved(saved);
      } catch (err) {
        saving = false;
        form.showHostError(err);
        save.disabled = false;
        cancel.disabled = false;
        status.textContent = '';
      }
    } }, form.el, h('div', { class: 'actions end' }, status, cancel, save));
    replace(body, root);
  }).catch((err) => {
    replace(body, h('div', { class: 'stack' }, h('p', { class: 'error-text', role: 'alert', text: (err && err.message) || 'Não foi possível carregar as configurações.' }),
      h('div', { class: 'actions end' }, h('button', { class: 'btn', type: 'button', text: 'Fechar', onclick: () => modal.close() }))));
  });
}
