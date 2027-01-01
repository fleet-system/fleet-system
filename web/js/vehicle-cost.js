// 1.55: تكلفة كل سيارة وتكلفة الكيلو (حساب خالص، مختبر في unit_js). المصروفات من mergeCosts (كل فاتورة مرة واحدة)
export const KINDS = { maintenance: 'الصيانة', oil_change: 'الزيت', tires: 'الكفرات', batteries: 'البطاريات' };
import { kmFromNotes } from './predict.js';
const days = (a, b) => Math.round((Date.parse(b) - Date.parse(a)) / 864e5);
export const MIN_DAYS = 30, MIN_KM = 500;

// نقاط العداد لكل سيارة: العداد الحالي، القراءات، تغيير الزيت، و«الممشى» المكتوب في فواتير الزيت
export function odoPoints({ vehicles = [], readings = [], oil = [], lines = [] }) {
  const points = {};
  const add = (id, d, km) => { if (id && d && km > 0) (points[id] ||= []).push({ date: String(d).slice(0, 10), km: Number(km) }); };
  vehicles.forEach((v) => add(v.id, v.odometer_updated_at, v.odometer));
  readings.forEach((r) => add(r.vehicle_id, r.read_at, r.reading));
  oil.forEach((o) => add(o.vehicle_id, o.change_date, o.odometer));
  lines.filter((c) => c.category === 'oil').forEach((c) => add(c.vehicle_id, c.line_date, kmFromNotes(c.notes) || kmFromNotes(c.description)));
  return points;
}

// المسافة بين أول وآخر قراءة داخل الفترة. قراءة واحدة أو فترة قصيرة أو قراءة غير منطقية = لا يوجد حساب (بدون تخمين)
export function distance(pts, from, to) {
  const p = (pts || []).filter((x) => x.km > 0 && x.date && x.date >= from && x.date <= to).sort((a, b) => a.date.localeCompare(b.date) || a.km - b.km);
  if (p.length < 2) return null;
  const a = p[0], b = p[p.length - 1], km = b.km - a.km, d = days(a.date, b.date);
  if (d < MIN_DAYS || km < MIN_KM || km / d > 1500 || p.some((x, i) => i && x.km < p[i - 1].km)) return null;
  return { km, from: a.date, to: b.date };
}

// expenses: ناتج mergeCosts؛ points: { vehicle_id: [{date, km}] }
export function vehicleCosts({ vehicles, expenses, points = {}, from, to }) {
  const by = new Map(vehicles.map((v) => [v.id, { v, maintenance: 0, oil_change: 0, tires: 0, batteries: 0, total: 0, count: 0, list: [] }]));
  let unlinked = 0;
  for (const x of expenses) {
    if (!KINDS[x.category] || !x.expense_date || x.expense_date < from || x.expense_date > to) continue;
    const r = by.get(x.vehicle_id), t = Number(x.total) || 0;
    if (!r) { unlinked += t; continue; }
    r[x.category] += t; r.total += t; r.count += 1; r.list.push(x);
  }
  const rows = [...by.values()].map((r) => {
    const d = distance(points[r.v.id], from, to);
    // نفس المدة للتكلفة والمسافة: من أول قراءة إلى آخر قراءة
    const spent = d ? r.list.filter((x) => x.expense_date >= d.from && x.expense_date <= d.to).reduce((t, x) => t + (Number(x.total) || 0), 0) : 0;
    return { ...r, dist: d, perKm: d && spent ? spent / d.km : null };
  }).sort((a, b) => b.total - a.total);
  return { rows, unlinked, total: rows.reduce((t, r) => t + r.total, 0) };
}
