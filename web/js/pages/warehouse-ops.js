// المستودعات: المخزون والحركات، طلبات الصرف، الجرد، الأصول، والمزارع (1.52، 0036-0040).
// القراءة بصلاحية view. الكتابة دوال wh_* فقط (السجل لا يُعدَّل: التصحيح بحركة عكسية). الحذف ممنوع.
import * as api from '../api.js';
import { html, raw, icon, toast } from '../ui.js';
import { num, money, date, dateTime, errorText } from '../fmt.js';
import { openForm as openFormRaw, saved } from '../form.js';
import { signSlot, loadSignatures, bindSignSlots } from '../signature.js';
import { qrSvg, itemForm } from './warehouse.js';
import { scanCode, scanInto, codeUrl, findItem, findLoc } from '../scan.js';
import { latestPhotos, showPhotos, addPhoto } from '../item-photo.js';

const ERR = {
  INSUFFICIENT_STOCK: 'الكمية المتوفرة لا تكفي.', LOCATION_FROZEN: 'القسم تحت جرد الآن، لا حركة عليه حتى اعتماد الجرد.', LOCATION_NOT_STORABLE: 'لا يمكن التخزين في هذا القسم.',
  BATCH_REQUIRED: 'هذا الصنف يُتتبع بالدفعات: أدخل رقم الدفعة.', EXPIRY_REQUIRED: 'أدخل تاريخ الصلاحية.', EXPIRY_MISMATCH: 'الدفعة مسجلة بتاريخ صلاحية مختلف.', BAD_QTY: 'الكمية غير صحيحة.',
  REASON_REQUIRED: 'اكتب السبب.', PERMISSION_DENIED: 'ليست لديك صلاحية لهذا الإجراء.', ALREADY_REVERSED: 'هذه الحركة عُكست من قبل.', USE_DOCUMENT_REVERSAL: 'هذه الحركة تابعة لطلب أو جرد.',
  SELF_APPROVAL_NOT_ALLOWED: 'لا يمكنك اعتماد طلبك بنفسك.', ISSUER_SIGNATURE_REQUIRED: 'وقّع أولاً كأمين مستودع قبل الصرف.', RECEIVER_SIGNATURE_REQUIRED: 'وقّع الاستلام أولاً.',
  OVER_APPROVED: 'الكمية أكثر من المعتمدة.', LOCATION_NOT_AVAILABLE: 'هذا القسم خارج المتاح (حجر/تالف).', LOCATION_NOT_IN_WAREHOUSE: 'القسم ليس من هذا المستودع.', NO_LINES: 'أضف صنفاً واحداً على الأقل.',
  NO_PICKS: 'حدّد القسم والكمية للصرف.', COUNT_ALREADY_OPEN: 'يوجد جرد مفتوح على هذا القسم.', UNCOUNTED_LINES: 'يوجد أصناف لم تُعدّ بعد.', HOLDER_REQUIRED: 'حدّد من يستلم الأصل.',
  NOT_ASSIGNED: 'الأصل غير مسلَّم لأحد.', ASSET_NOT_AVAILABLE: 'الأصل مفقود أو مستبعد.', SITE_NOT_IN_COMPANY: 'الموقع ليس تابعاً للشركة.',
  PO_NOT_APPROVED: 'أمر الشراء لم يُعتمد بعد.', PO_NOT_FOUND: 'أمر الشراء غير موجود.', COST_REQUIRED: 'أدخل سعر الوحدة.', BAD_LOCATION: 'حدّد القسم.',
};
const msg = (e) => { const m = String(e?.message || ''); const k = Object.keys(ERR).find((x) => m.includes(x)); return k ? ERR[k] : errorText(e); };
const needsSql = (e) => /wh_|v_farm|does not exist|schema cache/i.test(String(e?.message || ''));
const openForm = (cfg) => openFormRaw({ ...cfg, onSubmit: async (v) => { try { return await cfg.onSubmit(v); } catch (e) { throw new Error(msg(e)); } } });
const act = async (fn) => { try { await fn(); } catch (e) { toast(msg(e), 'error'); } };
const uid = () => (crypto.randomUUID ? crypto.randomUUID() : String(Date.now()) + Math.random());
const ST = { draft: 'مسودة', submitted: 'بانتظار الاعتماد', approved: 'معتمد', rejected: 'مرفوض', issued: 'مصروف', received: 'مستلَم', cancelled: 'ملغي', open: 'مفتوح', review: 'للمراجعة', approved_c: 'معتمد' };
const AST = { in_stock: 'في المخزن', assigned: 'في العهدة', maintenance: 'في الصيانة', lost: 'مفقود', retired: 'مستبعد' };
const MV = { receipt: 'استلام', issue: 'صرف', transfer: 'نقل', adjust_in: 'تصحيح (زيادة)', adjust_out: 'تصحيح (نقص)', reversal: 'عكس حركة' };

export function tabs(active) {
  const t = [['', 'المستودعات والأصناف'], ['stock', 'المخزون والحركات'], ['receive', 'استلام المشتريات'], ['requests', 'طلبات الصرف'], ['counts', 'الجرد'], ['assets', 'الأصول والعهدة'], ['go', 'مسح باركود']];
  return html`<nav class="wh-tabs no-print" aria-label="أقسام المستودعات">${raw(t.map(([k, n]) => html`<a href="#/warehouse${k ? '/' + k : ''}" class="${k === active ? 'on' : ''}" ${raw(k === active ? 'aria-current="page"' : '')}>${n}</a>`).join(''))}</nav>`;
}
const head = (title, active, btns = '') => html`${raw(tabs(active))}<div class="page-head row"><h1>${title}</h1><div class="btn-row no-print">${raw(btns)}</div></div>`;
const fail = (el, title, e) => { el.innerHTML = needsSql(e) ? html`<div class="empty"><h1>${title}</h1><p>هذه الصفحة تحتاج تحديث قاعدة البيانات أولاً.</p></div>` : html`<div class="empty"><h1>${title}</h1><p>${errorText(e)}</p></div>`; };
const nameOf = (rows, id, f = 'name') => rows.find((r) => r.id === id)?.[f] || '—';

async function base() {
  const [wh, locs, items, sites, companies] = await Promise.all([
    api.get('wh_warehouses', { select: '*', is_active: 'eq.true', order: 'wh_seq.asc' }), api.get('wh_locations', { select: '*', is_active: 'eq.true', order: 'code.asc' }),
    api.get('wh_items', { select: '*', is_active: 'eq.true', order: 'item_seq.asc' }), api.get('sites', { select: 'id,name,company_id', is_active: 'eq.true', order: 'name.asc' }),
    api.get('companies', { select: 'id,name', order: 'name.asc' })]);
  return { wh, locs, items, sites, companies };
}
const locOpts = (b, storable = true) => b.locs.filter((l) => !storable || !l.is_structural).map((l) => [l.id, `${nameOf(b.wh, l.warehouse_id)} › ${l.name} (${l.code})`]);

const itmOf = (b) => (c) => findItem(b.items, c)?.id;
const locOf = (b) => (c) => findLoc(b.locs, c)?.id;

// نموذج الحركة (من صفحة المخزون أو بعد مسح الباركود). values: { itm, from, to }
function moveForm(b, t, values = {}) {
  const adj = t.startsWith('adjust'), isIn = t === 'receipt' || t === 'adjust_in', isOut = t === 'issue' || t === 'adjust_out' || t === 'transfer';
  const key = uid(); // نفس المفتاح عند إعادة المحاولة حتى لا تتكرر الحركة
  const done = openForm({ title: MV[t], submitText: 'تسجيل', draft: false, values, intro: adj ? 'التصحيح اليدوي يحتاج صلاحية الاعتماد وسبباً.' : '',
    fields: [{ name: 'itm', label: 'الصنف', type: 'select', required: true, options: b.items.map((i) => [i.id, `${i.name} (${i.barcode})`]) },
      ...(isOut ? [{ name: 'from', label: t === 'transfer' ? 'من قسم' : 'من قسم', type: 'select', required: true, options: locOpts(b) }] : []),
      ...(isIn || t === 'transfer' ? [{ name: 'to', label: t === 'transfer' ? 'إلى قسم' : 'إلى قسم', type: 'select', required: true, options: locOpts(b) }] : []),
      { name: 'qty', label: 'الكمية', type: 'number', decimal: true, required: true },
      { name: 'batch', label: 'رقم الدفعة (إن وُجد)', dir: 'ltr' }, { name: 'expiry', label: 'تاريخ الصلاحية', type: 'date' },
      ...(t === 'receipt' ? [{ name: 'cost', label: 'سعر الوحدة (اختياري)', type: 'number', decimal: true }] : []),
      ...(t === 'issue' ? [{ name: 'site', label: 'المزرعة / الموقع', type: 'select', placeholder: '— بدون —', options: b.sites.map((s) => [s.id, s.name]) }] : []),
      { name: 'reason', label: adj ? 'السبب (إلزامي)' : 'ملاحظة', required: adj, full: true }],
    onSubmit: async (v) => {
      let bid = null;
      if (v.batch) bid = (await api.rpc('wh_batch_save', { p_item: v.itm, p_code: v.batch, p_expiry: v.expiry || null })).id;
      return api.rpc('wh_move', { p_type: t, p_item: v.itm, p_batch: bid, p_from: v.from || null, p_to: v.to || null, p_qty: v.qty, p_cost: v.cost ?? null, p_reason: v.reason || null, p_vehicle: null, p_site: v.site || null, p_key: key });
    } });
  scanInto('itm', itmOf(b)); scanInto('from', locOf(b), 'القسم'); scanInto('to', locOf(b), 'القسم');
  return done;
}

// ---------- المخزون والحركات ----------
export async function renderStock(el) {
  let b, bal, tot, mv;
  try { [b, bal, tot, mv] = await Promise.all([base(), api.get('v_wh_balance', { select: '*', order: 'item_name.asc', limit: 1000 }), api.get('v_wh_item_totals', { select: '*', order: 'name.asc', limit: 1000 }),
    api.get('wh_movements', { select: '*', order: 'seq.desc', limit: 40 })]); } catch (e) { fail(el, 'المخزون', e); return; }
  const canEdit = api.can('edit'), reload = () => renderStock(el);
  const low = tot.filter((t) => Number(t.min_qty) > 0 && Number(t.available_qty) < Number(t.min_qty));
  const rev = new Set(mv.filter((m) => m.reverses_id).map((m) => m.reverses_id));
  const in30 = new Date(Date.now() + 30 * 864e5).toISOString().slice(0, 10), today = new Date().toISOString().slice(0, 10);
  const exp = bal.filter((r) => r.expiry_date && r.expiry_date <= in30).sort((x, y) => x.expiry_date.localeCompare(y.expiry_date));
  el.innerHTML = html`${raw(head('المخزون والحركات', 'stock', canEdit ? ['receipt', 'issue', 'transfer', 'adjust_in', 'adjust_out'].map((t) => html`<button class="btn ${t === 'receipt' ? 'btn-primary' : ''} btn-sm" data-op="${t}">${MV[t]}</button>`).join('') : ''))}
    ${raw(low.length ? html`<section class="panel warn"><header><h2>تحت الحد الأدنى <span class="count num">${num(low.length)}</span></h2></header><p class="pad">${raw(low.map((t) => html`<span class="tag">${t.name}: <b class="num">${num(t.available_qty, 2)}</b> من ${num(t.min_qty, 2)}</span>`).join(' '))}</p></section>` : '')}
    ${raw(exp.length ? html`<section class="panel warn" data-exp><header><h2>صلاحية منتهية أو خلال 30 يوماً <span class="count num">${num(exp.length)}</span></h2></header><p class="pad">${raw(exp.map((r) => html`<span class="tag">${r.item_name} (${r.batch_code}): <b class="num">${date(r.expiry_date)}</b>${r.expiry_date < today ? ' منتهية' : ''} · ${num(r.qty, 2)} ${r.unit || ''}</span>`).join(' '))}</p></section>` : '')}
    <section class="panel"><header><h2>الرصيد لكل صنف</h2></header>${raw(tot.length ? html`<div class="table-wrap"><table class="log"><thead><tr><th>الصنف</th><th>الإجمالي</th><th>المتاح</th><th>الحد الأدنى</th></tr></thead><tbody>
      ${raw(tot.map((t) => html`<tr><td><b>${t.name}</b> <span class="num muted">${t.item_no}</span></td><td class="num">${num(t.total_qty, 2)} ${t.unit || ''}</td><td class="num">${num(t.available_qty, 2)}</td><td class="num">${num(t.min_qty, 2)}</td></tr>`).join(''))}</tbody></table></div>` : '<p class="muted pad">لا أصناف بعد.</p>')}</section>
    <section class="panel"><header><h2>الرصيد حسب القسم والدفعة</h2></header>${raw(bal.length ? html`<div class="table-wrap"><table class="log"><thead><tr><th>القسم</th><th>الصنف</th><th>الدفعة</th><th>الصلاحية</th><th>الكمية</th></tr></thead><tbody>
      ${raw(bal.map((r) => html`<tr><td>${nameOf(b.wh, r.warehouse_id)} › ${r.location_name}</td><td>${r.item_name}</td><td class="num">${r.batch_code || '—'}</td><td class="num">${r.expiry_date ? date(r.expiry_date) : '—'}</td><td class="num">${num(r.qty, 2)}</td></tr>`).join(''))}</tbody></table></div>` : '<p class="muted pad">لا رصيد. سجّل أول استلام.</p>')}</section>
    <section class="panel"><header><h2>آخر الحركات (السجل لا يُعدَّل)</h2></header>${raw(mv.length ? html`<div class="table-wrap"><table class="log"><thead><tr><th>الوقت</th><th>الحركة</th><th>الصنف</th><th>من</th><th>إلى</th><th>الكمية</th><th>السبب</th><th></th></tr></thead><tbody>
      ${raw(mv.map((m) => html`<tr><td class="num">${dateTime(m.at)}</td><td>${MV[m.mv_type]}</td><td>${nameOf(b.items, m.item_id)}</td><td>${m.from_location_id ? nameOf(b.locs, m.from_location_id) : '—'}</td><td>${m.to_location_id ? nameOf(b.locs, m.to_location_id) : '—'}</td><td class="num">${num(m.qty, 2)}</td><td>${m.reason || ''}</td>
        <td>${raw(canEdit && m.mv_type !== 'reversal' && !m.ref_type && !rev.has(m.id) ? html`<button class="btn btn-sm" data-rev="${m.id}">عكس</button>` : rev.has(m.id) ? '<span class="tag">عُكست</span>' : '')}</td></tr>`).join(''))}</tbody></table></div>` : '<p class="muted pad">لا حركات.</p>')}</section>`;
  el.onclick = (e) => act(async () => {
    const o = e.target.closest('[data-op]'), r = e.target.closest('[data-rev]');
    if (r) { const x = await openForm({ title: 'عكس حركة', submitText: 'عكس', draft: false, intro: 'تُسجَّل حركة معاكسة ولا تُحذف الأصلية.', fields: [{ name: 'reason', label: 'السبب', required: true, full: true }],
      onSubmit: (v) => api.rpc('wh_reverse', { p_id: r.dataset.rev, p_reason: v.reason, p_key: uid() }) }); if (x) { saved('تم عكس الحركة'); reload(); } return; }
    if (!o) return; const t = o.dataset.op;
    const x = await moveForm(b, t);
    if (x) { saved('تم تسجيل الحركة'); reload(); }
  });
}

// ---------- استلام المشتريات (أمر شراء معتمد ← قسم في المستودع) ----------
export async function renderReceive(el, id) {
  let b, pos, mv = [];
  try { [b, pos] = await Promise.all([base(), api.rpc('wh_po_list', { p_id: id || null })]); } catch (e) {
    if (/PERMISSION_DENIED/.test(String(e?.message))) el.innerHTML = html`${raw(tabs('receive'))}<div class="empty"><h1>استلام المشتريات</h1><p>هذه الصفحة لأمين المستودع ومن لديه صلاحية المشتريات.</p></div>`;
    else fail(el, 'استلام المشتريات', e);
    return;
  }
  const canEdit = api.can('edit'), canUndo = api.can('approve_maintenance'), reload = () => renderReceive(el, id);
  const CO = { rawa: 'روى الرمال', fahad: 'عبدالرحمن الفهاد' }, PS = { approved: 'معتمد', paid: 'مسدَّد' };
  if (!id) {
    el.innerHTML = html`${raw(head('استلام المشتريات', 'receive'))}<p class="muted note">أوامر الشراء المعتمدة. افتح الأمر وسجّل ما وصل فعلاً ليدخل المخزون.</p>
      <section class="panel">${raw(pos.length ? html`<div class="table-wrap"><table class="rtable"><thead><tr><th>رقم الأمر</th><th>المورد</th><th>الشركة</th><th>التاريخ</th><th>المستلَم</th></tr></thead><tbody>
        ${raw(pos.map((p) => html`<tr><td data-l="رقم الأمر"><a class="num" href="#/warehouse/receive/${p.id}"><b>${p.po_no}</b></a></td><td data-l="المورد">${p.supplier_name}</td><td data-l="الشركة">${CO[p.company] || p.company}</td><td data-l="التاريخ" class="num">${date(p.po_date)}</td><td data-l="المستلَم">${Number(p.received_lines) ? html`${num(p.received_lines)} صنف` : 'لم يُستلم'}</td></tr>`).join(''))}</tbody></table></div>` : '<p class="muted pad">لا توجد أوامر شراء معتمدة.</p>')}</section>`;
    el.onclick = null; return;
  }
  const p = pos[0];
  if (!p) { el.innerHTML = html`${raw(tabs('receive'))}<div class="empty"><h1>الأمر غير موجود أو لم يُعتمد بعد</h1><a class="btn btn-primary" href="#/warehouse/receive">استلام المشتريات</a></div>`; return; }
  let cats;
  try { [mv, cats] = await Promise.all([api.get('wh_movements', { select: '*', ref_type: 'eq.purchase_order', ref_id: `eq.${id}`, order: 'seq.desc', limit: 500 }), api.get('wh_categories', { select: '*', is_active: 'eq.true', order: 'name.asc' })]); } catch (e) { fail(el, 'استلام المشتريات', e); return; }
  const rev = new Set(mv.filter((m) => m.reverses_id).map((m) => m.reverses_id)), rec = mv.filter((m) => m.mv_type === 'receipt');
  const over = p.total != null && Number(p.received_value) > Number(p.total) + 0.01;
  el.innerHTML = html`${raw(tabs('receive'))}<div class="no-print print-bar"><a class="back" href="#/warehouse/receive">${icon('back')}<span>استلام المشتريات</span></a></div>
    <div class="page-head row"><div><h1>استلام <span class="num">${p.po_no}</span></h1><p class="muted small">${p.supplier_name} · ${CO[p.company] || p.company} · ${PS[p.status] || p.status}${p.cost_center ? ' · ' + p.cost_center : ''}</p></div>
      <div class="btn-row no-print">${raw(canEdit ? html`<button class="btn btn-primary" data-rc="add">${icon('plus')}<span>تسجيل صنف مستلَم</span></button><button class="btn" data-rc="item">صنف جديد</button>` : '')}</div></div>
    ${raw(p.total != null ? html`<div class="wh-cards"><div class="wh-kv"><span>إجمالي الأمر</span><b class="num">${money(p.total)}</b></div><div class="wh-kv"><span>قيمة المستلَم</span><b class="num">${money(p.received_value)}</b></div></div>` : '')}
    ${raw(over ? '<p class="note warn pad">قيمة المستلَم أكبر من إجمالي الأمر. راجع الكميات والأسعار.</p>' : '')}
    <section class="panel"><header><h2>ما تم استلامه <span class="count num">${num(rec.filter((m) => !rev.has(m.id)).length)}</span></h2></header>${raw(rec.length ? html`<div class="table-wrap"><table class="rtable"><thead><tr><th>الصنف</th><th>القسم</th><th>الكمية</th><th>سعر الوحدة</th><th>الوقت</th><th></th></tr></thead><tbody>
      ${raw(rec.map((m) => html`<tr><td data-l="الصنف">${nameOf(b.items, m.item_id)}</td><td data-l="القسم">${nameOf(b.locs, m.to_location_id)}</td><td data-l="الكمية" class="num">${num(m.qty, 2)}</td><td data-l="سعر الوحدة" class="num">${money(m.unit_cost)}</td><td data-l="الوقت" class="num">${dateTime(m.at)}</td><td>${raw(rev.has(m.id) ? '<span class="tag">عُكس</span>' : canUndo ? html`<button class="btn btn-sm" data-rc="undo" data-id="${m.id}">عكس</button>` : '')}</td></tr>`).join(''))}</tbody></table></div>` : '<p class="muted pad">لم يُستلم شيء بعد.</p>')}</section>`;
  el.onclick = (e) => act(async () => {
    const t = e.target.closest('[data-rc]'); if (!t) return; const k = t.dataset.rc;
    if (k === 'item') { if (await itemForm(null, cats)) { saved('تمت إضافة الصنف'); reload(); } return; }
    if (k === 'undo') { const key = uid(); if (await openForm({ title: 'عكس استلام', submitText: 'عكس', draft: false, intro: 'تخرج الكمية من المخزون بحركة معاكسة ويبقى السجل.', fields: [{ name: 'reason', label: 'السبب', required: true, full: true }], onSubmit: (v) => api.rpc('wh_po_unreceive', { p_id: t.dataset.id, p_reason: v.reason, p_key: key }) })) { saved('تم عكس الاستلام'); reload(); } return; }
    const key = uid();
    const done = openForm({ title: 'صنف مستلَم من ' + p.po_no, submitText: 'تسجيل الاستلام', draft: false, intro: 'إذا لم تجد الصنف في القائمة أضفه أولاً من زر «صنف جديد».',
      fields: [{ name: 'itm', label: 'الصنف', type: 'select', required: true, options: b.items.map((i) => [i.id, `${i.name} (${i.barcode})`]) }, { name: 'to', label: 'إلى قسم', type: 'select', required: true, options: locOpts(b) },
        { name: 'qty', label: 'الكمية المستلَمة', type: 'number', decimal: true, required: true }, { name: 'cost', label: 'سعر الوحدة (شامل الضريبة)', type: 'number', decimal: true, required: true },
        { name: 'batch', label: 'رقم الدفعة (إن وُجد)', dir: 'ltr' }, { name: 'expiry', label: 'تاريخ الصلاحية', type: 'date' }, { name: 'note', label: 'ملاحظة', full: true }],
      onSubmit: async (v) => {
        const bid = v.batch ? (await api.rpc('wh_batch_save', { p_item: v.itm, p_code: v.batch, p_expiry: v.expiry || null })).id : null;
        return api.rpc('wh_po_receive', { p_po: p.id, p_item: v.itm, p_batch: bid, p_to: v.to, p_qty: v.qty, p_cost: v.cost, p_note: v.note || null, p_key: key });
      } });
    scanInto('itm', itmOf(b)); scanInto('to', locOf(b), 'القسم');
    if (await done) { saved('دخل الصنف المخزون'); reload(); }
  });
}

// ---------- طلبات الصرف ----------
export async function renderRequests(el, id) {
  let b, reqs;
  try { [b, reqs] = await Promise.all([base(), api.get('wh_requests', { select: '*', order: 'created_at.desc' })]); } catch (e) { fail(el, 'طلبات الصرف', e); return; }
  const me = api.currentUser(), canCreate = api.can('create'), canApprove = api.can('approve_maintenance'), canKeep = api.can('edit');
  const reload = () => renderRequests(el, id);
  const form = async () => {
    const lines = []; // [{item_id, qty}] تُجمع في النموذج
    const done = openForm({ title: 'طلب صرف جديد', submitText: 'حفظ كمسودة', draft: false,
      fields: [{ name: 'wh', label: 'المستودع', type: 'select', required: true, options: b.wh.map((w) => [w.id, w.name]) },
        { name: 'site', label: 'المزرعة / الموقع', type: 'select', placeholder: '— بدون —', options: b.sites.map((s) => [s.id, s.name]) },
        { name: 'purpose', label: 'الغرض', required: true, full: true },
        { name: 'itm', label: 'الصنف', type: 'select', required: true, options: b.items.map((i) => [i.id, i.name]) }, { name: 'qty', label: 'الكمية', type: 'number', decimal: true, required: true },
        { name: 'itm2', label: 'صنف ثانٍ (اختياري)', type: 'select', placeholder: '—', options: b.items.map((i) => [i.id, i.name]) }, { name: 'qty2', label: 'الكمية', type: 'number', decimal: true }],
      onSubmit: (v) => { lines.length = 0; lines.push({ item_id: v.itm, qty: v.qty }); if (v.itm2 && v.qty2) lines.push({ item_id: v.itm2, qty: v.qty2 });
        return api.rpc('wh_request_save', { p_id: null, p_warehouse: v.wh, p_site: v.site || null, p_vehicle: null, p_purpose: v.purpose, p_needed: null, p_lines: lines }); } });
    scanInto('itm', itmOf(b)); scanInto('itm2', itmOf(b)); return done;
  };
  const r = id && reqs.find((x) => x.id === id);
  if (!r) {
    el.innerHTML = html`${raw(head('طلبات الصرف', 'requests', canCreate ? html`<button class="btn btn-primary" data-rq="new">${icon('plus')}<span>طلب جديد</span></button>` : ''))}
      <section class="panel">${raw(reqs.length ? html`<div class="table-wrap"><table class="log"><thead><tr><th>الرقم</th><th>الحالة</th><th>الغرض</th><th>المستودع</th><th>الموقع</th><th>مقدّم الطلب</th><th>التاريخ</th></tr></thead><tbody>
        ${raw(reqs.map((q) => html`<tr><td><a href="#/warehouse/requests/${q.id}" class="num"><b>${q.request_no}</b></a></td><td><span class="tag">${ST[q.status]}</span></td><td>${q.purpose || ''}</td><td>${nameOf(b.wh, q.warehouse_id)}</td><td>${nameOf(b.sites, q.site_id)}</td><td>${q.requester_name || ''}</td><td class="num">${date(q.created_at)}</td></tr>`).join(''))}</tbody></table></div>` : '<p class="muted pad">لا طلبات بعد.</p>')}</section>`;
    el.onclick = (e) => act(async () => { if (e.target.closest('[data-rq=new]')) { const x = await form(); if (x) { saved('تم حفظ المسودة'); location.hash = '#/warehouse/requests/' + x.id; } } });
    return;
  }
  const [lines, ev, sIss, sRec] = await Promise.all([api.get('wh_request_lines', { select: '*', request_id: `eq.${r.id}`, order: 'id.asc' }), api.get('wh_request_events', { select: '*', request_id: `eq.${r.id}`, order: 'at.asc' }),
    loadSignatures('other', 'wh_issue:' + r.id), loadSignatures('other', 'wh_receipt:' + r.id)]);
  const mine = r.requester_id === me?.user_id || r.requester_id === me?.id;
  const btn = (a, t, c = '') => html`<button class="btn ${c}" data-rq="${a}">${t}</button>`;
  const avail = b.locs.filter((l) => l.warehouse_id === r.warehouse_id && !l.exclude_from_available && !l.is_structural);
  el.innerHTML = html`${raw(tabs('requests'))}<div class="no-print print-bar"><a class="back" href="#/warehouse/requests">${icon('back')}<span>طلبات الصرف</span></a><div class="btn-row">
    ${raw((r.status === 'draft' && (mine || me?.is_admin) ? btn('submit', 'إرسال للاعتماد', 'btn-primary') : '') + (r.status === 'submitted' && canApprove ? btn('approve', 'اعتماد', 'btn-primary') + btn('reject', 'رفض') : '')
      + (r.status === 'approved' && canKeep ? btn('issue', 'صرف', 'btn-primary') : '') + (r.status === 'issued' ? btn('receive', 'تأكيد الاستلام', 'btn-primary') : '')
      + (['draft', 'submitted', 'approved'].includes(r.status) && (mine || me?.is_admin) ? btn('cancel', 'إلغاء') : '') + btn('print', 'طباعة'))}</div></div>
    <div class="page-head"><div><h1>${r.request_no} <span class="tag">${ST[r.status]}</span></h1><p class="muted small">${nameOf(b.wh, r.warehouse_id)} · ${nameOf(b.sites, r.site_id)} · ${r.requester_name || ''} · ${r.purpose || ''}</p></div></div>
    <section class="panel"><header><h2>الأصناف</h2></header><div class="table-wrap"><table class="log"><thead><tr><th>الصنف</th><th>المطلوب</th><th>المعتمد</th><th>المصروف</th></tr></thead><tbody>
      ${raw(lines.map((l) => html`<tr><td>${nameOf(b.items, l.item_id)}</td><td class="num">${num(l.qty_requested, 2)}</td><td class="num">${l.qty_approved == null ? '—' : num(l.qty_approved, 2)}</td><td class="num">${num(l.qty_issued, 2)}</td></tr>`).join(''))}</tbody></table></div>
      ${raw(r.decision_note ? html`<p class="pad">ملاحظة القرار: ${r.decision_note}</p>` : '')}</section>
    <section class="panel"><header><h2>التواقيع</h2></header><div class="sg-row">${raw(signSlot('wh_issuer', sIss.wh_issuer, { entityType: 'other', entityId: 'wh_issue:' + r.id, title: 'أمين المستودع (الصرف)', enabled: r.status === 'approved' }))}
      ${raw(signSlot('requester', sRec.requester, { entityType: 'other', entityId: 'wh_receipt:' + r.id, title: 'المستلِم', enabled: r.status === 'issued' }))}</div></section>
    <section class="panel no-print"><header><h2>سجل الطلب</h2></header><ul class="pad">${raw(ev.map((x) => html`<li><span class="num">${dateTime(x.at)}</span> · ${x.actor_name} · <b>${x.action}</b> ${x.note || ''}</li>`).join(''))}</ul></section>`;
  bindSignSlots(el, reload);
  el.onclick = (e) => act(async () => {
    const a = e.target.closest('[data-rq]')?.dataset.rq; if (!a) return;
    if (a === 'print') { window.print(); return; }
    if (a === 'submit') await api.rpc('wh_request_submit', { p_id: r.id });
    else if (a === 'approve') await api.rpc('wh_request_decide', { p_id: r.id, p_approve: true, p_note: null, p_lines: null });
    else if (a === 'reject') { if (!await openForm({ title: 'رفض الطلب', draft: false, submitText: 'رفض', fields: [{ name: 'n', label: 'السبب', required: true, full: true }], onSubmit: (v) => api.rpc('wh_request_decide', { p_id: r.id, p_approve: false, p_note: v.n, p_lines: null }) })) return; }
    else if (a === 'cancel') { if (!await openForm({ title: 'إلغاء الطلب', draft: false, submitText: 'إلغاء الطلب', fields: [{ name: 'n', label: 'السبب', required: true, full: true }], onSubmit: (v) => api.rpc('wh_request_cancel', { p_id: r.id, p_reason: v.n }) })) return; }
    else if (a === 'receive') await api.rpc('wh_request_receive', { p_id: r.id, p_note: null });
    else if (a === 'issue') {
      const done = openForm({ title: 'صرف الطلب', draft: false, submitText: 'صرف', intro: 'اختر القسم الذي يُصرف منه كل صنف. الصرف يخصم من الرصيد ويُسجَّل في السجل.',
        fields: lines.map((l, i) => ({ name: 'loc' + i, label: `${nameOf(b.items, l.item_id)} (${num(l.qty_approved, 2)}) من قسم`, type: 'select', required: true, options: avail.map((v) => [v.id, `${v.name} (${v.code})`]) })),
        onSubmit: (v) => api.rpc('wh_request_issue', { p_id: r.id, p_picks: lines.map((l, i) => ({ line_id: l.id, location_id: v['loc' + i], batch_id: null, qty: l.qty_approved })) }) });
      lines.forEach((l, i) => scanInto('loc' + i, locOf(b), 'القسم'));
      const x = await done;
      if (!x) return;
    }
    saved('تم'); reload();
  });
}

// ---------- الجرد ----------
export async function renderCounts(el, id) {
  let b, cs, due;
  try { [b, cs, due] = await Promise.all([base(), api.get('wh_counts', { select: '*', order: 'started_at.desc' }), api.get('v_wh_count_due', { select: '*', order: 'name.asc', limit: 500 })]); } catch (e) { fail(el, 'الجرد', e); return; }
  const canEdit = api.can('edit'), canApprove = api.can('approve_maintenance'), reload = () => renderCounts(el, id);
  const c = id && cs.find((x) => x.id === id);
  if (!c) {
    el.innerHTML = html`${raw(head('الجرد', 'counts', canEdit ? html`<button class="btn btn-primary" data-cn="new">${icon('plus')}<span>بدء جرد</span></button>` : ''))}
      ${raw(due.length ? html`<section class="panel warn"><header><h2>مستحق للجرد <span class="count num">${num(due.length)}</span></h2></header><p class="pad">${raw(due.map((d) => html`<span class="tag">${nameOf(b.wh, d.warehouse_id)} › ${d.name} ${d.days_since == null ? '(لم يُجرد)' : '(منذ ' + num(d.days_since) + ' يوم)'}</span>`).join(' '))}</p></section>` : '')}
      <section class="panel">${raw(cs.length ? html`<div class="table-wrap"><table class="log"><thead><tr><th>الرقم</th><th>الحالة</th><th>المستودع</th><th>الأقسام</th><th>البداية</th></tr></thead><tbody>
        ${raw(cs.map((x) => html`<tr><td><a href="#/warehouse/counts/${x.id}" class="num"><b>${x.count_no}</b></a></td><td><span class="tag">${x.status === 'approved' ? 'معتمد' : x.status === 'cancelled' ? 'ملغي' : x.status === 'review' ? 'للمراجعة' : 'جارٍ'}</span></td><td>${nameOf(b.wh, x.warehouse_id)}</td><td>${x.location_ids.map((i) => nameOf(b.locs, i)).join('، ')}</td><td class="num">${dateTime(x.started_at)}</td></tr>`).join(''))}</tbody></table></div>` : '<p class="muted pad">لا جرد بعد.</p>')}</section>`;
    el.onclick = (e) => act(async () => {
      if (!e.target.closest('[data-cn=new]')) return;
      const done = openForm({ title: 'بدء جرد', draft: false, submitText: 'بدء', intro: 'الأقسام المختارة تُجمَّد (لا حركة عليها) حتى اعتماد الجرد.',
        fields: [{ name: 'loc', label: 'القسم', type: 'select', required: true, options: locOpts(b) }, { name: 'n', label: 'ملاحظة', full: true }],
        onSubmit: (v) => { const l = b.locs.find((y) => y.id === v.loc); return api.rpc('wh_count_start', { p_warehouse: l.warehouse_id, p_locations: '{' + v.loc + '}', p_notes: v.n || null }); } });
      scanInto('loc', locOf(b), 'القسم'); const x = await done;
      if (x) { saved('بدأ الجرد'); location.hash = '#/warehouse/counts/' + x.id; }
    });
    return;
  }
  const lines = await api.get('wh_count_lines', { select: '*', count_id: `eq.${c.id}`, order: 'id.asc' });
  const open = c.status === 'open';
  const diff = (l) => (l.counted_qty == null ? null : Number(l.counted_qty) - Number(l.expected_qty));
  el.innerHTML = html`${raw(tabs('counts'))}<div class="no-print print-bar"><a class="back" href="#/warehouse/counts">${icon('back')}<span>الجرد</span></a><div class="btn-row">
    ${raw((open && canEdit ? html`<button class="btn" data-cn="scan">${icon('camera')}<span>مسح صنف</span></button><button class="btn" data-cn="add">+ صنف وُجد</button><button class="btn btn-primary" data-cn="finish">إنهاء العدّ</button>` : '') + (c.status === 'review' && canApprove ? html`<button class="btn btn-primary" data-cn="approve">اعتماد وتصحيح الأرصدة</button>` : '')
      + (['open', 'review'].includes(c.status) && canEdit ? html`<button class="btn" data-cn="cancel">إلغاء</button>` : ''))}</div></div>
    <div class="page-head"><div><h1>${c.count_no}</h1><p class="muted small">${nameOf(b.wh, c.warehouse_id)} · ${c.location_ids.map((i) => nameOf(b.locs, i)).join('، ')} · ${c.status === 'open' ? 'جارٍ العدّ' : c.status === 'review' ? 'للمراجعة' : c.status === 'approved' ? 'معتمد' : 'ملغي'}</p></div></div>
    <section class="panel"><div class="table-wrap"><table class="log"><thead><tr><th>القسم</th><th>الصنف</th><th>المتوقع</th><th>المعدود</th><th>الفرق</th></tr></thead><tbody>
      ${raw(lines.map((l) => { const d = diff(l); return html`<tr><td>${nameOf(b.locs, l.location_id)}</td><td>${nameOf(b.items, l.item_id)}</td><td class="num">${num(l.expected_qty, 2)}</td>
        <td>${raw(open && canEdit ? html`<input class="num" type="number" step="any" min="0" inputmode="decimal" style="width:6rem" data-line="${l.id}" data-loc="${l.location_id}" data-item="${l.item_id}" data-batch="${l.batch_id || ''}" value="${l.counted_qty ?? ''}">` : num(l.counted_qty, 2))}</td>
        <td class="num ${d ? (d < 0 ? 'bad' : 'warn') : ''}">${d == null ? '—' : num(d, 2)}</td></tr>`; }).join(''))}</tbody></table></div></section>`;
  el.addEventListener('change', (e) => act(async () => {
    const i = e.target.closest('[data-line]'); if (!i || i.value === '') return;
    await api.rpc('wh_count_line_set', { p_count: c.id, p_location: i.dataset.loc, p_item: i.dataset.item, p_batch: i.dataset.batch || null, p_qty: Number(i.value), p_note: null }); toast('حُفظ العدّ');
  }), { once: false });
  el.onclick = (e) => act(async () => {
    const a = e.target.closest('[data-cn]')?.dataset.cn; if (!a) return;
    if (a === 'scan') {
      const code = await scanCode({ title: 'مسح صنف للعدّ' }); if (!code) return;
      const it = findItem(b.items, code), ins = it ? [...el.querySelectorAll(`[data-item="${it.id}"]`)] : [];
      if (!ins.length) { toast(it ? `${it.name} غير موجود في قائمة هذا الجرد. استعمل «+ صنف وُجد».` : `الباركود ${code} غير مسجل.`, 'error'); return; }
      const i = ins.find((x) => x.value === '') || ins[0]; i.scrollIntoView({ block: 'center' }); i.focus(); i.select(); return;
    }
    if (a === 'finish') await api.rpc('wh_count_finish', { p_id: c.id });
    else if (a === 'approve') await api.rpc('wh_count_approve', { p_id: c.id, p_note: null });
    else if (a === 'cancel') { if (!await openForm({ title: 'إلغاء الجرد', draft: false, fields: [{ name: 'n', label: 'السبب', required: true, full: true }], onSubmit: (v) => api.rpc('wh_count_cancel', { p_id: c.id, p_reason: v.n }) })) return; }
    else if (a === 'add') {
      const done = openForm({ title: 'صنف وُجد غير مسجّل', draft: false, fields: [{ name: 'loc', label: 'القسم', type: 'select', required: true, options: c.location_ids.map((i) => [i, nameOf(b.locs, i)]) },
        { name: 'itm', label: 'الصنف', type: 'select', required: true, options: b.items.map((i) => [i.id, i.name]) }, { name: 'q', label: 'الكمية', type: 'number', decimal: true, required: true }],
        onSubmit: (v) => api.rpc('wh_count_line_set', { p_count: c.id, p_location: v.loc, p_item: v.itm, p_batch: null, p_qty: v.q, p_note: 'وُجد' }) });
      scanInto('itm', itmOf(b)); if (!await done) return;
    }
    saved('تم'); reload();
  });
}

// ---------- مسح باركود: يفتح الصنف أو القسم أو الأصل ----------
export async function renderGo(el, code) {
  const canEdit = api.can('edit');
  const scan = async () => { const c = await scanCode({ title: 'مسح صنف أو قسم أو أصل' }); if (c) { const h = '#/warehouse/go/' + encodeURIComponent(c); if (location.hash === h) renderGo(el, c); else location.hash = h; } };
  const scanBtn = html`<button class="btn btn-primary" data-go="scan">${icon('camera')}<span>مسح باركود</span></button>`;
  if (!code) {
    el.innerHTML = html`${raw(tabs('go'))}<div class="empty"><h1>مسح باركود</h1><p>امسح ملصق صنف أو قسم أو أصل، أو باركود المورد على الكرتون.</p>${raw(scanBtn)}</div>`;
    el.onclick = (e) => { if (e.target.closest('[data-go=scan]')) scan(); }; return;
  }
  try { code = decodeURIComponent(code); } catch (_) { /* رمز فيه % */ }
  let b, as;
  try { [b, as] = await Promise.all([base(), api.get('wh_assets', { select: 'id,barcode,asset_no', barcode: `eq.${code.toUpperCase()}`, limit: 1 })]); } catch (e) { fail(el, 'مسح باركود', e); return; }
  if (as[0]) { location.replace('#/warehouse/assets/' + as[0].id); return; }
  const it = findItem(b.items, code), loc = it ? null : findLoc(b.locs, code), reload = () => renderGo(el, code);
  if (!it && !loc) {
    el.innerHTML = html`${raw(tabs('go'))}<div class="empty"><h1>الباركود غير مسجل</h1><p class="num" dir="ltr">${code}</p><div class="btn-row" style="justify-content:center">${raw(scanBtn)}${raw(canEdit && !/^(WH|AS|IT)-/i.test(code) ? '<button class="btn" data-go="new">إضافة صنف بهذا الباركود</button>' : '')}</div></div>`;
    el.onclick = (e) => act(async () => {
      const k = e.target.closest('[data-go]')?.dataset.go;
      if (k === 'scan') scan();
      else if (k === 'new') { const cats = await api.get('wh_categories', { select: '*', is_active: 'eq.true', order: 'name.asc' }); if (await itemForm(null, cats, { barcode: code })) { saved('تمت إضافة الصنف'); reload(); } }
    });
    return;
  }
  const photo = it ? (await latestPhotos(it.id))[it.id] : null;
  const rows = await api.get('v_wh_balance', { select: '*', [it ? 'item_id' : 'location_id']: `eq.${(it || loc).id}`, order: it ? 'location_name.asc' : 'item_name.asc', limit: 500 });
  const tot = rows.reduce((n, r) => n + Number(r.qty), 0);
  const wname = (id) => nameOf(b.wh, id);
  const ops = !canEdit || (loc && loc.is_structural) ? [] : [['receipt', 'استلام'], ...(rows.length ? [['issue', 'صرف'], ['transfer', 'نقل']] : [])];
  el.innerHTML = html`${raw(tabs('go'))}<div class="page-head row"><div><h1>${(it || loc).name} <span class="code num">${(it || loc).barcode}</span></h1><p class="muted small">${it ? `الرصيد ${num(tot, 2)} ${it.unit || ''} · الحد الأدنى ${num(it.min_qty, 2)}` : `${wname(loc.warehouse_id)} · ${num(rows.length)} صنف`}</p></div>
    <div class="btn-row no-print">${raw(ops.map(([k, t]) => html`<button class="btn" data-go="${k}">${t}</button>`).join(''))}${raw(scanBtn)}</div></div>
    ${raw(it && (photo || api.can('create')) ? html`<div class="wh-photo">${raw(photo ? html`<img data-photo="${photo}" alt="صورة ${it.name}">` : '')}${raw(api.can('create') ? html`<button class="btn no-print" data-go="photo">${icon('camera')}<span>${photo ? 'تغيير الصورة' : 'إضافة صورة'}</span></button>` : '')}</div>` : '')}
    <section class="panel"><header><h2>${it ? 'أين يوجد' : 'الموجود في القسم'}</h2></header>${raw(rows.length ? html`<div class="table-wrap"><table class="log"><thead><tr><th>${it ? 'القسم' : 'الصنف'}</th><th>الدفعة</th><th>الصلاحية</th><th>الكمية</th></tr></thead><tbody>
      ${raw(rows.map((r) => html`<tr><td>${it ? `${wname(r.warehouse_id)} › ${r.location_name}` : r.item_name}</td><td class="num">${r.batch_code || '—'}</td><td class="num">${r.expiry_date ? date(r.expiry_date) : '—'}</td><td class="num">${num(r.qty, 2)} ${r.unit || ''}</td></tr>`).join(''))}</tbody></table></div>` : '<p class="muted pad">لا رصيد.</p>')}</section>`;
  showPhotos(el);
  el.onclick = (e) => act(async () => {
    const k = e.target.closest('[data-go]')?.dataset.go; if (!k) return;
    if (k === 'scan') { scan(); return; }
    if (k === 'photo') { if (await addPhoto(it.id)) { saved('تم حفظ صورة الصنف'); reload(); } return; }
    const v = it ? { itm: it.id, ...(k !== 'receipt' && rows.length === 1 ? { from: rows[0].location_id, batch: rows[0].batch_code } : {}) } : { [k === 'receipt' ? 'to' : 'from']: loc.id, ...(k !== 'receipt' && rows.length === 1 ? { itm: rows[0].item_id, batch: rows[0].batch_code } : {}) };
    if (await moveForm(b, k, v)) { saved('تم تسجيل الحركة'); reload(); }
  });
}

// ---------- الأصول والعهدة ----------
export async function renderAssets(el, id) {
  let b, assets, emps, unsigned;
  try { [b, assets, emps, unsigned] = await Promise.all([base(), api.get('wh_assets', { select: '*', order: 'asset_no.asc' }), api.get('employees', { select: 'id,full_name', deleted_at: 'is.null', order: 'full_name.asc' }), api.get('v_wh_asset_unsigned', { select: '*', order: 'at.desc', limit: 500 })]); } catch (e) { fail(el, 'الأصول', e); return; }
  const canEdit = api.can('edit'), reload = () => renderAssets(el, id);
  const assetForm = (a) => openForm({ title: a ? 'تعديل الأصل' : 'أصل جديد', draft: false, recordId: a?.id,
    fields: [{ name: 'name', label: 'اسم الأصل', required: true, full: true }, { name: 'category', label: 'النوع' }, { name: 'serial', label: 'الرقم التسلسلي', dir: 'ltr' },
      { name: 'company', label: 'الشركة', type: 'select', placeholder: '— اختر —', options: b.companies.map((c) => [c.id, c.name]) }, { name: 'site', label: 'المزرعة / الموقع', type: 'select', placeholder: '— بدون —', options: b.sites.map((s) => [s.id, s.name]) },
      { name: 'wh', label: 'المستودع', type: 'select', placeholder: '— بدون —', options: b.wh.map((w) => [w.id, w.name]) }, { name: 'loc', label: 'القسم', type: 'select', placeholder: '— بدون —', options: locOpts(b) },
      { name: 'pdate', label: 'تاريخ الشراء', type: 'date' }, { name: 'cost', label: 'التكلفة', type: 'number', decimal: true }, { name: 'notes', label: 'ملاحظات', type: 'textarea', rows: 2, full: true }],
    values: a ? { name: a.name, category: a.category, serial: a.serial_no, company: a.company_id, site: a.site_id, wh: a.warehouse_id, loc: a.location_id, pdate: a.purchase_date, cost: a.purchase_cost, notes: a.notes } : {},
    onSubmit: (v) => api.rpc('wh_asset_save', { p_id: a?.id || null, p_name: v.name, p_category: v.category || null, p_serial: v.serial || null, p_company: v.company || null, p_site: v.site || null, p_warehouse: v.wh || null, p_location: v.loc || null, p_purchase_date: v.pdate || null, p_cost: v.cost ?? null, p_notes: v.notes || null }) });
  const a = id && assets.find((x) => x.id === id);
  if (!a) {
    const st = el._asSt || (el._asSt = { q: '', s: '', site: '' });
    const draw = () => {
      const w = st.q.trim().toLowerCase().split(/\s+/).filter(Boolean);
      const rows = assets.filter((x) => x.is_active && (!st.s || x.status === st.s) && (!st.site || x.site_id === st.site) && w.every((t) => (x.name + ' ' + x.asset_no + ' ' + (x.serial_no || '') + ' ' + (x.holder_name || '')).toLowerCase().includes(t)));
      el.innerHTML = html`${raw(head('الأصول والعهدة', 'assets', canEdit ? html`<button class="btn btn-primary" data-as="new">${icon('plus')}<span>أصل جديد</span></button>` : ''))}
        ${raw(unsigned.length ? html`<section class="panel warn"><header><h2>تسليم بلا توقيع <span class="count num">${num(unsigned.length)}</span></h2></header><p class="pad">${raw(unsigned.map((u) => html`<a class="tag" href="#/warehouse/assets/${u.asset_id}">${u.asset_no} ${u.name}</a>`).join(' '))}</p></section>` : '')}
        <form class="filters" data-f><label><span>بحث</span><input type="search" name="q" value="${st.q}"></label><label><span>الحالة</span><select name="s"><option value="">الكل</option>${raw(Object.entries(AST).map(([k, v]) => html`<option value="${k}" ${raw(k === st.s ? 'selected' : '')}>${v}</option>`).join(''))}</select></label>
          <label><span>المزرعة</span><select name="site"><option value="">الكل</option>${raw(b.sites.map((s) => html`<option value="${s.id}" ${raw(s.id === st.site ? 'selected' : '')}>${s.name}</option>`).join(''))}</select></label></form>
        <section class="panel">${raw(rows.length ? html`<div class="table-wrap"><table class="log"><thead><tr><th>الرقم</th><th>الأصل</th><th>الحالة</th><th>عند</th><th>الموقع</th></tr></thead><tbody>
          ${raw(rows.map((x) => html`<tr><td class="num"><a href="#/warehouse/assets/${x.id}"><b>${x.asset_no}</b></a></td><td>${x.name}</td><td><span class="tag">${AST[x.status]}</span></td><td>${x.holder_name || '—'}</td><td>${nameOf(b.sites, x.site_id)}</td></tr>`).join(''))}</tbody></table></div>` : '<p class="muted pad">لا أصول بهذه التصفية.</p>')}</section>`;
      const f = el.querySelector('[data-f]'); f.addEventListener('submit', (e) => e.preventDefault());
      f.addEventListener('input', (e) => { st.q = f.q.value; st.s = f.s.value; st.site = f.site.value; const p = e.target.name === 'q' ? f.q.selectionStart : null; draw(); if (p !== null) { const q = el.querySelector('[name=q]'); q.focus(); q.setSelectionRange(p, p); } });
    };
    draw();
    el.onclick = (e) => act(async () => { if (e.target.closest('[data-as=new]')) { const x = await assetForm(null); if (x) { saved('تمت إضافة الأصل'); location.hash = '#/warehouse/assets/' + x.id; } } });
    return;
  }
  const ev = await api.get('wh_asset_events', { select: '*', asset_id: `eq.${a.id}`, order: 'at.desc' });
  const sigs = {}; await Promise.all(ev.filter((x) => ['handover', 'return'].includes(x.event_type)).slice(0, 3).map(async (x) => { sigs[x.id] = await loadSignatures('other', 'wh_asset_event:' + x.id); }));
  el.innerHTML = html`${raw(tabs('assets'))}<div class="no-print print-bar"><a class="back" href="#/warehouse/assets">${icon('back')}<span>الأصول</span></a><div class="btn-row">
    ${raw(canEdit && a.is_active ? html`<button class="btn btn-primary" data-as="${a.status === 'assigned' ? 'return' : 'handover'}">${a.status === 'assigned' ? 'استرجاع' : 'تسليم'}</button><button class="btn" data-as="move">نقل</button><button class="btn" data-as="check">تم الجرد</button><button class="btn" data-as="status">الحالة</button><button class="btn" data-as="edit">تعديل</button><button class="btn" data-as="arch">أرشفة</button>` : '')}
    <button class="btn" data-as="print">طباعة الملصق</button></div></div>
    <div class="page-head"><div><h1>${a.name} <span class="code num">${a.asset_no}</span> <span class="tag">${AST[a.status]}</span></h1><p class="muted small">${nameOf(b.sites, a.site_id)} · ${a.holder_name ? 'عند ' + a.holder_name : nameOf(b.locs, a.location_id)} · ${a.serial_no || ''} ${a.purchase_cost != null ? '· ' + money(a.purchase_cost) : ''} ${a.last_checked_at ? '· آخر جرد ' + date(a.last_checked_at) : ''}</p></div>
      <figure class="wh-label"><img src="${qrSvg(codeUrl(a.barcode), 4)}" width="96" height="96" alt="باركود ${a.barcode}"><figcaption><span class="num" dir="ltr">${a.barcode}</span></figcaption></figure></div>
    <section class="panel"><header><h2>السجل</h2></header><ul class="pad">${raw(ev.map((x) => html`<li><span class="num">${dateTime(x.at)}</span> · ${x.actor_name} · <b>${{ register: 'تسجيل', handover: 'تسليم', return: 'استرجاع', move: 'نقل', status: 'تغيير حالة', check: 'جرد', note: 'ملاحظة' }[x.event_type]}</b> ${x.holder_name ? '(' + x.holder_name + ')' : ''} ${x.note || ''}
      ${raw(['handover', 'return'].includes(x.event_type) && sigs[x.id] ? html`<div class="sg-row">${raw(signSlot('requester', sigs[x.id].requester, { entityType: 'other', entityId: 'wh_asset_event:' + x.id, title: x.event_type === 'handover' ? 'توقيع المستلِم' : 'توقيع المُسترجِع' }))}</div>` : '')}</li>`).join(''))}</ul></section>`;
  bindSignSlots(el, reload);
  el.onclick = (e) => act(async () => {
    const k = e.target.closest('[data-as]')?.dataset.as; if (!k) return;
    if (k === 'print') { window.print(); return; }
    if (k === 'edit') { if (await assetForm(a)) { saved('تم'); reload(); } return; }
    let x;
    if (k === 'handover') x = await openForm({ title: 'تسليم الأصل', draft: false, intro: 'بعد الحفظ تظهر خانة توقيع المستلِم في السجل.', fields: [{ name: 'emp', label: 'الموظف', type: 'select', placeholder: '— أو اكتب الاسم —', options: emps.map((m) => [m.id, m.full_name]) }, { name: 'nm', label: 'الاسم (إن لم يكن موظفاً)' }, { name: 'n', label: 'ملاحظة', full: true }],
      onSubmit: (v) => api.rpc('wh_asset_handover', { p_id: a.id, p_employee: v.emp || null, p_holder_name: v.nm || null, p_vehicle: null, p_site: null, p_note: v.n || null }) });
    else if (k === 'return') x = await openForm({ title: 'استرجاع الأصل', draft: false, fields: [{ name: 'loc', label: 'يُحفظ في قسم', type: 'select', placeholder: '— بدون —', options: locOpts(b).filter(([i]) => b.locs.find((l) => l.id === i)?.warehouse_id === a.warehouse_id) }, { name: 'n', label: 'ملاحظة', full: true }],
      onSubmit: (v) => api.rpc('wh_asset_return', { p_id: a.id, p_location: v.loc || null, p_note: v.n || null }) });
    else if (k === 'move') x = await openForm({ title: 'نقل الأصل', draft: false, fields: [{ name: 'site', label: 'المزرعة', type: 'select', placeholder: '— بدون —', options: b.sites.map((s) => [s.id, s.name]) }, { name: 'wh', label: 'المستودع', type: 'select', placeholder: '— بدون —', options: b.wh.map((w) => [w.id, w.name]) }, { name: 'loc', label: 'القسم', type: 'select', placeholder: '— بدون —', options: locOpts(b) }, { name: 'n', label: 'ملاحظة', full: true }],
      values: { site: a.site_id, wh: a.warehouse_id, loc: a.location_id }, onSubmit: (v) => api.rpc('wh_asset_move', { p_id: a.id, p_site: v.site || null, p_warehouse: v.wh || null, p_location: v.loc || null, p_note: v.n || null }) });
    else if (k === 'check') x = await api.rpc('wh_asset_check', { p_id: a.id, p_note: null });
    else if (k === 'status') x = await openForm({ title: 'تغيير الحالة', draft: false, fields: [{ name: 's', label: 'الحالة', type: 'select', required: true, options: [['in_stock', 'في المخزن'], ['maintenance', 'في الصيانة'], ['lost', 'مفقود'], ['retired', 'مستبعد']] }, { name: 'n', label: 'السبب (إلزامي للمفقود والمستبعد)', full: true }],
      onSubmit: (v) => api.rpc('wh_asset_status', { p_id: a.id, p_status: v.s, p_note: v.n || null }) });
    else if (k === 'arch') x = await openForm({ title: 'أرشفة الأصل', draft: false, submitText: 'أرشفة', fields: [{ name: 'n', label: 'السبب', required: true, full: true }], onSubmit: (v) => api.rpc('wh_asset_archive', { p_id: a.id, p_reason: v.n, p_restore: false }) });
    if (x) { saved('تم'); reload(); }
  });
}

// ---------- المزارع: كل شيء داخل المزرعة ----------
export async function renderFarms(el, id) {
  let sum;
  try { sum = await api.get('v_farm_summary', { select: '*', order: 'site_name.asc', limit: 200 }); } catch (e) { fail(el, 'المزارع', e); return; }
  const tot = (s) => Number(s.cost_maintenance) + Number(s.cost_oil) + Number(s.cost_tires) + Number(s.cost_batteries) + Number(s.purchase_orders_total) + Number(s.warehouse_issues_cost);
  const s = id && sum.find((x) => x.site_id === id);
  if (!s) {
    const act1 = sum.filter((x) => x.is_active);
    const by = {}; act1.forEach((x) => { (by[x.company_name || '—'] ||= []).push(x); });
    el.innerHTML = html`<div class="page-head row"><h1>المزارع</h1></div>
      ${raw(Object.entries(by).map(([c, list]) => html`<section class="panel"><header><h2>${c}</h2><span class="count num">${money(list.reduce((a, x) => a + tot(x), 0))}</span></header><div class="wh-cards">${raw(list.map((x) => html`<a class="wh-card" href="#/farms/${x.site_id}"><b>${x.site_name}</b>
        <small>سيارات: <span class="num">${num(x.vehicles_total)}</span> (تعمل ${num(x.vehicles_working)})</small><small>مستودعات: <span class="num">${num(x.warehouses)}</span> · أصول: <span class="num">${num(x.assets_total)}</span></small>
        <small>التكلفة: <b class="num">${money(tot(x))}</b></small>${raw(Number(x.open_requests) ? html`<small class="warn">طلبات مفتوحة: ${num(x.open_requests)}</small>` : '')}</a>`).join(''))}</div></section>`).join(''))}`;
    return;
  }
  const [veh, whs, assets, reqs, pos] = await Promise.all([api.get('vehicles', { select: 'id,code,plate_no,make,model,op_status,odometer', site_id: `eq.${s.site_id}`, deleted_at: 'is.null', order: 'plate_no.asc' }),
    api.get('wh_warehouses', { select: 'id,code,name', site_id: `eq.${s.site_id}`, is_active: 'eq.true', order: 'wh_seq.asc' }), api.get('wh_assets', { select: 'id,asset_no,name,status,holder_name', site_id: `eq.${s.site_id}`, is_active: 'eq.true', order: 'asset_no.asc' }),
    api.get('wh_requests', { select: 'id,request_no,status,purpose', site_id: `eq.${s.site_id}`, status: 'in.(submitted,approved,issued)', order: 'created_at.desc' }),
    api.get('purchase_orders', { select: 'id,po_no,supplier_name,total,status,cost_center', is_active: 'eq.true', order: 'po_seq.desc' }).catch(() => [])]);
  const mypos = pos.filter((p) => p.cost_center && p.cost_center.toLowerCase().includes(s.site_name.toLowerCase()));
  const OPS = { working: 'تعمل', stopped: 'متوقفة', under_maintenance: 'تحت الصيانة', accident_damaged: 'متضررة' };
  const kv = (k, v) => html`<div class="wh-kv"><span>${k}</span><b class="num">${v}</b></div>`;
  el.innerHTML = html`<div class="no-print print-bar"><a class="back" href="#/farms">${icon('back')}<span>المزارع</span></a></div>
    <div class="page-head"><div><h1>${s.site_name}</h1><p class="muted small">${s.company_name || ''}</p></div></div>
    <section class="panel"><header><h2>التكلفة الإجمالية <span class="count num">${money(tot(s))}</span></h2></header><div class="wh-cards pad">
      ${raw(kv('صيانة', money(s.cost_maintenance)) + kv('زيوت', money(s.cost_oil)) + kv('كفرات', money(s.cost_tires)) + kv('بطاريات', money(s.cost_batteries)) + kv('أوامر الشراء المعتمدة', money(s.purchase_orders_total)) + kv('مصروف من المستودعات', money(s.warehouse_issues_cost)) + kv('قيمة المخزون الحالي', money(s.stock_value)))}</div></section>
    <section class="panel"><header><h2>السيارات <span class="count num">${num(veh.length)}</span></h2></header>${raw(veh.length ? html`<div class="table-wrap"><table class="log"><thead><tr><th>اللوحة</th><th>السيارة</th><th>الحالة</th><th>العداد</th></tr></thead><tbody>${raw(veh.map((v) => html`<tr><td><a href="#/vehicles/${v.id}"><b>${v.plate_no}</b></a></td><td>${v.make || ''} ${v.model || ''}</td><td>${OPS[v.op_status]}</td><td class="num">${num(v.odometer)}</td></tr>`).join(''))}</tbody></table></div>` : '<p class="muted pad">لا سيارات مرتبطة بهذه المزرعة.</p>')}</section>
    <section class="panel"><header><h2>المستودعات <span class="count num">${num(whs.length)}</span></h2></header><p class="pad">${raw(whs.length ? whs.map((w) => html`<a class="tag" href="#/warehouse/${w.id}">${w.name} ${w.code}</a>`).join(' ') : 'لا مستودعات.')}</p></section>
    <section class="panel"><header><h2>الأصول <span class="count num">${num(assets.length)}</span></h2></header><p class="pad">${raw(assets.length ? assets.map((x) => html`<a class="tag" href="#/warehouse/assets/${x.id}">${x.asset_no} ${x.name}${x.holder_name ? ' · ' + x.holder_name : ''}</a>`).join(' ') : 'لا أصول.')}</p></section>
    <section class="panel"><header><h2>طلبات الصرف المفتوحة <span class="count num">${num(reqs.length)}</span></h2></header><p class="pad">${raw(reqs.length ? reqs.map((q) => html`<a class="tag" href="#/warehouse/requests/${q.id}">${q.request_no} ${q.purpose || ''}</a>`).join(' ') : 'لا طلبات مفتوحة.')}</p></section>
    <section class="panel"><header><h2>المشتريات والموردون <span class="count num">${num(mypos.length)}</span></h2></header><p class="pad">${raw(mypos.length ? mypos.map((p) => html`<a class="tag" href="#/purchase/${p.id}">${p.po_no} ${p.supplier_name} · ${money(p.total)}</a>`).join(' ') : 'لا أوامر شراء بمركز تكلفة باسم هذه المزرعة.')}</p></section>`;
}
