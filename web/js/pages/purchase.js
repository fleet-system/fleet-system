// أوامر الشراء (1.42، 0030): إنشاء أمر لسداد فواتير مورد ← توقيع مسؤول الصيانة والمعتمد (التوقيع الموحد) ← اعتماد ← مدفوع
import * as api from '../api.js';
import { html, raw, icon, toast, $ } from '../ui.js';
import { num, money, date, dateTime, todayISO, errorText } from '../fmt.js';
import { openForm, confirmBox, saved, userError } from '../form.js';
import qrcode from '../../vendor/qrcode-generator-1.4.4.js';
import { signSlot, loadSignatures, bindSignSlots } from '../signature.js';

export const PO_COMPANIES = {
  fahad: { name: 'مزرعة عبد الرحمن سليمان عبد العزيز الفهاد الزراعية', vat: '300035113800003', unified: '7003619264', addr: 'مبنى 4414، الغماس، الشارع العام، بريدة' },
  rawa: { name: 'شركة روى الرمال الزراعية', vat: '312252695600003', unified: '7040340353', addr: 'مبنى 7951، القاع البارد 8، حي القاع البارد، بريدة' },
};
const ST = { draft: 'مسودة', approved: 'معتمد', paid: 'مدفوع' };
const TAG = { draft: 't-no_date', approved: 't-valid', paid: 't-mr-done' };
// رسالة واتساب جاهزة: رقم الأمر والمورد والمبلغ SAR (بدون بيانات حساب بنكي، طلب المالك 2026/12/30)
export function waText(p) {
  return `أمر شراء ${p.po_no}\nالمورد: ${p.supplier_name}\nالمبلغ: ${Number(p.total).toFixed(2)} SAR`;
}
export function waLink(p) { return 'https://wa.me/?text=' + encodeURIComponent(waText(p)); }
export function waQr(p) {
  const q = qrcode(0, 'M'); q.addData(waLink(p)); q.make();
  return q.createDataURL(4, 0);
}
const r2 = (x) => Math.round(x * 100) / 100;

// سطر لكل فاتورة: «رقم الفاتورة | التاريخ | البيان | الإجمالي شامل الضريبة 15%»
export function parseLines(text) {
  const out = [];
  String(text || '').split(/\r?\n/).map((l) => l.trim()).filter(Boolean).forEach((l, i) => {
    const p = l.split('|').map((x) => x.trim());
    if (p.length < 4) throw userError(`السطر ${i + 1}: اكتبه بالشكل «رقم الفاتورة | التاريخ | البيان | الإجمالي».`);
    const total = Number(String(p[3]).replace(/[,\s]/g, '').replace(/[٠-٩]/g, (d) => '٠١٢٣٤٥٦٧٨٩'.indexOf(d)));
    if (!(total > 0)) throw userError(`السطر ${i + 1}: الإجمالي يجب أن يكون رقماً أكبر من صفر.`);
    const net = r2(total / 1.15), vat = r2(total - net);
    out.push({ inv: p[0], date: p[1], note: p[2], net, vat, total: r2(net + vat) });
  });
  if (!out.length) throw userError('أضف فاتورة واحدة على الأقل.');
  return out;
}

export async function poForm() {
  return openForm({
    title: 'أمر شراء جديد', submitText: 'حفظ كمسودة', wide: true,
    intro: 'اكتب كل فاتورة في سطر: <b>رقم الفاتورة | التاريخ | البيان | الإجمالي شامل الضريبة</b>. تُحسب الضريبة (15%) تلقائياً. بعد الحفظ يوقّع مسؤول الصيانة والمعتمد ثم يُعتمد الأمر.',
    fields: [
      { name: 'company', label: 'الشركة', type: 'select', required: true, placeholder: false, options: Object.entries(PO_COMPANIES).map(([k, c]) => [k, c.name]) },
      { name: 'po_date', label: 'تاريخ الأمر', type: 'date', required: true },
      { name: 'supplier_name', label: 'اسم المورد', required: true },
      { name: 'supplier_vat', label: 'الرقم الضريبي للمورد', dir: 'ltr' },
      { name: 'supplier_desc', label: 'نشاط المورد', full: true },
      { name: 'cost_center', label: 'مركز التكلفة (الافتراضي اسم الشركة)', full: true },
      { name: 'lines_text', label: 'الفواتير', type: 'textarea', rows: 6, required: true, full: true, help: 'مثال: 3970 | 2026/11/07 | السيارة 6632 ب ر د | 170' },
      { name: 'amount_words', label: 'المبلغ كتابةً (اختياري)', full: true },
      { name: 'notes', label: 'ملاحظات', type: 'textarea', rows: 2, full: true },
    ],
    values: { company: 'rawa', po_date: todayISO() },
    onSubmit: async (v) => {
      const lines = parseLines(v.lines_text);
      return api.rpc('po_create', {
        p_company: v.company, p_date: v.po_date, p_supplier_name: v.supplier_name, p_supplier_desc: v.supplier_desc || null, p_supplier_vat: v.supplier_vat || null,
        p_cost_center: v.cost_center || PO_COMPANIES[v.company].name, p_lines: lines, p_amount_words: v.amount_words || null, p_notes: v.notes || null,
      });
    },
  });
}

export function poSheet(p, sigs = {}) {
  const C = PO_COMPANIES[p.company] || { name: p.company, vat: '', unified: '', addr: '' };
  const lines = p.lines || [];
  return html`<article class="official po-sheet">
    <header class="off-head">
      <div><b class="off-company">${C.name}</b><span>${C.addr}</span><span class="num">الرقم الضريبي: ${C.vat}</span></div>
      <div class="off-title"><h1>أمر شراء</h1><span class="off-state mr-state">${ST[p.status]}</span></div>
      <div class="off-meta"><span>التاريخ: <b class="num">${date(p.po_date)}</b></span><span>رقم الأمر: <b class="num">${p.po_no}</b></span></div>
    </header>
    <table class="off-grid"><tbody>
      <tr><th>المورد</th><td>${p.supplier_name}${raw(p.supplier_desc ? html`<br><small>${p.supplier_desc}</small>` : '')}</td><th>الرقم الضريبي</th><td class="num">${p.supplier_vat || '—'}</td></tr>
      <tr><th>مركز التكلفة</th><td colspan="3">${p.cost_center || C.name}</td></tr>
    </tbody></table>
    <div class="table-wrap"><table class="off-table po-lines"><thead><tr><th>م</th><th>البيان</th><th>الكمية</th><th>المبلغ</th><th>الضريبة</th><th>الإجمالي</th><th>ملاحظات</th></tr></thead><tbody>
      ${raw(lines.map((l, i) => html`<tr><td class="num">${num(i + 1)}</td><td>سداد فاتورة رقم <b class="num">${l.inv}</b> بتاريخ <span class="num">${l.date}</span></td><td class="num">1</td><td class="num">${num(l.net, 2)}</td><td class="num">${num(l.vat, 2)}</td><td class="num">${num(l.total, 2)}</td><td>${l.note || ''}</td></tr>`).join(''))}
      <tr class="po-total"><td colspan="3">الإجمالي</td><td class="num">${num(p.subtotal, 2)}</td><td class="num">${num(p.vat_total, 2)}</td><td class="num"><b>${num(p.total, 2)}</b></td><td></td></tr>
    </tbody></table></div>
    ${raw(p.amount_words ? html`<p class="po-words"><b>المبلغ كتابةً:</b> ${p.amount_words}</p>` : '')}
    ${raw(p.notes ? html`<p><b>ملاحظات:</b> ${p.notes}</p>` : '')}
    <div class="signs signs-n">
      ${raw(signSlot('supervisor', sigs.supervisor, { entityType: 'purchase_order', entityId: p.id, title: 'مسؤول الصيانة' }))}
      ${raw(signSlot('po_approver', sigs.po_approver, { entityType: 'purchase_order', entityId: p.id, title: 'الاعتماد' }))}
    </div>
    <div class="po-qr"><img src="${waQr(p)}" alt="باركود واتساب" width="120" height="120"></div>
    <footer class="off-foot num">طُبع من نظام إدارة الأسطول والمواقع الزراعية — ${date(todayISO())}</footer>
  </article>`;
}

const needsSql = (e) => /purchase_orders|does not exist|schema cache/i.test(String(e?.message || ''));

export async function renderPurchase(el, id) {
  if (id) return renderOrder(el, id);
  let rows;
  try { rows = await api.get('purchase_orders', { select: 'id,po_no,po_date,company,supplier_name,total,status', is_active: 'eq.true', order: 'po_seq.desc' }); }
  catch (e) {
    el.innerHTML = needsSql(e) ? html`<div class="empty"><h1>أوامر الشراء</h1><p>هذه الصفحة تحتاج تحديث قاعدة البيانات أولاً (0030).</p></div>` : html`<div class="empty"><h1>أوامر الشراء</h1><p>${errorText(e)}</p></div>`;
    return;
  }
  el.innerHTML = html`<div class="page-head row"><h1>أوامر الشراء <span class="count num">${num(rows.length)}</span></h1>
    ${raw(api.can('create') || api.can('approve_maintenance') ? html`<button class="btn btn-primary" data-po-new>${icon('plus')}<span>أمر شراء جديد</span></button>` : '')}</div>
    ${raw(rows.length ? html`<div class="table-wrap"><table class="rtable"><thead><tr><th>رقم الأمر</th><th>التاريخ</th><th>المورد</th><th>الشركة</th><th>الإجمالي</th><th>الحالة</th></tr></thead><tbody>
      ${raw(rows.map((r) => html`<tr><td data-l="رقم الأمر"><a class="code strong" href="#/purchase/${r.id}">${r.po_no}</a></td><td data-l="التاريخ" class="num">${date(r.po_date)}</td><td data-l="المورد">${r.supplier_name}</td><td data-l="الشركة">${PO_COMPANIES[r.company]?.name || r.company}</td><td data-l="الإجمالي" class="num">${money(r.total)}</td><td data-l="الحالة"><span class="tag ${TAG[r.status]}">${ST[r.status]}</span></td></tr>`).join(''))}</tbody></table></div>`
      : '<div class="empty soft"><p>لا توجد أوامر شراء بعد.</p></div>')}`;
  el.onclick = async (e) => {
    if (!e.target.closest('[data-po-new]')) return;
    const r = await poForm();
    if (r?.id) { saved(`تم حفظ الأمر ${r.po_no}`); location.hash = `#/purchase/${r.id}`; }
  };
}

async function renderOrder(el, id) {
  let p;
  try { [p] = await api.get('purchase_orders', { select: '*', id: `eq.${id}`, is_active: 'eq.true' }); } catch (e) { el.innerHTML = html`<div class="empty"><h1>${errorText(e)}</h1></div>`; return; }
  if (!p) { el.innerHTML = html`<div class="empty"><h1>الأمر غير موجود</h1><a class="btn btn-primary" href="#/purchase">أوامر الشراء</a></div>`; return; }
  const sigs = await loadSignatures('purchase_order', p.id);
  const canApprove = api.can('approve_maintenance'), canPay = api.can('invoices');
  const reload = () => renderOrder(el, id);
  el.innerHTML = html`<div class="no-print print-bar"><a class="back" href="#/purchase">${icon('back')}<span>أوامر الشراء</span></a>
    <div class="btn-row">
      ${raw(p.status === 'draft' && canApprove ? html`<button class="btn btn-primary" data-po="approved">${icon('shield')}<span>اعتماد الأمر</span></button>` : '')}
      ${raw(p.status === 'approved' && canPay ? html`<button class="btn btn-primary" data-po="paid">${icon('invoice')}<span>تم السداد</span></button>` : '')}
      ${raw(p.status !== 'draft' && (api.can('edit') || canApprove || canPay) ? html`<a class="btn" href="#/warehouse/receive/${p.id}" data-po-recv>${icon('table')}<span>استلام في المستودع</span></a>` : '')}
      <a class="btn" data-po-wa href="${waLink(p)}" target="_blank" rel="noopener">${icon('send')}<span>إرسال واتساب</span></a>
      <button class="btn" data-po="print">${icon('print')}<span>طباعة / حفظ PDF</span></button></div></div>
    ${poSheet(p, sigs)}`;
  bindSignSlots(el, reload);
  const prev = el._poClick; if (prev) el.removeEventListener('click', prev);
  el._poClick = async (e) => {
    const b = e.target.closest('[data-po]'); if (!b) return;
    if (b.dataset.po === 'print') { toast('في نافذة الطباعة اختر «حفظ كـ PDF».', 'ok'); setTimeout(() => window.print(), 300); return; }
    const to = b.dataset.po;
    if (!(await confirmBox(to === 'approved' ? `اعتماد الأمر <b class="num">${p.po_no}</b> بمبلغ <b class="num">${num(p.total, 2)}</b> ر.س؟ يلزم توقيع المعتمد أولاً.` : `تأكيد سداد الأمر ${p.po_no}؟`, { title: to === 'approved' ? 'اعتماد أمر الشراء' : 'تأكيد السداد' }))) return;
    try { await api.rpc('po_set_status', { p_id: p.id, p_status: to }); saved(to === 'approved' ? 'تم اعتماد الأمر' : 'تم تسجيل السداد'); reload(); }
    catch (err) { toast(/PO_NEEDS_SIGNATURE/.test(String(err?.message)) ? 'وقّع في خانة «الاعتماد» أولاً ثم اعتمد الأمر.' : errorText(err), 'error'); }
  };
  el.addEventListener('click', el._poClick);
}
