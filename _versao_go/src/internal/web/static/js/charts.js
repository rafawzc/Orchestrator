// Gráficos em SVG feitos à mão (sem biblioteca). Cores vêm de variáveis CSS (--series-*).
import { h, svg, replace } from './dom.js';
import { fmtDec, fmtWeekday, fmtMinutes } from './format.js';

const W = 640;
const H = 240;
const M = { left: 40, right: 8, top: 16, bottom: 28 };
const RADIUS = 4;
const SEGMENT_GAP = 2;
const MAX_BAR = 44;

// Barra com cantos arredondados só no topo, ancorada na base.
function topRounded(x, y, w, hgt) {
  const r = Math.min(RADIUS, w / 2, hgt);
  return `M${x},${y + hgt}V${y + r}Q${x},${y} ${x + r},${y}H${x + w - r}Q${x + w},${y} ${x + w},${y + r}V${y + hgt}Z`;
}

function niceMax(value) {
  if (value <= 0) return 1;
  const exp = Math.pow(10, Math.floor(Math.log10(value)));
  const f = value / exp;
  const nice = f <= 1 ? 1 : f <= 2 ? 2 : f <= 5 ? 5 : 10;
  return nice * exp;
}

function dayRow(day) {
  const measured = day.minutes_measured / 60;
  const estimated = day.minutes_estimated / 60;
  return { key: day.day, measured, estimated, total: measured + estimated };
}

function legend() {
  const measured = svg('svg', { width: 12, height: 12, class: 'legend-swatch', 'aria-hidden': 'true' }, svg('rect', { width: 12, height: 12, rx: 3, class: 'bar-measured' }));
  const estimated = svg('svg', { width: 12, height: 12, class: 'legend-swatch', 'aria-hidden': 'true' },
    svg('defs', null, svg('pattern', { id: 'hatch-leg', width: 6, height: 6, patternUnits: 'userSpaceOnUse', patternTransform: 'rotate(45)' },
      svg('rect', { width: 6, height: 6, class: 'hatch-bg' }), svg('line', { x1: 0, y1: 0, x2: 0, y2: 6, class: 'hatch-line', 'stroke-width': 3 }))),
    svg('rect', { width: 12, height: 12, rx: 3, fill: 'url(#hatch-leg)' }));
  return h('ul', { class: 'legend' }, h('li', null, measured, 'Medido (itens × minutos por item)'), h('li', null, estimated, 'Estimado (minutos por execução)'));
}

function dataTable(rows) {
  return h('table', { class: 'table compact' },
    h('caption', { class: 'sr-only', text: 'Horas poupadas por dia' }),
    h('thead', null, h('tr', null, ['Dia', 'Medido', 'Estimado', 'Total'].map((t) => h('th', { scope: 'col', text: t })))),
    h('tbody', null, rows.map((r) => h('tr', null,
      h('th', { scope: 'row', text: fmtWeekday(r.key) }),
      h('td', { text: `${fmtDec(r.measured)} h` }),
      h('td', { text: `${fmtDec(r.estimated)} h` }),
      h('td', { text: `${fmtDec(r.total)} h` })))));
}

// Constrói só o SVG + tooltip (a parte que depende dos dados).
function buildPlot(rows) {
  const plot = h('div', { class: 'chart-plot' });
  const top = niceMax(Math.max(...rows.map((r) => r.total), 0));
  const plotW = W - M.left - M.right;
  const plotH = H - M.top - M.bottom;
  const band = plotW / Math.max(rows.length, 1);
  const barW = Math.min(MAX_BAR, band * 0.55);
  const yOf = (v) => M.top + plotH - (v / top) * plotH;
  const peak = rows.reduce((best, r, i) => (r.total > rows[best].total ? i : best), 0);

  const tip = h('div', { class: 'chart-tip', role: 'presentation', hidden: true });
  const chart = svg('svg', { viewBox: `0 0 ${W} ${H}`, class: 'chart', role: 'img', 'aria-label': 'Gráfico de barras: horas poupadas por dia nos últimos 7 dias, separando medido e estimado. A tabela abaixo traz os mesmos números.' });
  chart.appendChild(svg('defs', null, svg('pattern', { id: 'hatch-est', width: 6, height: 6, patternUnits: 'userSpaceOnUse', patternTransform: 'rotate(45)' },
    svg('rect', { width: 6, height: 6, class: 'hatch-bg' }), svg('line', { x1: 0, y1: 0, x2: 0, y2: 6, class: 'hatch-line', 'stroke-width': 3 }))));

  for (let i = 0; i <= 4; i++) {
    const v = (top / 4) * i;
    chart.append(
      svg('line', { x1: M.left, x2: W - M.right, y1: yOf(v), y2: yOf(v), class: 'grid-line' }),
      svg('text', { x: M.left - 6, y: yOf(v) + 4, class: 'axis-text', 'text-anchor': 'end', text: fmtDec(v) }));
  }

  const showTip = (i, node) => {
    const r = rows[i];
    replace(tip,
      h('strong', { text: fmtWeekday(r.key) }),
      h('div', { text: `Medido: ${fmtMinutes(r.measured * 60)}` }),
      h('div', { text: `Estimado: ${fmtMinutes(r.estimated * 60)}` }),
      h('div', { text: `Total: ${fmtMinutes(r.total * 60)}` }));
    tip.hidden = false;
    const scale = chart.clientWidth / W;
    const cx = (M.left + band * i + band / 2) * scale;
    tip.style.left = `${Math.min(Math.max(cx, 70), chart.clientWidth - 70)}px`;
    tip.style.top = `${Math.max(yOf(r.total) * scale - 8, 4)}px`;
    node.classList.add('is-active');
  };
  const hideTip = (node) => {
    tip.hidden = true;
    node.classList.remove('is-active');
  };

  rows.forEach((r, i) => {
    const x = M.left + band * i + (band - barW) / 2;
    const hMeasured = (r.measured / top) * plotH;
    const hEstimated = (r.estimated / top) * plotH;
    const group = svg('g', { class: 'bar-group' });
    const topIsEstimated = hEstimated > 0;
    if (hMeasured > 0) {
      const gap = topIsEstimated ? SEGMENT_GAP : 0;
      const p = svg('path', { class: 'bar-measured', d: topIsEstimated ? `M${x},${yOf(r.measured)}h${barW}v${Math.max(hMeasured - gap, 0)}h${-barW}z` : topRounded(x, yOf(r.measured), barW, hMeasured) });
      group.appendChild(p);
    }
    if (hEstimated > 0) {
      const bottom = yOf(r.measured) - (hMeasured > 0 ? SEGMENT_GAP : 0);
      group.appendChild(svg('path', { class: 'bar-estimated', d: topRounded(x, bottom - hEstimated, barW, hEstimated) }));
    }
    const isToday = i === rows.length - 1;
    chart.appendChild(group);
    chart.appendChild(svg('text', { x: x + barW / 2, y: H - 8, class: `axis-text ${isToday ? 'axis-strong' : ''}`, 'text-anchor': 'middle', text: isToday ? 'Hoje' : fmtWeekday(r.key) }));
    if (r.total > 0 && (i === peak || isToday)) {
      chart.appendChild(svg('text', { x: x + barW / 2, y: yOf(r.total) - 6, class: 'value-text', 'text-anchor': 'middle', text: `${fmtDec(r.total)} h` }));
    }
    const hit = svg('rect', { 'data-i': i, x: M.left + band * i, y: M.top, width: band, height: plotH, class: 'hit', tabindex: 0, role: 'img', 'aria-label': `${fmtWeekday(r.key)}: ${fmtDec(r.total)} horas (medido ${fmtDec(r.measured)}, estimado ${fmtDec(r.estimated)})` });
    hit.addEventListener('mouseenter', () => showTip(i, group));
    hit.addEventListener('focus', () => showTip(i, group));
    hit.addEventListener('mouseleave', () => hideTip(group));
    hit.addEventListener('blur', () => hideTip(group));
    chart.appendChild(hit);
  });
  chart.appendChild(svg('line', { x1: M.left, x2: W - M.right, y1: yOf(0), y2: yOf(0), class: 'axis-line' }));

  plot.append(chart, tip);
  return plot;
}

// Gráfico de horas por dia. Retorna { el, update(days) }: update troca o SVG só se os
// dados mudaram e preserva o botão "ver como tabela" e o foco numa barra.
export function hoursChart(days) {
  const wrap = h('div', { class: 'chart-wrap' });
  const table = h('div', { hidden: true });
  const toggle = h('button', { class: 'btn btn-ghost', type: 'button', 'aria-expanded': 'false', text: 'Ver como tabela' });
  let plot = null;
  let signature = '';
  toggle.addEventListener('click', () => {
    const open = table.hidden;
    table.hidden = !open;
    plot.hidden = open;
    toggle.setAttribute('aria-expanded', String(open));
    toggle.textContent = open ? 'Ver como gráfico' : 'Ver como tabela';
  });
  const slot = h('div');
  wrap.append(h('div', { class: 'chart-head' }, legend(), toggle), slot, table);

  function update(nextDays) {
    const next = JSON.stringify(nextDays);
    if (next === signature) return;
    signature = next;
    const rows = nextDays.map(dayRow);
    const focused = plot && plot.contains(document.activeElement) ? document.activeElement.getAttribute('data-i') : null;
    const hidden = plot ? plot.hidden : false;
    plot = buildPlot(rows);
    plot.hidden = hidden;
    replace(slot, plot);
    replace(table, dataTable(rows));
    if (focused !== null) {
      const hit = plot.querySelector(`[data-i="${focused}"]`);
      if (hit) hit.focus({ preventScroll: true });
    }
  }
  update(days);
  return { el: wrap, update };
}

export function sparkline(values, label) {
  const w = 96;
  const hgt = 28;
  const pad = 4;
  const max = Math.max(...values, 0);
  const step = values.length > 1 ? (w - pad * 2) / (values.length - 1) : 0;
  const pts = values.map((v, i) => [pad + i * step, hgt - pad - (max > 0 ? (v / max) * (hgt - pad * 2) : 0)]);
  const last = pts[pts.length - 1] || [pad, hgt - pad];
  return svg('svg', { viewBox: `0 0 ${w} ${hgt}`, width: w, height: hgt, class: 'spark', role: 'img', 'aria-label': label },
    svg('polyline', { points: pts.map((p) => p.join(',')).join(' '), class: 'spark-line', fill: 'none', 'stroke-width': 2, 'stroke-linejoin': 'round', 'stroke-linecap': 'round' }),
    svg('circle', { cx: last[0], cy: last[1], r: 3, class: 'spark-dot' }));
}
