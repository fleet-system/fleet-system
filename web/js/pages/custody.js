// 1.43: «العهدة الشخصية»: حركات ورقة عهدة_شخصية (جدول personal_custody) للقراءة فقط، مع فلاتر ومجاميع لكل عهدة.
// بيانات مالية: الصفحة لمن عنده view_sensitive فقط. الصرف = movement_type «صرف»، والاستلام = «استلام عهدة».
import { arText } from '../parts-ar.js';
import * as api from '../api.js';
import { html, raw } from '../ui.js';
import { num, money, date, errorText, todayISO } from '../fmt.js';
import { openForm, confirmBox, saved } from '../form.js';

const norm = (s) => String(s || '').replace(/[أإآ]/g, 'ا').replace(/ة/g, 'ه').replace(/ى/g, 'ي').toLowerCase();
export const isReceipt = (r) => String(r.movement_type || '').includes('استلام');
export function totals(rows) {
  const t = { out: 0, inn: 0 };
  for (const r of rows) { if (isReceipt(r)) t.inn += Number(r.amount || 0); else t.out += Number(r.amount || 0); }
  const c = (x) => Math.round(x * 100) / 100;
  return { out: c(t.out), inn: c(t.inn), bal: c(t.inn - t.out) };
}
export function byHolder(rows) {
  const m = new Map();
  for (const r of rows) { const k = r.holder || 'غير محدد'; if (!m.has(k)) m.set(k, []); m.get(k).push(r); }
  return [...m.entries()].map(([k, rr]) => ({ k, n: rr.length, ...totals(rr) })).sort((a, b) => b.out - a.out);
}
// 1.45: إضافة فاتورة عهدة من الموقع = طلب ينتظر اعتماد المدير، وبعد الاعتماد يدخل personal_custody (Excel يبقى المصدر).
export const UNSPEC = 'غير محدد';
export const reqLabel = { pending: 'بانتظار الاعتماد', approved: 'معتمد', rejected: 'مرفوض' };
export function missingFields(v) {
  const m = [];
  if (!String(v.invoice_no || '').trim()) m.push('رقم الفاتورة');
  if (!String(v.holder || '').trim()) m.push('صاحب العهدة');
  if (!String(v.project || '').trim()) m.push('المشروع');
  return m;
}
export async function addInvoiceForm(all) {
  const uniq = (k) => [...new Set(all.map((r) => r[k]).filter((x) => x && x !== UNSPEC))].sort();
  return openForm({
    title: 'إضافة فاتورة عهدة', submitText: 'إرسال للاعتماد', wide: true,
    intro: 'تُحفظ الفاتورة كطلب <b>بانتظار اعتماد المدير</b>، وبعد الاعتماد تدخل جدول العهدة الشخصية. أي حقل تتركه فارغاً يُحفظ «غير محدد». اللوحة فقط إذا كانت الفاتورة لسيارة.',
    fields: [
      { name: 'entry_date', label: 'التاريخ', type: 'date', required: true },
      { name: 'invoice_no', label: 'رقم الفاتورة', dir: 'ltr' },
      { name: 'holder', label: 'صاحب العهدة', help: 'الموجودون: ' + (uniq('holder').join('، ') || '—') },
      { name: 'project', label: 'المشروع', help: 'الموجودة: ' + (uniq('project').join('، ') || '—') },
      { name: 'plate_text', label: 'رقم اللوحة (إن كانت لسيارة)' },
      { name: 'amount', label: 'المبلغ (ر.س)', required: true, dir: 'ltr' },
      { name: 'kind', label: 'الحركة', type: 'select', required: true, placeholder: false, options: [['out', 'صرف'], ['in', 'استلام عهدة']] },
      { name: 'description', label: 'البيان', full: true },
      { name: 'notes', label: 'ملاحظات', type: 'textarea', rows: 2, full: true },
    ],
    values: { entry_date: todayISO(), kind: 'out' },
    onSubmit: async (v) => {
      const amount = Number(String(v.amount).replace(/[,\s]/g, '').replace(/[٠-٩]/g, (d) => '٠١٢٣٤٥٦٧٨٩'.indexOf(d)));
      return api.rpc('custody_request_add', { p_date: v.entry_date, p_invoice_no: v.invoice_no || null, p_holder: v.holder || null, p_project: v.project || null,
        p_plate: v.plate_text || null, p_description: v.description || null, p_amount: amount, p_kind: v.kind || 'out', p_notes: v.notes || null });
    },
  });
}
const st = { holder: '', project: '', plate: '', type: '', from: '', to: '', q: '' };

// 1.61: تفاصيل الحركة كاملة عند الضغط على الصف
export function detailPairs(r) {
  const v = (x) => (x == null || x === '' ? '—' : x);
  return [['رقم الحركة', v(r.seq_no)], ['رقم العهدة', v(r.custody_no)], ['التاريخ', date(r.entry_date)], ['صاحب العهدة', v(r.holder)], ['المشروع', v(r.project)],
    ['اللوحة', v(r.plate_text)], ['البيان', v(r.description)], ['الحركة', v(r.movement_type)], ['المبلغ', money(r.amount)], ['رقم الفاتورة', v(r.doc_no)],
    ['التسجيل', v(r.registered)], ['الرصيد بعد الحركة', r.balance_after == null ? '—' : money(r.balance_after)], ['ملاحظات', v(r.notes)], ['صف Excel', v(r.source_row)]];
}
export function showDetail(r) {
  const dl = html`<dl class="dl">${raw(detailPairs(r).map(([k, x]) => html`<div><dt>${k}</dt><dd data-cu-d="${k}">${x}</dd></div>`).join(''))}</dl>`;
  return confirmBox(dl, { title: 'تفاصيل الحركة', okText: 'إغلاق', cancelText: 'رجوع' });
}

export async function renderCustody(el) {
  el.innerHTML = '<div class="loading">جارٍ التحميل…</div>';
  let all, reqs = [];
  const load = async () => {
    all = await api.get('personal_custody', { select: '*', is_active: 'is.true', order: 'entry_date.desc.nullslast,source_row.desc' });
    try { reqs = await api.get('custody_invoice_requests', { select: '*', is_active: 'is.true', order: 'created_at.desc' }); } catch { reqs = []; }
  };
  try { await load(); } catch (e) { el.innerHTML = html`<div class="form-error">${errorText(e)}</div>`; return; }
  const isAdmin = !!(api.currentUser() && api.currentUser().is_admin);
  const canAdd = api.can('create');
  const uniq = (k) => [...new Set(all.map((r) => r[k]).filter(Boolean))].sort();
  const opt = (v, t, sel) => html`<option value="${v}" ${raw(v === sel ? 'selected' : '')}>${t}</option>`;
  const draw = () => {
    const words = norm(st.q).split(/\s+/).filter(Boolean);
    const rows = all.filter((r) => (!st.holder || r.holder === st.holder) && (!st.project || r.project === st.project) && (!st.plate || r.plate_text === st.plate)
      && (!st.type || (st.type === 'in' ? isReceipt(r) : !isReceipt(r))) && (!st.from || (r.entry_date || '') >= st.from) && (!st.to || (r.entry_date || '') <= st.to)
      && (!words.length || words.every((w) => norm([r.description, arText(r.description), r.doc_no, r.holder, r.project, r.plate_text, r.notes].join(' ')).includes(w))));
    const t = totals(rows);
    const holders = byHolder(rows);
    el.innerHTML = html`
      <div class="page-head"><div><h1>العهدة الشخصية</h1><p class="muted small">من ورقة عهدة_شخصية · الإضافة من الموقع تنتظر اعتماد المدير</p>${raw(canAdd ? '<button type="button" class="btn btn-primary" data-cu-add>+ إضافة فاتورة</button>' : '')}</div>
        <form class="filters" data-cu-filters aria-label="تصفية العهدة">
          <label><span>صاحب العهدة</span><select name="holder">${raw(opt('', 'الكل', st.holder))}${raw(uniq('holder').map((x) => opt(x, x, st.holder)).join(''))}</select></label>
          <label><span>المشروع</span><select name="project">${raw(opt('', 'كل المشاريع', st.project))}${raw(uniq('project').map((x) => opt(x, x, st.project)).join(''))}</select></label>
          <label><span>اللوحة</span><select name="plate">${raw(opt('', 'كل اللوحات', st.plate))}${raw(uniq('plate_text').map((x) => opt(x, x, st.plate)).join(''))}</select></label>
          <label><span>الحركة</span><select name="type">${raw(opt('', 'الكل', st.type))}${raw(opt('out', 'صرف', st.type))}${raw(opt('in', 'استلام عهدة', st.type))}</select></label>
          <label class="sm"><span>من</span><input type="date" name="from" value="${st.from}"></label>
          <label class="sm"><span>إلى</span><input type="date" name="to" value="${st.to}"></label>
          <label><span>بحث</span><input type="search" name="q" value="${st.q}" placeholder="بيان، رقم فاتورة"></label>
        </form></div>
      ${raw(reqs.filter((q) => q.status !== 'approved').length ? html`<section class="panel" data-cu-reqs><header><h2>طلبات إضافة من الموقع</h2><span class="count num">${reqs.filter((q) => q.status === 'pending').length}</span></header>
        <div class="table-wrap"><table class="log"><thead><tr><th>الطلب</th><th>التاريخ</th><th>رقم الفاتورة</th><th>صاحب العهدة</th><th>المشروع</th><th>اللوحة</th><th>المبلغ</th><th>الحالة</th><th></th></tr></thead><tbody>
        ${raw(reqs.filter((q) => q.status !== 'approved').map((q) => html`<tr data-cu-req="${q.status}"><td class="num">${q.req_no}</td><td class="num">${date(q.entry_date)}</td><td class="num">${q.invoice_no}</td><td>${q.holder}</td><td>${q.project}</td><td>${q.plate_text || '—'}</td><td class="num strong">${num(q.amount, 2)}</td>
          <td><span class="tag">${reqLabel[q.status]}</span></td><td>${raw(isAdmin && q.status === 'pending' ? html`<button type="button" class="btn btn-sm btn-primary" data-cu-ok="${q.id}">اعتماد</button> <button type="button" class="btn btn-sm" data-cu-no="${q.id}">رفض</button>` : '')}</td></tr>`).join(''))}
        </tbody></table></div></section>` : '')}
      <section class="cost-kpis" data-cu-kpis>
        <div class="panel cost-kpi total"><span>الصرف</span><b class="num" data-cu-out>${num(t.out, 2)}</b><small>ر.س</small></div>
        <div class="panel cost-kpi"><span>الاستلام</span><b class="num" data-cu-in>${num(t.inn, 2)}</b><small>ر.س</small></div>
        <div class="panel cost-kpi"><span>الرصيد</span><b class="num" data-cu-bal>${num(t.bal, 2)}</b><small>ر.س · <span class="num" data-cu-n>${rows.length}</span> حركة</small></div>
      </section>
      <section class="panel"><header><h2>مجاميع لكل صاحب عهدة</h2></header>
        <div class="table-wrap"><table class="log"><thead><tr><th>صاحب العهدة</th><th>الحركات</th><th>الصرف</th><th>الاستلام</th><th>الرصيد</th></tr></thead><tbody>
        ${raw(holders.map((h) => html`<tr data-cu-holder="${h.k}"><td>${h.k}</td><td class="num">${h.n}</td><td class="num">${num(h.out, 2)}</td><td class="num">${num(h.inn, 2)}</td><td class="num strong">${num(h.bal, 2)}</td></tr>`).join(''))}
        </tbody></table></div></section>
      <section class="panel cost-list"><header><h2>الحركات</h2><span class="count num">${rows.length}</span></header>
        ${raw(rows.length ? html`<div class="table-wrap"><table class="log"><thead><tr><th>التاريخ</th><th>صاحب العهدة</th><th>المشروع</th><th>اللوحة</th><th>البيان</th><th>الحركة</th><th>رقم الفاتورة</th><th>المبلغ</th></tr></thead><tbody>
          ${raw(rows.map((r) => html`<tr data-cu-row="${isReceipt(r) ? 'in' : 'out'}" data-cu-id="${r.id}" class="cu-click" tabindex="0" title="اضغط لعرض كل التفاصيل"><td class="num">${date(r.entry_date)}</td><td>${r.holder || '—'}</td><td>${r.project || '—'}</td>
            <td>${raw(r.vehicle_id ? html`<a href="#/vehicles/${r.vehicle_id}" class="plate">${r.plate_text}</a>` : html`<span class="plate">${r.plate_text || '—'}</span>`)}</td>
            <td>${r.description || '—'}</td><td><span class="tag">${r.movement_type || '—'}</span></td><td class="num">${r.doc_no || '—'}</td><td class="num strong">${num(r.amount, 2)}</td></tr>`).join(''))}
          </tbody><tfoot><tr><td colspan="7">صرف ${money(t.out)} · استلام ${money(t.inn)} · رصيد</td><td class="num strong">${money(t.bal)}</td></tr></tfoot></table></div>` : '<p class="muted pad">لا توجد حركات بهذه التصفية.</p>')}
      </section>`;
  };
  draw();
  const reload = async () => { try { await load(); } catch { /* */ } draw(); };
  el.addEventListener('click', async (e) => {
    const tr = e.target.closest('[data-cu-id]');
    if (tr && !e.target.closest('a,button')) { const r = all.find((x) => x.id === tr.dataset.cuId); if (r) showDetail(r); return; }
    if (e.target.closest('[data-cu-add]')) { const r = await addInvoiceForm(all); if (r) { saved('أُرسلت الفاتورة للاعتماد'); reload(); } return; }
    const ok = e.target.closest('[data-cu-ok]'), no = e.target.closest('[data-cu-no]');
    if (!ok && !no) return;
    const id = (ok || no).dataset.cuOk || (ok || no).dataset.cuNo;
    if (!(await confirmBox(ok ? 'اعتماد هذه الفاتورة وإدخالها في جدول العهدة الشخصية؟' : 'رفض هذا الطلب؟ يبقى محفوظاً بحالة «مرفوض».', { okText: ok ? 'اعتماد' : 'رفض', danger: !!no }))) return;
    try { await api.rpc('custody_request_decide', { p_id: id, p_approve: !!ok, p_note: null }); saved(ok ? 'اعتُمدت وأُدخلت في الجدول' : 'رُفض الطلب'); reload(); } catch (err) { el.insertAdjacentHTML('afterbegin', html`<div class="form-error">${errorText(err)}</div>`); }
  });
  el.addEventListener('change', (e) => { if (!e.target.closest('[data-cu-filters]')) return; st[e.target.name] = e.target.value; draw(); });
  el.addEventListener('input', (e) => { if (e.target.name !== 'q') return; st.q = e.target.value; const pos = e.target.selectionStart; draw(); const q = el.querySelector('input[name=q]'); q.focus(); try { q.setSelectionRange(pos, pos); } catch { /* */ } });
}
