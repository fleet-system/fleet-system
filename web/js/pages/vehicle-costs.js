// 1.55: «تكلفة كل سيارة» (#/vehicle-costs): الصيانة والزيت والكفرات والبطاريات لكل سيارة في الفترة، وتكلفة الكيلو إن توفرت قراءات العداد. قراءة فقط.
import * as api from '../api.js';
import { html, raw } from '../ui.js';
import { num, date, todayISO } from '../fmt.js';
import { mergeCosts } from '../cost-merge.js';
import { kmFromNotes } from '../predict.js';
import { vehicleCosts, KINDS, MIN_DAYS, MIN_KM } from '../vehicle-cost.js';
import { csvDownload } from '../listpage.js';

const st = { from: '', to: '' };
export async function renderVehicleCosts(el) {
  const today = todayISO();
  st.to ||= today; st.from ||= `${Number(today.slice(0, 4)) - 1}${today.slice(4)}`.replace(/02-29$/, '02-28');
  const [vehicles, vx, oil, maint, lines, readings] = await Promise.all([
    api.get('vehicles', { select: 'id,code,plate_no,make,model,odometer,odometer_updated_at', deleted_at: 'is.null' }),
    api.get('v_expenses', { select: '*' }),
    api.get('oil_changes', { select: 'id,invoice_no,vehicle_id,change_date,odometer', deleted_at: 'is.null' }),
    api.get('maintenance', { select: 'id,invoice_no', deleted_at: 'is.null' }),
    api.get('cost_lines', { select: '*', is_active: 'is.true' }),
    api.get('odometer_readings', { select: 'vehicle_id,reading,read_at' }),
  ]);
  const expenses = mergeCosts(vx, oil.concat(maint), lines);
  const points = {};
  const add = (id, d, km) => { if (id && d && km > 0) (points[id] ||= []).push({ date: String(d).slice(0, 10), km: Number(km) }); };
  vehicles.forEach((v) => add(v.id, v.odometer_updated_at, v.odometer));
  readings.forEach((r) => add(r.vehicle_id, r.read_at, r.reading));
  oil.forEach((o) => add(o.vehicle_id, o.change_date, o.odometer));
  lines.filter((c) => c.category === 'oil').forEach((c) => add(c.vehicle_id, c.line_date, kmFromNotes(c.notes) || kmFromNotes(c.description)));

  let shown = [];
  const draw = () => {
    const { rows, unlinked, total } = vehicleCosts({ vehicles, expenses, points, from: st.from, to: st.to });
    shown = rows.filter((r) => r.total > 0);
    const sum = (k) => shown.reduce((t, r) => t + r[k], 0);
    const max = shown[0]?.total || 1;
    el.querySelector('[data-vc]').innerHTML = html`
      <section class="cost-kpis">
        <div class="panel cost-kpi total"><span>الإجمالي</span><b class="num" data-vc-total>${num(total, 2)}</b><small>ر.س · <span class="num">${shown.length}</span> سيارة</small></div>
        ${raw(Object.entries(KINDS).map(([k, t]) => html`<div class="panel cost-kpi"><span>${t}</span><b class="num">${num(sum(k), 2)}</b><small>ر.س</small></div>`).join(''))}
      </section>
      ${raw(shown.length ? html`<div class="table-wrap"><table class="rtable"><thead><tr><th>السيارة</th><th>الصيانة</th><th>الزيت</th><th>الكفرات</th><th>البطاريات</th><th>الإجمالي</th><th>المسافة</th><th>تكلفة الكيلو</th></tr></thead><tbody>
        ${raw(shown.map((r) => html`<tr data-vc-row><td data-l="السيارة"><a class="plate" href="#/vehicles/${r.v.id}?tab=costs">${r.v.plate_no || r.v.code}</a> <small class="muted">${[r.v.make, r.v.model].filter(Boolean).join(' ')}</small></td>
          ${raw(Object.entries(KINDS).map(([k, t]) => html`<td data-l="${t}" class="num">${r[k] ? num(r[k], 2) : '—'}</td>`).join(''))}
          <td data-l="الإجمالي" class="num strong">${num(r.total, 2)}<span class="vc-bar" aria-hidden="true"><i style="width:${(r.total / max * 100).toFixed(1)}%"></i></span></td>
          <td data-l="المسافة">${raw(r.dist ? html`<span class="num">${num(r.dist.km)}</span> كم` : '<span class="muted small">قراءات غير كافية</span>')}</td>
          <td data-l="تكلفة الكيلو">${raw(r.perKm ? html`<b class="num">${num(r.perKm, 2)}</b> ر.س` : '—')}</td></tr>`).join(''))}</tbody></table></div>`
        : '<div class="empty soft"><p>لا توجد مصروفات مرتبطة بسيارات في هذه الفترة.</p></div>')}
      ${raw(unlinked ? html`<p class="muted note">فواتير غير مرتبطة بسيارة في هذه الفترة: <b class="num">${num(unlinked, 2)}</b> ر.س (غير محسوبة في الجدول).</p>` : '')}`;
  };
  el.innerHTML = html`
    <div class="page-head row"><div><h1>تكلفة كل سيارة</h1><p class="muted">كل فاتورة محسوبة مرة واحدة. تكلفة الكيلو تظهر فقط للسيارة التي لها قراءتا عداد بينهما <span class="num">${MIN_DAYS}</span> يوماً و<span class="num">${num(MIN_KM)}</span> كم على الأقل.</p></div>
      <div class="head-actions"><button class="btn btn-ghost" data-vc-csv>تنزيل الجدول</button><button class="btn btn-ghost" data-vc-print>طباعة</button></div></div>
    <form class="filters wide-filters" onsubmit="return false">
      <label><span>من تاريخ</span><input type="date" name="from" value="${st.from}"></label>
      <label><span>إلى تاريخ</span><input type="date" name="to" value="${st.to}"></label></form>
    <div data-vc></div>`;
  draw();
  el.querySelector('form').addEventListener('change', (e) => { if (e.target.value) { st[e.target.name] = e.target.value; draw(); } });
  el.querySelector('[data-vc-print]').onclick = () => window.print();
  el.querySelector('[data-vc-csv]').onclick = () => csvDownload({ title: 'تكلفة كل سيارة', columns: [['السيارة', (r) => r.v.plate_no || r.v.code], ...Object.entries(KINDS).map(([k, t]) => [t, (r) => r[k].toFixed(2)]),
    ['الإجمالي', (r) => r.total.toFixed(2)], ['المسافة كم', (r) => (r.dist ? String(r.dist.km) : '')], ['تكلفة الكيلو', (r) => (r.perKm ? r.perKm.toFixed(2) : '')]] }, shown);
}
