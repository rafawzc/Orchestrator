// Formatação em pt-BR: números, moeda, durações e datas relativas.
const nf0 = new Intl.NumberFormat('pt-BR', { maximumFractionDigits: 0 });
const nf1 = new Intl.NumberFormat('pt-BR', { maximumFractionDigits: 1 });
const nf2 = new Intl.NumberFormat('pt-BR', { maximumFractionDigits: 2 });
const money = new Intl.NumberFormat('pt-BR', { style: 'currency', currency: 'BRL' });
const moneyInt = new Intl.NumberFormat('pt-BR', { style: 'currency', currency: 'BRL', maximumFractionDigits: 0 });
const dateTime = new Intl.DateTimeFormat('pt-BR', { day: '2-digit', month: '2-digit', hour: '2-digit', minute: '2-digit' });
const timeOnly = new Intl.DateTimeFormat('pt-BR', { hour: '2-digit', minute: '2-digit', second: '2-digit' });
const weekday = new Intl.DateTimeFormat('pt-BR', { weekday: 'short' });

export const fmtInt = (n) => nf0.format(Number(n) || 0);
export const fmtDec = (n) => nf1.format(Number(n) || 0);
export const fmtDec2 = (n) => nf2.format(Number(n) || 0);
export const fmtMoney = (n) => money.format(Number(n) || 0);
export const fmtMoneyInt = (n) => moneyInt.format(Number(n) || 0);
export const fmtPct = (fraction) => `${nf0.format((Number(fraction) || 0) * 100)}%`;

export function fmtHours(minutes) {
  return `${nf1.format((Number(minutes) || 0) / 60)} h`;
}

// Minutos de forma legível: "45 min" ou "2,5 h".
export function fmtMinutes(minutes) {
  const m = Number(minutes) || 0;
  return m < 60 ? `${nf0.format(m)} min` : fmtHours(m);
}

export function fmtDuration(ms) {
  const total = Math.max(0, Math.round((Number(ms) || 0) / 1000));
  if (total < 60) return `${total} s`;
  const min = Math.floor(total / 60);
  if (min < 60) return `${min} min ${total % 60} s`;
  return `${Math.floor(min / 60)} h ${min % 60} min`;
}

export function fmtUptime(seconds) {
  const s = Math.max(0, Math.floor(Number(seconds) || 0));
  const d = Math.floor(s / 86400);
  const hrs = Math.floor((s % 86400) / 3600);
  const min = Math.floor((s % 3600) / 60);
  if (d > 0) return `${d} d ${hrs} h`;
  if (hrs > 0) return `${hrs} h ${min} min`;
  return `${min} min`;
}

export function fmtBytes(n) {
  const b = Number(n) || 0;
  if (b < 1024) return `${b} B`;
  if (b < 1024 * 1024) return `${nf1.format(b / 1024)} KB`;
  return `${nf1.format(b / 1024 / 1024)} MB`;
}

export const fmtDateTime = (iso) => (iso ? dateTime.format(new Date(iso)) : '—');
export const fmtClock = (iso) => (iso ? timeOnly.format(new Date(iso)) : '');

export function fmtWeekday(dayKey) {
  const [y, m, d] = String(dayKey).split('-').map(Number);
  const label = weekday.format(new Date(y, (m || 1) - 1, d || 1)).replace('.', '');
  return label.charAt(0).toUpperCase() + label.slice(1);
}

export function relTime(iso, now = Date.now()) {
  if (!iso) return '—';
  const diff = Math.round((now - new Date(iso).getTime()) / 1000);
  if (diff < 10) return 'agora';
  if (diff < 60) return `há ${diff} s`;
  if (diff < 3600) return `há ${Math.floor(diff / 60)} min`;
  if (diff < 86400) return `há ${Math.floor(diff / 3600)} h`;
  return `há ${Math.floor(diff / 86400)} d`;
}

// Variação percentual de hoje contra a média; null quando não há base.
export function variation(today, avg) {
  if (!avg) return null;
  return ((today - avg) / avg) * 100;
}
