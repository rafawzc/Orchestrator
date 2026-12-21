// Testes da lógica pura do formulário de configurações (sem DOM). Rodar com: node --test app/tests/web
import test from 'node:test';
import assert from 'node:assert/strict';
import {
  isEnabled, validateSettings, buildPayload, confirmMessages, groupFields, detailsByField, isDirty, initialValues,
} from '../../web/js/settings-logic.js';

const FIELDS = [
  { id: 'cc', type: 'text', label: 'Cópia (CC)', max_length: 20 },
  { id: 'modo', type: 'select', label: 'Modo', options: [{ value: 'rascunho', label: 'Rascunho' }, { value: 'real', label: 'Envio real' }], default: 'rascunho', confirm_on: { equals: 'real', message: 'Enviar de verdade?' } },
  { id: 'delay_min', type: 'number', label: 'Mínimo', integer: true, min: 1, max: 60, default: 5, required: true },
  { id: 'assinatura', type: 'textarea', label: 'Assinatura', default: 'Att.', enabled_if: { field: 'modo', equals: 'real' } },
  { id: 'senha', type: 'secret', label: 'Senha', required: true },
  { id: 'ativo', type: 'checkbox', label: 'Ativo', default: false },
];

test('enabled_if desliga o campo quando a condição não vale', () => {
  const def = FIELDS[3];
  assert.equal(isEnabled(def, { modo: 'rascunho' }), false);
  assert.equal(isEnabled(def, { modo: 'real' }), true);
  assert.equal(isEnabled(FIELDS[0], {}), true);
});

test('initialValues usa o valor salvo e cai no default; segredo não entra', () => {
  const v = initialValues(FIELDS, { cc: 'a@b.c', senha: { has_value: true } });
  assert.equal(v.cc, 'a@b.c');
  assert.equal(v.modo, 'rascunho');
  assert.equal(v.delay_min, 5);
  assert.equal('senha' in v, false);
});

test('segredo inalterado fica fora do payload; novo texto vai; apagar vira {clear:true}', () => {
  const values = { modo: 'real', delay_min: 5 };
  assert.equal('senha' in buildPayload(FIELDS, values, { senha: { hasValue: true } }).values, false);
  assert.equal(buildPayload(FIELDS, values, { senha: { hasValue: true, text: 'nova' } }).values.senha, 'nova');
  assert.deepEqual(buildPayload(FIELDS, values, { senha: { hasValue: true, clear: true } }).values.senha, { clear: true });
});

test('campo desabilitado vai com o default; sem default é omitido; vazio é omitido', () => {
  const p = buildPayload(FIELDS, { modo: 'rascunho', assinatura: 'editada', cc: '', delay_min: '7' }, {});
  assert.equal(p.values.assinatura, 'Att.');
  assert.equal('cc' in p.values, false);
  assert.equal(p.values.delay_min, 7);
  assert.equal(p.values.ativo, false);
});

test('confirm_on só vale com o valor igual e campo habilitado', () => {
  assert.deepEqual(confirmMessages(FIELDS, { modo: 'real' }), ['Enviar de verdade?']);
  assert.deepEqual(confirmMessages(FIELDS, { modo: 'rascunho' }), []);
});

test('validação: inteiro, limites, tamanho, enum', () => {
  const bad = validateSettings(FIELDS, { cc: 'x'.repeat(21), modo: 'xx', delay_min: 'abc' }, {});
  const by = Object.fromEntries(bad.map((e) => [e.field, e.message]));
  assert.match(by.cc, /20/);
  assert.ok(by.modo);
  assert.ok(by.delay_min);
  assert.ok(validateSettings(FIELDS, { modo: 'real', delay_min: '2.5' }, { senha: { hasValue: true } }).some((e) => e.field === 'delay_min'));
  assert.ok(validateSettings(FIELDS, { modo: 'real', delay_min: '99' }, { senha: { hasValue: true } }).some((e) => e.field === 'delay_min'));
  assert.deepEqual(validateSettings(FIELDS, { modo: 'real', delay_min: '10' }, { senha: { hasValue: true } }), []);
});

test('required não bloqueia o salvar: vazio é aceito (vale só para iniciar)', () => {
  assert.deepEqual(validateSettings(FIELDS, { modo: 'real', delay_min: '' }, {}), []);
  const fields = [{ id: 'u', type: 'text', label: 'Usuário', required: true }, { id: 'obs', type: 'textarea', label: 'Obs', required: true }];
  assert.deepEqual(validateSettings(fields, { u: '', obs: '' }, {}), []);
});

test('segredo obrigatório: apagar é aceito; limite de tamanho continua', () => {
  const v = { modo: 'real', delay_min: 5 };
  assert.deepEqual(validateSettings(FIELDS, v, { senha: { hasValue: true, clear: true } }), []);
  assert.deepEqual(validateSettings(FIELDS, v, { senha: { hasValue: true, clear: true, text: 'x' } }), []);
  assert.equal(validateSettings(FIELDS, v, { senha: { text: 'x'.repeat(300) } }).length, 1);
});

test('payload com required vazio: segredo apagado vai como {clear:true}; texto vazio fica de fora', () => {
  const fields = [{ id: 'u', type: 'text', label: 'U', required: true }, { id: 's', type: 'secret', label: 'S', required: true }];
  const p = buildPayload(fields, { u: '' }, { s: { hasValue: true, clear: true } });
  assert.deepEqual(p, { values: { s: { clear: true } } });
});

test('campo desabilitado não é validado', () => {
  const fields = [{ id: 'a', type: 'text', label: 'A' }, { id: 'b', type: 'text', label: 'B', required: true, enabled_if: { field: 'a', equals: 'sim' } }];
  assert.deepEqual(validateSettings(fields, { a: 'nao' }, {}), []);
  assert.equal(validateSettings(fields, { a: 'sim', b: 'x'.repeat(500) }, {}).length, 1);
});

test('groupFields: grupos na ordem, soltos em "Geral" no fim', () => {
  const g = groupFields({ groups: [{ label: 'Outlook', fields: ['modo', 'cc'] }], fields: FIELDS });
  assert.equal(g[0].label, 'Outlook');
  assert.deepEqual(g[0].fields.map((f) => f.id), ['modo', 'cc']);
  assert.equal(g[1].label, 'Geral');
  assert.equal(g[1].fields.length, FIELDS.length - 2);
  assert.equal(groupFields({ fields: FIELDS }).length, 1);
});

test('detailsByField separa erros por campo dos gerais', () => {
  const r = detailsByField([{ field: 'cc', message: 'Inválido.' }, { field: 'xx', message: 'Estranho.' }, { message: 'Geral.' }], FIELDS);
  assert.deepEqual(r.byField, { cc: 'Inválido.' });
  assert.deepEqual(r.general, ['Estranho.', 'Geral.']);
});

test('isDirty compara valores e segredos', () => {
  const base = { values: { cc: 'a' }, secrets: { senha: { hasValue: true } } };
  assert.equal(isDirty(base, { values: { cc: 'a' }, secrets: { senha: { hasValue: true } } }), false);
  assert.equal(isDirty(base, { values: { cc: 'b' }, secrets: { senha: { hasValue: true } } }), true);
  assert.equal(isDirty(base, { values: { cc: 'a' }, secrets: { senha: { hasValue: true, text: 'x' } } }), true);
  assert.equal(isDirty(base, { values: { cc: 'a' }, secrets: { senha: { hasValue: true, clear: true } } }), true);
});

test('enabled_if e confirm_on comparam número do esquema com texto do DOM', () => {
  const fields = [
    { id: 'nivel', type: 'select', label: 'Nível', options: [{ value: 1, label: 'Um' }, { value: 2, label: 'Dois' }], default: 1, confirm_on: { equals: 2, message: 'Nível 2?' } },
    { id: 'extra', type: 'text', label: 'Extra', enabled_if: { field: 'nivel', equals: 2 } },
  ];
  assert.equal(isEnabled(fields[1], { nivel: '2' }), true);
  assert.equal(isEnabled(fields[1], { nivel: '1' }), false);
  assert.deepEqual(confirmMessages(fields, { nivel: '2' }), ['Nível 2?']);
  assert.deepEqual(validateSettings(fields, { nivel: '2', extra: '' }, {}), []);
  assert.equal(buildPayload(fields, { nivel: '2' }, {}).values.nivel, 2);
});

test('confirm_on usa o valor efetivo: campo desabilitado com default que dispara confirma', () => {
  const fields = [
    { id: 'modo', type: 'select', label: 'Modo', options: [{ value: 'a', label: 'A' }, { value: 'b', label: 'B' }] },
    { id: 'auto', type: 'checkbox', label: 'Auto', default: true, enabled_if: { field: 'modo', equals: 'b' }, confirm_on: { equals: true, message: 'Ligar auto?' } },
  ];
  assert.deepEqual(confirmMessages(fields, { modo: 'a', auto: false }), ['Ligar auto?']);
  assert.equal(buildPayload(fields, { modo: 'a', auto: false }, {}).values.auto, true);
  assert.deepEqual(confirmMessages(fields, { modo: 'b', auto: false }), []);
});

test('segredo desabilitado fica fora do payload', () => {
  const fields = [{ id: 'm', type: 'text', label: 'M' }, { id: 's', type: 'secret', label: 'S', enabled_if: { field: 'm', equals: 'x' } }];
  assert.equal('s' in buildPayload(fields, { m: 'y' }, { s: { text: 'abc' } }).values, false);
  assert.equal(buildPayload(fields, { m: 'x' }, { s: { text: 'abc' } }).values.s, 'abc');
});
