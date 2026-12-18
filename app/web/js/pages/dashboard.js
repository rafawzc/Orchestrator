// Painel: o ganho real dos bots (hoje x média, 7 dias, ranking, insights, bots rodando).
import { h, replace, debounce, icon } from '../dom.js';
import { api } from '../api.js';
import { state, setBots, setSystem } from '../state.js';
import { fmtInt, fmtDec, fmtHours, fmtMoney, fmtMoneyInt, fmtPct, variation, fmtUptime } from '../format.js';
import { pageHeader, loadingState, errorState, emptyState, gainBadge, timeEl } from '../ui.js';
import { hoursChart, sparkline } from '../charts.js';

const REFRESH_DEBOUNCE_MS = 1500;
const FLAT_BAND = 0.5; // variação (%) tratada como "estável"
const METER_HEADROOM = 1.18;

const minutesOf = (s) => s.minutes_measured + s.minutes_estimated;
const rateOf = (s) => (s.runs > 0 ? s.success / s.runs : 0);

function deltaChip(today, avg, { points = false } = {}) {
  if (points) {
    const diff = (today - avg) * 100;
    if (!avg && !today) return h('span', { class: 'delta flat', text: 'sem base de comparação' });
    const dir = diff > FLAT_BAND ? 'up' : diff < -FLAT_BAND ? 'down' : 'flat';
    return h('span', { class: `delta ${dir}` }, h('span', { 'aria-hidden': 'true', text: dir === 'up' ? '▲' : dir === 'down' ? '▼' : '■' }), `${diff > 0 ? '+' : ''}${fmtInt(diff)} p.p. vs média`);
  }
  const v = variation(today, avg);
  if (v === null) return h('span', { class: 'delta flat', text: 'sem base de comparação' });
  const dir = v > FLAT_BAND ? 'up' : v < -FLAT_BAND ? 'down' : 'flat';
  return h('span', { class: `delta ${dir}` }, h('span', { 'aria-hidden': 'true', text: dir === 'up' ? '▲' : dir === 'down' ? '▼' : '■' }), `${v > 0 ? '+' : ''}${fmtInt(v)}% vs média`);
}

// Barra de hoje contra a média dos dias anteriores: o traço âmbar marca a média.
function meter(todayMin, avgMin) {
  const scale = Math.max(todayMin, avgMin, 1) * METER_HEADROOM;
  const label = `Hoje ${fmtHours(todayMin)}; média dos dias anteriores ${fmtHours(avgMin)}.`;
  return h('div', { class: 'meter', role: 'img', 'aria-label': label, style: { '--w': (todayMin / scale) * 100, '--a': (avgMin / scale) * 100 } },
    h('div', { class: 'meter-track' }, h('div', { class: 'meter-fill' }), avgMin > 0 ? h('div', { class: 'meter-avg' }) : null),
    h('div', { class: 'meter-legend' }, h('span', { text: `Hoje ${fmtHours(todayMin)}` }), h('span', { class: 'meter-avg-label', text: `Média ${fmtHours(avgMin)}` })));
}

function heroStat(label, value, deltaEl) {
  return h('div', { class: 'hero-stat' }, h('dt', { text: label }), h('dd', { text: value }), deltaEl);
}

function moneyBlock(ov, todayMin) {
  if (!(ov.hourly_cost > 0)) {
    return h('div', { class: 'hero-money is-empty' }, h('span', { class: 'eyebrow', text: 'Valor poupado' }),
      h('p', { class: 'muted', text: 'Informe o custo da hora para ver quanto isso vale em reais.' }),
      h('a', { class: 'btn', href: '#/sistema', text: 'Definir valor da hora' }));
  }
  return h('div', { class: 'hero-money' },
    h('span', { class: 'eyebrow', text: 'Valor poupado hoje' }),
    h('p', { class: 'money-num', 'aria-label': fmtMoney((todayMin / 60) * ov.hourly_cost) }, fmtMoneyInt((todayMin / 60) * ov.hourly_cost)),
    h('p', { class: 'muted small' }, `Semana: ${fmtMoney((minutesOf(ov.week) / 60) * ov.hourly_cost)}`));
}

function hero(ov, enter) {
  const t = ov.today;
  const p = ov.previous_avg;
  const todayMin = minutesOf(t);
  return h('section', { class: enter ? 'card hero enter' : 'card hero', 'aria-label': 'Ganho de hoje' },
    h('div', { class: 'hero-main' },
      h('span', { class: 'eyebrow', text: 'Hoje · tempo poupado' }),
      h('p', { class: 'hero-figure', 'aria-label': fmtHours(todayMin) }, h('span', { class: 'hero-num', text: fmtDec(todayMin / 60) }), h('span', { class: 'hero-unit', text: 'h' })),
      h('div', { class: 'hero-compare' }, deltaChip(todayMin, minutesOf(p)), h('span', { class: 'muted small', text: `Semana: ${fmtHours(minutesOf(ov.week))}` })),
      meter(todayMin, minutesOf(p))),
    moneyBlock(ov, todayMin),
    h('dl', { class: 'hero-stats' },
      heroStat('Itens processados', fmtInt(t.items), deltaChip(t.items, p.items)),
      heroStat('Execuções', fmtInt(t.runs), deltaChip(t.runs, p.runs)),
      heroStat('Taxa de sucesso', t.runs > 0 ? fmtPct(rateOf(t)) : '—', t.runs > 0 ? deltaChip(rateOf(t), rateOf(p), { points: true }) : h('span', { class: 'delta flat', text: 'sem execuções hoje' }))));
}

// O cartão do gráfico é montado uma vez: só os totais e o SVG mudam, e o foco/tooltip sobrevivem.
function chartCard(chart) {
  const totals = h('p', { class: 'chart-totals' });
  const el = h('section', { class: 'card chart-card' },
    h('div', { class: 'chart-title' },
      h('div', null, h('h2', { text: 'Horas poupadas nos últimos 7 dias' }),
        h('p', { class: 'muted small', text: 'Medido vem dos itens informados pelo bot; estimado usa os minutos fixos por execução.' })),
      totals),
    chart.el);
  const setTotals = (ov) => {
    const { minutes_measured: measured, minutes_estimated: estimated } = ov.week;
    replace(totals, h('b', { text: fmtHours(measured + estimated) }), h('span', { class: 'muted small', text: `${fmtHours(measured)} medido · ${fmtHours(estimated)} estimado` }));
  };
  return { el, setTotals };
}

function rankingRow(b, maxMinutes) {
  const trend = b.trend || [];
  const scale = Math.max(maxMinutes, 1);
  return h('tr', null,
    h('th', { scope: 'row' }, h('a', { href: `#/bots`, text: b.name })),
    h('td', null, gainBadge(b.gain_mode)),
    h('td', { class: 'bar-col' }, h('div', { class: 'bar-cell' },
      h('span', { class: 'hbar', 'aria-hidden': 'true' },
        h('span', { class: 'hbar-m', style: { '--w': (b.week.minutes_measured / scale) * 100 } }),
        h('span', { class: 'hbar-e', style: { '--w': (b.week.minutes_estimated / scale) * 100 } })),
      h('span', { class: 'hbar-val', text: fmtHours(minutesOf(b.week)) }))),
    h('td', { class: 'num', text: fmtInt(b.week.runs) }),
    h('td', { class: 'num', text: b.week.runs > 0 ? fmtPct(b.success_rate) : '—' }),
    h('td', { class: 'trend' }, sparkline(trend, `Tendência de horas poupadas de ${b.name} nos últimos ${trend.length} dias`)));
}

function ranking(ov) {
  const withGain = ov.bots.filter((b) => b.week.runs > 0 || minutesOf(b.week) > 0).sort((a, b) => minutesOf(b.week) - minutesOf(a.week));
  const maxMinutes = Math.max(...withGain.map((b) => minutesOf(b.week)), 0);
  const body = withGain.length === 0
    ? emptyState('Nenhuma execução na semana', 'Inicie um bot em Bots para começar a medir o ganho.', 'bots')
    : h('div', { class: 'table-wrap' }, h('table', { class: 'table ranking' },
      h('caption', { class: 'sr-only', text: 'Ranking de bots por ganho na semana' }),
      h('thead', null, h('tr', null, ['Bot', 'Ganho', 'Horas na semana', 'Execuções', 'Sucesso', 'Tendência'].map((t, i) => h('th', { scope: 'col', class: i === 3 || i === 4 ? 'num' : '', text: t })))),
      h('tbody', null, withGain.map((b) => rankingRow(b, maxMinutes)))));
  return h('section', { class: 'card' }, h('h2', { text: 'Ranking da semana' }), body);
}

function runningNow() {
  const running = state.bots.filter((b) => b.running);
  const body = running.length === 0
    ? emptyState('Nenhum bot rodando agora', null, 'play')
    : h('ul', { class: 'plain-list live-list' }, running.map((b) => h('li', null,
      h('span', { class: 'live-name' }, h('span', { class: 'live-dot', 'aria-hidden': 'true' }), h('a', { href: `#/logs?bot=${encodeURIComponent(b.id)}`, text: b.name })),
      h('span', { class: 'muted small' }, b.current ? [timeEl(b.current.started_at), ` · ${fmtInt(b.current.items)} itens`] : ''))));
  return h('section', { class: 'card' }, h('h2', { text: 'Rodando agora' }), body);
}

function insightsCard(ov) {
  const list = ov.insights || [];
  return h('section', { class: 'card' }, h('h2', { text: 'Insights' }),
    list.length === 0 ? emptyState('Tudo certo por aqui', 'Nenhum ponto de atenção no momento.', 'check')
      : h('ul', { class: 'insights' }, list.map((t) => h('li', null, icon('warning', 16), h('span', { text: t })))));
}

export async function mount(host) {
  const body = h('div', { class: 'page' });
  const foot = h('p', { class: 'foot' });
  const heroHost = h('div');
  const chartHost = h('div');
  const sideHost = h('div', { class: 'stack' });
  const rankHost = h('div');
  let chart = null;
  let chartView = null;
  let built = false;
  host.append(pageHeader('Painel', 'O ganho real dos bots: hoje contra a média dos dias anteriores'), body, foot);

  async function load() {
    if (!built && !body.hasChildNodes()) body.appendChild(loadingState());
    try {
      const [ov, sys, bots] = await Promise.all([api.overview(7), api.system(), api.bots()]);
      setBots(bots);
      setSystem(sys);
      const avgHours = minutesOf(ov.previous_avg) / 60;
      if (!built) {
        chart = hoursChart(ov.days, avgHours);
        chartView = chartCard(chart);
        replace(chartHost, chartView.el);
        replace(body, heroHost, h('div', { class: 'dash-grid' }, chartHost, sideHost), rankHost);
      } else {
        chart.update(ov.days, avgHours);
      }
      replace(heroHost, hero(ov, !built));
      chartView.setTotals(ov);
      replace(sideHost, insightsCard(ov), runningNow());
      replace(rankHost, ranking(ov));
      built = true;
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
