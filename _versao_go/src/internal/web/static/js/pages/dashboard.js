// Painel: o ganho real dos bots (hoje x média, 7 dias, ranking, insights, bots rodando).
import { h, replace, debounce } from '../dom.js';
import { api } from '../api.js';
import { state, setBots, setSystem } from '../state.js';
import { fmtInt, fmtDec, fmtHours, fmtMoney, fmtPct, variation, fmtUptime } from '../format.js';
import { pageHeader, loadingState, errorState, emptyState, gainBadge, timeEl } from '../ui.js';
import { hoursChart, sparkline } from '../charts.js';

const REFRESH_DEBOUNCE_MS = 1500;

function delta(today, avg, { points = false } = {}) {
  if (points) {
    const diff = (today - avg) * 100;
    if (!avg && !today) return h('span', { class: 'delta muted', text: 'sem base de comparação' });
    const sign = diff > 0.5 ? '▲' : diff < -0.5 ? '▼' : '■';
    return h('span', { class: `delta ${diff > 0.5 ? 'up' : diff < -0.5 ? 'down' : 'flat'}`, text: `${sign} ${diff > 0 ? '+' : ''}${fmtInt(diff)} p.p. vs média` });
  }
  const v = variation(today, avg);
  if (v === null) return h('span', { class: 'delta muted', text: 'sem base de comparação' });
  const dir = v > 0.5 ? 'up' : v < -0.5 ? 'down' : 'flat';
  const sign = dir === 'up' ? '▲ +' : dir === 'down' ? '▼ ' : '■ ';
  return h('span', { class: `delta ${dir}`, text: `${sign}${fmtInt(v)}% vs média` });
}

function kpi(label, value, deltaEl, hint) {
  return h('div', { class: 'card kpi' },
    h('span', { class: 'kpi-label', text: label }),
    h('strong', { class: 'kpi-value', text: value }),
    deltaEl, hint ? h('span', { class: 'hint', text: hint }) : null);
}

const minutesOf = (s) => s.minutes_measured + s.minutes_estimated;
const rateOf = (s) => (s.runs > 0 ? s.success / s.runs : 0);

function kpiRow(ov) {
  const t = ov.today;
  const p = ov.previous_avg;
  const row = h('section', { class: 'kpis', 'aria-label': 'Indicadores de hoje' },
    kpi('Horas poupadas hoje', fmtHours(minutesOf(t)), delta(minutesOf(t), minutesOf(p)), `Semana: ${fmtHours(minutesOf(ov.week))}`),
    kpi('Itens processados', fmtInt(t.items), delta(t.items, p.items), `Semana: ${fmtInt(ov.week.items)}`),
    kpi('Execuções', fmtInt(t.runs), delta(t.runs, p.runs), `Semana: ${fmtInt(ov.week.runs)}`),
    kpi('Taxa de sucesso', t.runs > 0 ? fmtPct(rateOf(t)) : '—', t.runs > 0 ? delta(rateOf(t), rateOf(p), { points: true }) : h('span', { class: 'delta muted', text: 'sem execuções hoje' })));
  if (ov.hourly_cost > 0) {
    const money = (minutesOf(t) / 60) * ov.hourly_cost;
    row.appendChild(kpi('R$ economizado hoje', fmtMoney(money), delta(minutesOf(t), minutesOf(p)), `Semana: ${fmtMoney((minutesOf(ov.week) / 60) * ov.hourly_cost)}`));
  }
  return row;
}

function rankingRow(b) {
  const minutes = minutesOf(b.week);
  const trend = b.trend || [];
  return h('tr', null,
    h('th', { scope: 'row' }, h('a', { href: '#/bots', text: b.name })),
    h('td', null, gainBadge(b.gain_mode)),
    h('td', { class: 'num', text: fmtHours(minutes) }),
    h('td', { class: 'num', text: fmtInt(b.week.runs) }),
    h('td', { class: 'num', text: b.week.runs > 0 ? fmtPct(b.success_rate) : '—' }),
    h('td', { class: 'trend' }, sparkline(trend, `Tendência de horas poupadas de ${b.name} nos últimos ${trend.length} dias`)));
}

function ranking(ov) {
  const withGain = ov.bots.filter((b) => b.week.runs > 0 || minutesOf(b.week) > 0);
  const body = withGain.length === 0
    ? emptyState('Nenhuma execução na semana', 'Inicie um bot em Bots para começar a medir o ganho.')
    : h('div', { class: 'table-wrap' }, h('table', { class: 'table' },
      h('caption', { class: 'sr-only', text: 'Ranking de bots por ganho na semana' }),
      h('thead', null, h('tr', null, ['Bot', 'Ganho', 'Horas', 'Execuções', 'Sucesso', 'Tendência'].map((t, i) => h('th', { scope: 'col', class: i >= 2 && i < 5 ? 'num' : '', text: t })))),
      h('tbody', null, withGain.map(rankingRow))));
  return h('section', { class: 'card' }, h('h2', { text: 'Ranking da semana' }), body);
}

function runningNow() {
  const running = state.bots.filter((b) => b.running);
  const body = running.length === 0
    ? emptyState('Nenhum bot rodando agora')
    : h('ul', { class: 'plain-list' }, running.map((b) => h('li', null,
      h('a', { href: `#/logs?bot=${encodeURIComponent(b.id)}`, text: b.name }),
      h('span', { class: 'muted' }, b.current ? [`iniciado `, timeEl(b.current.started_at), ` · ${fmtInt(b.current.items)} itens`] : ''))));
  return h('section', { class: 'card' }, h('h2', { text: 'Rodando agora' }), body);
}

function insightsCard(ov) {
  const list = ov.insights || [];
  return h('section', { class: 'card' }, h('h2', { text: 'Insights' }),
    list.length === 0 ? emptyState('Tudo certo por aqui', 'Nenhum ponto de atenção no momento.') : h('ul', { class: 'insights' }, list.map((t) => h('li', { text: t }))));
}

// O gráfico é criado uma vez e só atualizado: tooltip, foco e "ver como tabela" sobrevivem.
function chartCard(chart) {
  return h('section', { class: 'card' },
    h('h2', { text: 'Horas poupadas nos últimos 7 dias' }),
    h('p', { class: 'muted small', text: 'Medido vem dos itens informados pelo bot; estimado usa os minutos fixos por execução.' }),
    chart.el);
}

export async function mount(host) {
  const body = h('div', { class: 'page' });
  const foot = h('p', { class: 'muted small foot' });
  const kpiHost = h('div');
  const chartHost = h('div');
  const restHost = h('div');
  let chart = null;
  let built = false;
  host.append(pageHeader('Painel', 'O ganho real dos bots: hoje contra a média dos dias anteriores'), body, foot);

  async function load() {
    if (!built && !body.hasChildNodes()) body.appendChild(loadingState());
    try {
      const [ov, sys, bots] = await Promise.all([api.overview(7), api.system(), api.bots()]);
      setBots(bots);
      setSystem(sys);
      if (!built) {
        chart = hoursChart(ov.days);
        replace(body, kpiHost, chartHost, restHost);
        replace(chartHost, chartCard(chart));
        built = true;
      } else {
        chart.update(ov.days);
      }
      replace(kpiHost, kpiRow(ov));
      replace(restHost, h('div', { class: 'grid-2 grid-wide' }, ranking(ov), h('div', { class: 'stack' }, insightsCard(ov), runningNow())));
      foot.textContent = `${fmtInt(sys.bots)} bots · ${fmtInt(sys.running)} rodando · versão ${sys.version} · no ar há ${fmtUptime(sys.uptime_seconds)} · memória ${fmtDec(sys.memory_mb)} MB`;
    } catch (err) {
      // Com a tela já montada, mantém os dados antigos; o erro só aparece na primeira carga.
      if (!built) replace(body, errorState(err, load));
      else throw err;
    }
  }
  await load();
  const soon = debounce(load, REFRESH_DEBOUNCE_MS);
  return {
    refresh: load,
    onEvent: (evt) => {
      if (evt.type === 'execution' || evt.type === 'chain') soon();
    },
    destroy: () => soon.cancel(),
  };
}
