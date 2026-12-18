// Sistema: versão, uptime, AutoHotkey, retenção, valor da hora e encerramento.
import { h, replace } from '../dom.js';
import { api } from '../api.js';
import { emit, setSystem } from '../state.js';
import { fmtInt, fmtDec, fmtUptime, fmtMoney, fmtDateTime } from '../format.js';
import { pageHeader, loadingState, errorState, attempt, confirmDialog, field, toast } from '../ui.js';

function info(label, value) {
  return h('div', { class: 'metric' }, h('dt', { text: label }), h('dd', null, value));
}

export async function mount(host) {
  const body = h('div');
  host.append(pageHeader('Sistema', 'Estado do Orchestrator e configurações gerais'), body);
  let sys = null;

  function ahkCard() {
    const runtime = h('dl', { class: 'metrics' },
      info('Versão do AutoHotkey', sys.ahk_version || '—'),
      info('Instalação', sys.ahk_installed ? 'Instalado no usuário' : 'Portátil (pasta do programa)'),
      info('WebView2', sys.webview2_version || '—'));
    return h('section', { class: 'card' }, h('h2', { text: 'Ambiente de execução' }),
      sys.ahk_found
        ? h('div', { class: 'stack' }, h('p', null, h('span', { class: 'pill pill-ok' }, h('span', { class: 'dot', 'aria-hidden': 'true' }), 'AutoHotkey encontrado'), ` ${sys.ahk_name}`), runtime)
        : h('div', null, h('p', null, h('span', { class: 'pill pill-err' }, h('span', { class: 'dot', 'aria-hidden': 'true' }), 'Não encontrado')),
          h('p', { class: 'muted', text: 'Os bots em AutoHotkey precisam do AutoHotkey v2 para rodar. Instale-o (ou coloque o executável na pasta indicada na documentação do projeto) e verifique de novo.' }),
          runtime, h('button', { class: 'btn', type: 'button', text: 'Verificar novamente', onclick: load })));
  }

  function costCard() {
    const input = h('input', { class: 'input', type: 'number', min: '0', step: '0.01', inputmode: 'decimal', value: String(sys.hourly_cost) });
    const save = h('button', { class: 'btn btn-primary', type: 'submit', text: 'Salvar' });
    const form = h('form', { class: 'card' }, h('h2', { text: 'Valor da hora' }),
      field('Custo da hora de trabalho (R$)', input, 'Usado no Painel para mostrar o R$ economizado. Deixe 0 para ocultar.'),
      h('div', { class: 'actions' }, save));
    form.addEventListener('submit', async (e) => {
      e.preventDefault();
      const value = Number(input.value);
      if (!Number.isFinite(value) || value < 0) {
        await attempt(async () => { throw new Error('Informe um valor maior ou igual a zero.'); });
        return;
      }
      save.disabled = true;
      const updated = await attempt(() => api.saveSystem(value), value > 0 ? `Valor da hora salvo: ${fmtMoney(value)}.` : 'Valor da hora removido.');
      save.disabled = false;
      if (updated) { sys = updated; setSystem(sys); render(); }
    });
    return form;
  }

  function shutdownCard() {
    const btn = h('button', { class: 'btn btn-danger', type: 'button', text: 'Encerrar Orchestrator' });
    btn.addEventListener('click', async () => {
      const yes = await confirmDialog({ title: 'Encerrar Orchestrator', message: 'Todos os bots em execução serão parados e o Orchestrator será fechado. Deseja continuar?', confirmLabel: 'Encerrar', danger: true });
      if (!yes) return;
      btn.disabled = true;
      // O host pode fechar antes de responder: sem resposta (status 0) conta como encerrado.
      try {
        await api.shutdown();
      } catch (err) {
        if (err.status !== 0) {
          toast(err.message, 'error');
          btn.disabled = false;
          return;
        }
      }
      emit('shutdown');
    });
    return h('section', { class: 'card' }, h('h2', { text: 'Encerrar' }),
      h('p', { class: 'muted', text: 'Para todos os bots em execução e fecha o Orchestrator. Para voltar, use o atalho "Abrir Orchestrator". Para só tirar a janela da frente, use "Esconder na bandeja".' }), btn);
  }

  function warnings() {
    const items = [];
    if (sys.persist_error) {
      items.push(h('p', { class: 'warn-box warn-err', role: 'alert' }, h('strong', { text: 'Falha ao gravar no disco: ' }), sys.persist_error,
        ' O histórico e as configurações recentes podem se perder ao fechar. Verifique o espaço em disco e as permissões da pasta data.'));
    }
    if (sys.config_warning) items.push(h('p', { class: 'warn-box', role: 'status' }, h('strong', { text: 'Configuração: ' }), sys.config_warning));
    return items;
  }

  function render() {
    replace(body, h('div', { class: 'stack' }, warnings(), h('div', { class: 'grid-2' },
      h('section', { class: 'card' }, h('h2', { text: 'Orchestrator' }), h('dl', { class: 'metrics' },
        info('Versão', sys.version), info('Iniciado em', fmtDateTime(sys.started_at)), info('No ar há', fmtUptime(sys.uptime_seconds)),
        info('Memória', `${fmtDec(sys.memory_mb)} MB`), info('Bots', `${fmtInt(sys.bots)} (${fmtInt(sys.running)} rodando)`))),
      ahkCard(),
      h('section', { class: 'card' }, h('h2', { text: 'Privacidade e retenção' }),
        h('p', { text: `Detalhes de execução e logs são guardados por ${fmtInt(sys.detail_retention_hours)} h e depois apagados. Dados pessoais são mascarados antes de gravar.` }),
        h('p', { text: `Resumos diários (sem dados pessoais) ficam por ${fmtInt(sys.stats_days)} dias, para comparar com resultados recentes.` }),
        sys.inbox_retention_days > 0 ? h('p', { text: `Arquivos das pastas de troca (handoff) são mantidos por ${fmtInt(sys.inbox_retention_days)} dias.` }) : null),
      costCard(), shutdownCard())));
  }

  async function load() {
    if (!body.hasChildNodes()) body.appendChild(loadingState());
    try {
      sys = await api.system();
      setSystem(sys);
      render();
    } catch (err) {
      replace(body, errorState(err, load));
    }
  }
  await load();
  return { refresh: () => { if (!body.querySelector('input:focus')) return load(); } };
}
