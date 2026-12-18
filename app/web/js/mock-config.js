// MODO DE DESENVOLVIMENTO. Simula GET/PUT /api/bots/{id}/config e a trava de start (422 com `missing`).
// Dados inventados; segredos ficam só em memória e nunca voltam (só {has_value:true}).
import { validateSettings, isSecret, isEnabled } from './settings-logic.js';

const MODE_OPTIONS = [{ value: 'rascunho', label: 'Salvar como rascunho' }, { value: 'real', label: 'Enviar de verdade' }];

export const SETTINGS_PIX = {
  groups: [{ label: 'Acesso', fields: ['login', 'senha'] }, { label: 'Pesquisa', fields: ['pausa', 'pausa_max', 'salvar_pdf'] }],
  fields: [
    { id: 'login', type: 'text', label: 'Usuário (exemplo)', required: true, max_length: 60 },
    { id: 'senha', type: 'secret', label: 'Senha (exemplo)', required: true, help: 'Fica no cofre do Windows; não é exibida depois de salva.' },
    { id: 'pausa', type: 'number', label: 'Pausa mínima (s)', integer: true, min: 1, max: 60, default: 2 },
    { id: 'pausa_max', type: 'number', label: 'Pausa máxima (s)', integer: true, min: 1, max: 120, default: 5 },
    { id: 'salvar_pdf', type: 'checkbox', label: 'Salvar comprovante em PDF', default: false },
  ],
};

export const SETTINGS_MENSAGENS = {
  groups: [{ label: 'Envio', fields: ['modo_envio', 'copia', 'assinatura'] }],
  fields: [
    { id: 'modo_envio', type: 'select', label: 'Modo de envio', options: MODE_OPTIONS, default: 'rascunho', confirm_on: { equals: 'real', message: 'Os e-mails serão enviados de verdade para os clientes. Confirmar?' } },
    { id: 'copia', type: 'text', label: 'Cópia (CC)', max_length: 120, help: 'Opcional.' },
    { id: 'assinatura', type: 'textarea', label: 'Assinatura (só no envio real)', rows: 3, default: 'Atenciosamente, Equipe Exemplo', enabled_if: { field: 'modo_envio', equals: 'real' } },
    { id: 'agendar_em', type: 'date', label: 'Não enviar antes de', min_date: 'today' },
  ],
};

export const SETTINGS_RELATORIO = {
  fields: [{ id: 'destinatarios', type: 'textarea', label: 'Destinatários do resumo', required: true, rows: 3, max_length: 500, help: 'Um e-mail por linha (exemplos).' }],
};

export function createConfigMock({ need, HttpError, bots, isRunning }) {
  const store = new Map(); // bot_id -> { values, secrets:Set, updated_at }
  const entry = (id) => {
    if (!store.has(id)) store.set(id, { values: {}, secrets: new Set(), updated_at: null });
    return store.get(id);
  };
  const settingsOf = (id) => (bots.find((b) => b.id === id) || {}).settings || null;

  function missingOf(id) {
    const schema = settingsOf(id);
    if (!schema) return [];
    const e = entry(id);
    return schema.fields.filter((f) => f.required && isEnabled(f, e.values) && (isSecret(f) ? !e.secrets.has(f.id) : isBlank(e.values[f.id]))).map((f) => f.id);
  }

  function view(id) {
    const e = entry(id);
    const values = { ...e.values };
    e.secrets.forEach((sid) => { values[sid] = { has_value: true }; });
    return { schema: settingsOf(id), values, updated_at: e.updated_at, missing: missingOf(id) };
  }

  function put(id, body) {
    const schema = settingsOf(id);
    need(body && typeof body.values === 'object' && body.values !== null, 400, 'Corpo inválido.');
    const known = new Set(schema.fields.map((f) => f.id));
    need(Object.keys(body.values).every((k) => known.has(k)), 400, 'Campo desconhecido.');
    const e = entry(id);
    const next = { ...e.values };
    const secrets = new Set(e.secrets);
    for (const f of schema.fields) {
      const v = body.values[f.id];
      if (!isSecret(f)) {
        if (v === undefined) delete next[f.id];
        else next[f.id] = v;
      } else if (v && v.clear) secrets.delete(f.id);
      else if (typeof v === 'string' && v) secrets.add(f.id);
    }
    const errors = validateSettings(schema.fields, next, Object.fromEntries([...secrets].map((s) => [s, { hasValue: true }])));
    const rule = next.pausa !== undefined && next.pausa_max !== undefined && next.pausa_max < next.pausa
      ? [{ field: 'pausa_max', message: 'Precisa ser maior ou igual ao mínimo.' }] : [];
    const details = [...errors, ...rule];
    if (details.length) throw new HttpError(422, 'Configuração inválida.', details);
    Object.assign(e, { values: next, secrets, updated_at: new Date().toISOString() });
    return view(id);
  }

  function route(method, parts, body) {
    const [root, id, action] = parts;
    if (root !== 'bots' || action !== 'config') return undefined;
    need(settingsOf(id), 404, 'Este bot não tem configurações.');
    if (method === 'GET') return view(id);
    if (method === 'PUT') return put(id, body);
    return undefined;
  }

  // POST start: 422 com os ids pendentes até salvar a configuração obrigatória.
  function checkStart(parts) {
    const [root, id, action] = parts;
    if (root !== 'bots' || action !== 'start') return;
    const missing = missingOf(id);
    if (missing.length) throw new HttpError(422, 'Preencha as configurações obrigatórias.', missing.map((field) => ({ field, message: 'Campo obrigatório.' })));
  }

  return { route, checkStart, hasSettings: (id) => Boolean(settingsOf(id)), missing: missingOf };
}

const isBlank = (v) => v === undefined || v === null || String(v).trim() === '';
