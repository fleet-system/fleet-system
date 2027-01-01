// 1.57: أعلى صفحة السيارة (بأسلوب OdoDash): العداد، الباقي على الزيت، تكلفة الكيلو، ومصروف آخر ستة أشهر. قراءة فقط.
import { html, raw } from './ui.js';
import { num, date, todayISO } from './fmt.js';
import { mergeCosts } from './cost-merge.js';
import { vehicleCosts, odoPoints, KINDS } from './vehicle-cost.js';

// حساب خالص (مختبر في unit_js)
export function heroModel({ v, odo = [], oil = [], maint = [], costs = [], lines = [], today }) {
  const from = `${Number(today.slice(0, 4)) - 1}${today.slice(4)}`.replace(/02-29$/, '02-28');
  const expenses = mergeCosts(costs, oil.concat(maint), lines);
  const [row] = vehicleCosts({ vehicles: [v], expenses, points: odoPoints({ vehicles: [v], readings: odo, oil, lines }), from, to: today }).rows;
  const y = Number(today.slice(0, 4)), m = Number(today.slice(5, 7));
  const months = [5, 4, 3, 2, 1, 0].map((i) => { const k = y * 12 + m - 1 - i; return `${Math.floor(k / 12)}-${String((k % 12) + 1).padStart(2, '0')}`; })
    .map((key) => ({ key, total: expenses.filter((x) => KINDS[x.category] && x.expense_date?.slice(0, 7) === key && x.expense_date <= today).reduce((t, x) => t + (Number(x.total) || 0), 0) }));
  const left = v.oil_remaining_km == null ? null : Number(v.oil_remaining_km);
  const step = Number(v.oil_next_odometer) - Number(oil[0]?.odometer);
  return { year: row.total, perKm: row.perKm, km: row.dist?.km || null, months, left, oilPct: left == null || !(step > 0) ? null : Math.max(0, Math.min(100, (left / step) * 100)) };
}

export function vehicleHero(src) {
  const today = todayISO(), { v } = src, h = heroModel({ ...src, today });
  const o = Number(v.odometer) || 0, digits = String(Math.trunc(o)).padStart(6, '0');
  const lead = digits.length - String(Math.trunc(o)).length;
  const max = Math.max(...h.months.map((x) => x.total), 1);
  const tone = h.left == null ? '' : h.left < 0 ? 'bad' : h.left <= 1000 ? 'warn' : 'ok';
  const last = v.odometer_updated_at || src.odo[0]?.read_at;
  return html`<section class="vhero" aria-label="ملخص السيارة">
    <div class="vh-tile">
      <span class="vh-name">العداد</span>
      ${raw(o ? html`<span class="vh-odo" dir="ltr" role="img" aria-label="${num(o)} كم">${raw([...digits].map((c, i) => html`<i class="${i < lead ? 'zero' : ''}">${c}</i>`).join(''))}<small>كم</small></span>
      <span class="vh-note">${raw(last ? html`آخر تحديث <span class="num">${date(last)}</span>` : 'بدون تاريخ تحديث')}</span>` : '<b class="vh-none">غير مسجل</b><span class="vh-note">سجّل القراءة من «تحديث العداد»</span>')}
    </div>
    <div class="vh-tile">
      <span class="vh-name">الباقي على الزيت</span>
      ${raw(h.left == null ? '<b class="vh-none">لا يوجد سجل</b><span class="vh-note">أضف آخر تغيير زيت ليظهر الباقي</span>' : html`<b class="vh-val ${tone}"><span class="num">${num(Math.abs(h.left))}</span> <small>${h.left < 0 ? 'كم متأخر' : 'كم'}</small></b>
      <span class="vh-bar ${tone}" aria-hidden="true"><i style="inline-size:${h.left < 0 ? 100 : h.oilPct ?? 0}%"></i></span>
      <span class="vh-note">الموعد عند <span class="num">${num(v.oil_next_odometer)}</span> كم</span>`)}
    </div>
    <div class="vh-tile">
      <span class="vh-name">تكلفة الكيلو</span>
      ${raw(h.perKm ? html`<b class="vh-val"><span class="num">${num(h.perKm, 2)}</span> <small>ر.س</small></b><span class="vh-note">على <span class="num">${num(h.km)}</span> كم خلال سنة</span>`
        : '<b class="vh-none">غير متوفرة</b><span class="vh-note">تحتاج قراءتي عداد بينهما 30 يوماً و500 كم</span>')}
    </div>
    <div class="vh-tile">
      <span class="vh-name">مصروف آخر سنة</span>
      <b class="vh-val"><span class="num">${num(h.year, 0)}</span> <small>ر.س</small></b>
      <span class="vh-months" role="img" aria-label="مصروف آخر ستة أشهر: ${h.months.map((x) => `${x.key.replace('-', '/')}: ${num(x.total, 0)}`).join('، ')}">${raw(h.months.map((x, i) => html`<span><i class="${i === 5 ? 'now' : ''}" style="block-size:${x.total ? Math.max(8, Math.round((x.total / max) * 100)) : 3}%"></i><em class="num">${x.key.slice(5)}</em></span>`).join(''))}</span>
    </div>
  </section>`;
}
