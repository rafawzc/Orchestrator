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
const MAX_LENGTH_CEILING = 10000;
const openFor = new Set(); // um formulário por bot

// max_length vem de arquivo de terceiro: limita a 1..10000 antes de virar atributo.
const clampLength = (value, fallback) => {
  const n = Number(value);
  return Number.isInteger(n) && n >= 1 ? Math.min(n, MAX_LENGTH_CEILING) : fallback;
};

const readRaw = (def, control) => (def.type === 'checkbox' ? control.checked : control.value);

function writeRaw(def, control, value) {
  if (def.type === 'checkbox') control.checked = Boolean(value);
  else control.value = value === undefined || value === null ? '' : String(value);
}

// Campo secret: senha salva (selo + Alterar/Apagar) ou entrada de senha. O texto digitado só existe aqui.
// Só repinta quando o modo muda (nunca a cada tecla), para não perder foco nem recriar botões.
function secretField(def, hasValue, onChange) {
  const st = { hasValue, text: '', clear: false };
  let editing = !hasValue;
  let disabled = false;
  const input = h('input', { class: 'input', type: 'password', autocomplete: 'new-password', spellcheck: 'false', maxlength: clampLength(def.max_length, 200), 'aria-label': def.label });
  input.addEventListener('input', () => { st.text = input.value; onChange(); });
  const host = h('div', { class: 'secret-box' });
  const btn = (text, onclick, cls = 'btn') => h('button', { class: cls, type: 'button', text, disabled: disabled || null, onclick: () => { onclick(); onChange(); } });
  const focusMain = () => { const t = editing && !st.clear ? input : host.querySelector('button'); if (t) t.focus(); };
  const wipe = () => { st.text = ''; input.value = ''; };
  const paint = () => {
    if (st.clear) {
      replace(host, h('span', { class: 'tag tag-estimado', text: 'Será apagada ao salvar' }), btn('Desfazer', () => { st.clear = false; editing = !st.hasValue; paint(); focusMain(); }));
    } else if (editing) {
      input.disabled = disabled;
      replace(host, input, st.hasValue ? btn('Cancelar', () => { editing = false; wipe(); paint(); focusMain(); }) : null);
    } else {
      replace(host, h('span', { class: 'tag tag-medido', text: 'Senha salva' }), btn('Alterar', () => { editing = true; paint(); focusMain(); }),
        btn('Apagar', () => { st.clear = true; wipe(); paint(); focusMain(); }, 'btn btn-danger-ghost'));
    }
  };
  paint();
  return {
    el: host,
    state: st,
    focus: focusMain,
    isDisabled: () => disabled,
    wipe,
    setDisabled: (value) => {
      if (value === disabled) return;
      disabled = value;
      if (disabled) wipe(); // desabilitado não é enviado: não guarda o que foi digitado
      paint();
    },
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

  const generalErr = h('p', { class: 'error-text', role: 'alert', hidden: true });
  const clearErrors = (id) => {
    generalErr.hidden = true;
    const row = rows.get(id);
    if (row) row.errorEl.hidden = true;
  };
  const groups = groupFields(schema).map((group) => h('fieldset', { class: 'settings-group' },
    h('legend', { text: group.label }),
    h('div', { class: 'form-grid' }, group.fields.map((def) => {
      const errorEl = h('p', { class: 'error-text small', role: 'alert', hidden: true });
      if (isSecret(def)) {
        const secret = secretField(def, Boolean(saved[def.id] && saved[def.id].has_value), () => clearErrors(def.id));
        rows.set(def.id, { def, secret, errorEl });
        return h('div', { class: 'field' }, h('span', { class: 'field-label', text: def.label + (def.required ? ' *' : '') }), secret.el,
          def.help ? h('span', { class: 'hint', text: def.help }) : null, errorEl);
      }
      const control = buildControl(def);
      writeRaw(def, control, values[def.id]);
      if (def.max_length) control.maxLength = clampLength(def.max_length, 200);
      const changed = () => { clearErrors(def.id); refreshEnabled(); };
      control.addEventListener('input', changed);
      control.addEventListener('change', changed);
      rows.set(def.id, { def, control, errorEl });
      const wrap = wrapControl(def, control);
      wrap.appendChild(errorEl);
      return wrap;
    }))));

  const known = missing.filter((id) => rows.has(id));
  const missingNote = known.length
    ? h('p', { class: 'tag tag-estimado', text: `Preencha: ${known.map((id) => rows.get(id).def.label).join(', ')}` })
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

  const focusRow = (row) => {
    if (!row) return;
    const target = row.control || row.secret;
    if (row.errorEl.scrollIntoView) row.errorEl.scrollIntoView({ block: 'nearest' });
    if (row.control) row.control.focus();
    else if (target) target.focus();
  };
  const el = h('div', { class: 'stack' }, missingNote, groups, generalErr);
  return {
    el,
    fields,
    // Segredos digitados não ficam na memória da tela depois de salvar ou fechar.
    wipe: () => rows.forEach((r) => r.secret && r.secret.wipe()),
    focusFirst: () => {
      const first = [...rows.values()].find((r) => (r.control && !r.control.disabled) || (r.secret && !r.secret.isDisabled()));
      if (first) focusRow(first);
    },
    isDirty: () => isDirty(initial, snapshot()),
    // Valida e confirma. Devolve o corpo do PUT, ou null (erro mostrado / confirmação recusada).
    async prepare() {
      const now = current();
      const errors = validateSettings(fields, now, secretStates());
      if (errors.length) {
        showErrors(Object.fromEntries(errors.map((e) => [e.field, e.message])), []);
        focusRow(rows.get(errors[0].field));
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
    onClose: () => {
      openFor.delete(bot.id);
      if (form) form.wipe();
    },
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
    const busy = (on, text = '') => {
      saving = on;
      save.disabled = on;
      cancel.disabled = on;
      status.textContent = text;
    };
    const root = h('form', { class: 'stack', novalidate: true, autocomplete: 'off', onsubmit: async (e) => {
      e.preventDefault();
      if (saving) return;
      busy(true); // antes do primeiro await: um segundo envio não passa
      let payload = await form.prepare();
      if (!payload) {
        busy(false);
        return;
      }
      busy(true, running() ? APPLYING_TEXT : 'Salvando...');
      let saved;
      try {
        saved = await api.putConfig(bot.id, payload);
      } catch (err) {
        form.showHostError(err);
        busy(false);
        return;
      } finally {
        payload = null; // o corpo com segredos não fica referenciado
      }
      busy(false);
      form.wipe();
      toast('Configurações salvas.', 'success');
      modal.close();
      if (onSaved) onSaved(saved); // fora do try: falha daqui não vira "erro ao salvar"
    } }, form.el, h('div', { class: 'actions end' }, status, cancel, save));
    replace(body, root);
    form.focusFirst();
  }).catch((err) => {
    replace(body, h('div', { class: 'stack' }, h('p', { class: 'error-text', role: 'alert', text: (err && err.message) || 'Não foi possível carregar as configurações.' }),
      h('div', { class: 'actions end' }, h('button', { class: 'btn', type: 'button', text: 'Fechar', onclick: () => modal.close() }))));
  });
}

// ---- fluxo "iniciar" com configuração pendente (compartilhado: cartão do bot e aba do painel) ----

// Abre o formulário do bot; ao gravar, chama onSaved (normalmente recarrega a lista).
export function openBotSettings(bot, onSaved, missing = []) {
  openSettings(bot, {
    missing,
    onSaved: (saved) => {
      // A resposta do PUT já diz o que ainda falta: atualiza na hora, sem esperar a lista recarregar
      // (senão um "Iniciar" logo depois do salvar ainda veria a pendência antiga e reabriria o formulário).
      if (saved && Array.isArray(saved.missing)) {
        for (const b of [bot, state.bots.find((x) => x.id === bot.id)]) if (b) b.config_missing = saved.missing;
      }
      if (onSaved) onSaved();
    },
  });
}

// Configuração obrigatória pendente: avisa e abre o formulário em vez de iniciar. true = abriu.
export function configBlocksStart(bot, onSaved) {
  const missing = bot.config_missing || [];
  if (!bot.has_settings || !missing.length) return false;
  toast('Preencha as configurações obrigatórias antes de iniciar.', 'error');
  openBotSettings(bot, onSaved, missing);
  return true;
}

// 422 do start. Só abre o formulário se o erro aponta campos (ou há pendência conhecida); senão deixa o
// chamador mostrar o erro normal. true = tratado aqui.
export function startRejected(bot, err, onSaved) {
  if (!bot.has_settings || !err || err.status !== STATUS_INVALID) return false;
  const fields = (err.details || []).map((d) => d && d.field).filter(Boolean);
  if (!fields.length && !(bot.config_missing || []).length) return false;
  toast(err.message || 'Preencha as configurações obrigatórias.', 'error');
  openBotSettings(bot, onSaved, fields);
  return true;
}
