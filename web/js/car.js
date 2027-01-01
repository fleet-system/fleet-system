// صفحة مستقلة لكل سيارة (1.48): car.html?v=<المعرّف الداخلي>. يفتحها الباركود، للقراءة فقط، بنفس حساب النظام وصلاحياته.
// لا تحمل قوائم النظام. كل ما يُضاف للسيارة (موقع/Excel) يظهر هنا لأنها تقرأ مباشرة من قاعدة البيانات.
import * as api from './api.js';
import { html, raw } from './ui.js';
import { arabizePage } from './parts-ar.js';
import { date, money, num, label, errorText } from './fmt.js';

const root = document.getElementById('car');
arabizePage();
const id = new URLSearchParams(location.search).get('v') || '';
const COST_CAT = { maintenance: 'صيانة', oil: 'زيت', tires: 'كفرات', batteries: 'بطاريات' };
const kv = (rows) => raw(html`<dl class="car-kv">${raw(rows.filter(([, v]) => v != null && v !== '').map(([k, v]) => html`<div><dt>${k}</dt><dd>${v}</dd></div>`).join(''))}</dl>`);
const table = (heads, rows, empty) => (rows.length
  ? raw(html`<div class="car-tbl-wrap"><table class="car-tbl"><thead><tr>${raw(heads.map((h) => html`<th>${h}</th>`).join(''))}</tr></thead><tbody>${raw(rows.map((r) => html`<tr>${raw(r.map((c) => html`<td>${c}</td>`).join(''))}</tr>`).join(''))}</tbody></table></div>`)
  : raw(html`<p class="car-empty">${empty}</p>`));
const d = (x) => (x ? raw(html`<span class="num">${date(x)}</span>`) : '—');
const isIn = (c) => String(c.movement_type || '').includes('استلام');

function loginView() {
  root.innerHTML = html`<form class="car-login"><h1>ملف السيارة</h1><p class="muted">سجّل الدخول بحساب نظام الأسطول لعرض بيانات هذه السيارة.</p>
    <label>البريد الإلكتروني<input name="email" type="email" dir="ltr" autocomplete="username" required></label>
    <label>كلمة المرور<input name="password" type="password" dir="ltr" autocomplete="current-password" required></label>
    <p class="car-err" role="alert" hidden></p><button class="btn btn-primary wide" type="submit">دخول</button></form>`;
  const f = root.querySelector('form'), err = f.querySelector('.car-err');
  f.onsubmit = async (e) => {
    e.preventDefault(); err.hidden = true;
    try { await api.signIn(f.email.value.trim(), f.password.value); await show(); }
    catch (ex) { err.textContent = errorText(ex); err.hidden = false; }
  };
}

async function show() {
  const user = await api.restore().catch(() => null);
  if (!user) return loginView();
  if (!/^[0-9a-f-]{36}$/i.test(id)) { root.innerHTML = html`<div class="car-wrap"><p class="car-empty">رابط غير صحيح.</p></div>`; return; }
  const sens = api.can('view_sensitive');
  const q = (t, extra = {}) => api.get(t, { select: '*', vehicle_id: `eq.${id}`, ...extra }).catch(() => []);
  const [[v], docs, oil, reqs, costs, xcost, cust, maintOld] = await Promise.all([
    api.get('v_vehicles_overview', { select: '*', id: `eq.${id}` }),
    api.get('v_document_status', { select: 'doc_type,expiry_date,days_left,status', owner_type: 'eq.vehicle', owner_id: `eq.${id}` }).catch(() => []),
    q('oil_changes', { deleted_at: 'is.null', order: 'change_date.desc' }),
    q('maintenance_requests', { deleted_at: 'is.null', order: 'request_date.desc' }),
    q('v_expenses', { order: 'expense_date.desc' }),
    q('cost_lines', { is_active: 'is.true', order: 'line_date.desc.nullslast' }),
    sens ? q('personal_custody', { is_active: 'is.true', order: 'entry_date.desc.nullslast' }) : Promise.resolve([]),
    q('maintenance', { deleted_at: 'is.null' }).catch(() => []),
  ]);
  if (!v) { root.innerHTML = html`<div class="car-wrap"><p class="car-empty">السيارة غير موجودة أو لا تملك صلاحية عرضها.</p></div>`; return; }
  document.title = `${v.plate_no} — ملف السيارة`;
  const sum = (a, f = (x) => x.amount) => a.reduce((s, x) => s + Number(f(x) || 0), 0);
  // 1.49: فاتورة عهدة موجودة أيضاً في cost_lines (نفس الرقم والمبلغ) تُعرض وتُحسب مرة واحدة فقط
  const inCost = (c) => c.doc_no && xcost.some((x) => String(x.invoice_no || '').trim() === String(c.doc_no).trim() && Number(x.amount) === Number(c.amount));
  const custOut = cust.filter((c) => !isIn(c) && !inCost(c));
  // 1.51: كل فاتورة مرة واحدة: cost_lines أساس، وسجلات الصيانة/الزيت القديمة تُضاف فقط إن لم يكن رقم فاتورتها في cost_lines، والحوادث من v_expenses
  const invSet = new Set(xcost.map((x) => String(x.invoice_no || '').trim()).filter(Boolean));
  const legacyExtra = [...oil, ...maintOld].filter((r) => !(r.invoice_no && invSet.has(String(r.invoice_no).trim())));
  const total = sum(xcost) + sum(legacyExtra, (r) => r.total) + sum(costs.filter((c) => c.category === 'accident'), (c) => c.total) + sum(custOut);
  const stat = (k, val) => html`<div><span class="muted small">${k}</span><b>${val}</b></div>`;
  root.innerHTML = html`<div class="car-wrap">
    <header class="car-top"><img src="logo-mark.png" alt="" width="46" height="46"><div><h1>${v.plate_no || ''}</h1><small>${[v.make, v.model, v.manufacture_year].filter(Boolean).join(' ')} · ${v.code}</small></div></header>
    <div class="car-sum">${raw(stat('الموقع', v.site_name || '—'))}${raw(stat('السائق/المستخدم', v.current_user_name || v.driver_name || '—'))}${raw(stat('انتهاء التأمين', v.insurance_expiry ? date(v.insurance_expiry) : '—'))}${raw(stat('إجمالي التكاليف', money(total)))}</div>
    <section class="car-sec"><h2>بيانات المركبة</h2>${kv([['الرقم الداخلي', v.code], ['الماركة', v.make], ['الطراز', v.model], ['الموديل', v.manufacture_year], ['رقم الهيكل', v.vin], ['النوع', v.vehicle_type], ['المالك', v.owner_company_name], ['المشروع/الموقع', v.site_name], ['المستخدم الحالي', v.current_user_name], ['السائق', v.driver_name], ['الحالة', label('op_status', v.op_status)], ['العداد', v.current_odometer != null ? `${num(v.current_odometer)} كم` : null]])}</section>
    <section class="car-sec"><h2>الوثائق</h2>${table(['الوثيقة', 'الانتهاء', 'الحالة'], docs.map((x) => [label('doc_type', x.doc_type), d(x.expiry_date), x.days_left == null ? '—' : x.days_left < 0 ? `منتهية منذ ${-x.days_left} يوم` : `باقي ${x.days_left} يوم`]).concat(v.insurance_expiry ? [['التأمين', d(v.insurance_expiry), '']] : []), 'لا توجد وثائق مسجلة.')}</section>
    <section class="car-sec"><h2>تغيير الزيت</h2>${table(['التاريخ', 'العداد'], oil.map((o) => [d(o.change_date), o.odometer != null ? num(o.odometer) : '—']), 'لا توجد سجلات زيت.')}</section>
    <section class="car-sec"><h2>طلبات الصيانة</h2>${table(['الطلب', 'التاريخ', 'العطل', 'الحالة'], reqs.map((r) => [r.request_no, d(r.request_date), r.fault || '—', r.status]), 'لا توجد طلبات صيانة.')}</section>
    <section class="car-sec"><h2>فواتير وتكاليف (صيانة، زيت، كفرات، بطاريات)</h2>${table(['التاريخ', 'النوع', 'البيان', 'رقم الفاتورة', 'المبلغ'], xcost.map((c) => [d(c.line_date), COST_CAT[c.category] || c.category, c.description || '—', c.invoice_no || '—', money(c.amount)]), 'لا توجد فواتير.')}</section>
    ${raw(sens ? html`<section class="car-sec"><h2>فواتير العهدة الشخصية</h2>${table(['التاريخ', 'صاحب العهدة', 'المشروع', 'البيان', 'رقم الفاتورة', 'المبلغ'], custOut.map((c) => [d(c.entry_date), c.holder || 'غير محدد', c.project || 'غير محدد', c.description || '—', c.doc_no || 'غير محدد', money(c.amount)]), 'لا توجد فواتير عهدة لهذه السيارة.')}</section>` : '')}
    <p class="car-foot">تُحدَّث هذه الصفحة تلقائياً من النظام · للقراءة فقط · <a href="index.html#/vehicles/${id}">فتح في نظام الأسطول</a></p></div>`;
}
show().catch((e) => { root.innerHTML = html`<div class="car-wrap"><p class="car-empty">تعذر التحميل: ${errorText(e)}</p></div>`; });
