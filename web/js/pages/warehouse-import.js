// صفحة «إدخال الأصناف من Excel» (#/warehouse/import): قالب ← معاينة بأخطاء كل صف ← حفظ عبر wh_item_save وwh_move فقط.
import * as api from '../api.js';
import { html, raw, icon, toast } from '../ui.js';
import { num, errorText } from '../fmt.js';
import { readXlsx, writeXlsx, saveBlob } from '../xlsx.js';
import { COLS, readRows, plan, norm, openKey } from '../wh-import.js';
import { tabs } from './warehouse-ops.js';

const TAG = { new: 'جديد', exists: 'مسجل من قبل', same: 'كمية إضافية', error: 'خطأ' };
const ERR = { LOCATION_FROZEN: 'القسم تحت جرد الآن', BARCODE_EXISTS: 'الباركود مسجل لصنف آخر', NAME_EXISTS: 'الاسم مسجل من قبل', EXPIRY_MISMATCH: 'الدفعة مسجلة بتاريخ صلاحية مختلف', BATCH_REQUIRED: 'يلزم رقم دفعة', EXPIRY_REQUIRED: 'يلزم تاريخ صلاحية', PERMISSION_DENIED: 'ليست لديك صلاحية' };
const msg = (e) => { const k = Object.keys(ERR).find((x) => String(e?.message).includes(x)); return k ? ERR[k] : errorText(e); };

export async function renderImport(el) {
  if (!api.can('edit')) { el.innerHTML = '<div class="empty"><h1>ليست لديك صلاحية إدخال الأصناف</h1></div>'; return; }
  const load = async () => {
    const [items, cats, locs, mv] = await Promise.all([api.get('wh_items', { select: '*', is_active: 'eq.true', order: 'item_seq.asc' }), api.get('wh_categories', { select: '*', is_active: 'eq.true', order: 'name.asc' }),
      api.get('wh_locations', { select: 'id,name,barcode,is_structural', is_active: 'eq.true', order: 'barcode.asc' }), api.get('wh_movements', { select: 'id,idem_key', idem_key: 'like.opening:*', order: 'seq.asc' })]);
    return { items, cats, locs, opened: new Set(mv.map((m) => m.idem_key)) };
  };
  let ctx, rows = null, res = null, busy = false, file = '';
  try { ctx = await load(); } catch (e) { el.innerHTML = html`<div class="empty"><h1>إدخال الأصناف من Excel</h1><p>${errorText(e)}</p></div>`; return; }
  const todo = () => res.filter((r) => r.status === 'new' || (r.status !== 'error' && r.open && !r.open.done));
  const draw = (note = '') => {
    const n = (s) => res.filter((r) => r.status === s).length;
    el.innerHTML = html`${raw(tabs(''))}<div class="page-head row"><h1>إدخال الأصناف من Excel</h1><div class="btn-row"><button class="btn" data-im="tpl">${icon('table')}<span>تنزيل القالب</span></button>
      <label class="btn btn-primary">${icon('upload')}<span>اختيار الملف</span><input type="file" class="sr" data-im-file accept=".xlsx"></label></div></div>
      ${raw(note)}
      ${raw(!res ? html`<section class="panel"><ol class="pad"><li>نزّل القالب واملأ اسم كل صنف، والباقي اختياري.</li><li>إذا عندك كمية موجودة الآن، اكتب الكمية وباركود القسم (موجود في ورقة «الأقسام» داخل القالب).</li><li>ارفع الملف وراجع المعاينة قبل الحفظ.</li></ol><p class="pad muted small">رفع نفس الملف مرة ثانية لا يكرر الأصناف ولا الكميات، والأصناف المسجلة لا تتغير بياناتها.</p></section>`
      : html`<section class="panel"><header><h2>${file} <span class="count num">${num(res.length)}</span></h2><button class="btn btn-primary" data-im="save" ${raw(todo().length && !busy ? '' : 'disabled')}>${busy ? 'جارٍ الحفظ…' : `حفظ ${num(todo().length)} صف`}</button></header>
        <p class="pad"><span class="tag">جديد ${num(n('new'))}</span> <span class="tag">مسجل من قبل ${num(n('exists'))}</span> <span class="tag">كميات ${num(res.filter((r) => r.status !== 'error' && r.open && !r.open.done).length)}</span> <span class="tag ${n('error') ? 'bad' : ''}">أخطاء ${num(n('error'))}</span>${raw(n('error') ? ' <span class="muted small">الصفوف التي فيها أخطاء لا تُحفظ. صحّحها في الملف وارفعه مرة ثانية.</span>' : '')}</p>
        <div class="table-wrap"><table class="log wh-imp"><thead><tr><th>الصف</th><th>الصنف</th><th>الباركود</th><th>التصنيف</th><th>الكمية</th><th>القسم</th><th>الحالة</th></tr></thead><tbody>
        ${raw([...res].sort((a, b) => (b.status === 'error') - (a.status === 'error') || a.line - b.line).map((r) => html`<tr data-line="${r.line}" data-s="${r.status}"><td class="num">${r.line}</td><td><b>${r.name}</b></td><td class="num" dir="ltr">${r.def.barcode || 'تلقائي'}</td><td>${r.def.category || '—'}${raw(r.newCat ? ' <small class="muted">(جديد)</small>' : '')}</td>
          <td class="num">${r.open ? num(r.open.qty, 2) : '—'}</td><td class="num" dir="ltr">${r.open ? r.open.locCode : '—'}</td><td class="${r.status === 'error' ? 'bad' : ''}">${r.status === 'error' ? r.errors.join('، ') : TAG[r.status] + (r.open?.done ? ' (الكمية مسجلة من قبل)' : '')}</td></tr>`).join(''))}</tbody></table></div></section>`)}`;
  };
  const save = async () => {
    busy = true; draw();
    const ids = new Map(), cats = new Map(ctx.cats.map((c) => [norm(c.name), c.id])), bad = []; let nItems = 0, nQty = 0;
    const btn = el.querySelector('[data-im=save]'), list = todo(); let k = 0;
    for (const r of list) {
      if (btn) btn.textContent = `جارٍ الحفظ ${++k} من ${list.length}`;
      try {
        let id = r.itemId || ids.get(norm(r.name));
        if (!id) {
          if (r.status !== 'new') throw new Error('لم يُحفظ الصنف نفسه');
          const d = r.def; let cat = null;
          if (d.category) { cat = cats.get(norm(d.category)); if (!cat) { cat = (await api.rpc('wh_category_save', { p_id: null, p_name: d.category })).id; cats.set(norm(d.category), cat); } }
          id = (await api.rpc('wh_item_save', { p_id: null, p_name: d.name, p_barcode: d.barcode, p_category_id: cat, p_unit: d.unit || 'حبة', p_min_qty: d.min_qty ?? 0, p_reorder_qty: d.reorder_qty ?? 0,
            p_track_batch: d.track_batch, p_track_expiry: d.track_expiry, p_last_cost: d.last_cost, p_notes: d.notes })).id;
          nItems++;
        }
        ids.set(norm(r.name), id);
        if (r.open && !r.open.done) {
          const o = r.open; let bid = null;
          if (o.batch) bid = (await api.rpc('wh_batch_save', { p_item: id, p_code: o.batch, p_expiry: o.expiry })).id;
          await api.rpc('wh_move', { p_type: 'receipt', p_item: id, p_batch: bid, p_from: null, p_to: o.loc, p_qty: o.qty, p_cost: o.cost, p_reason: 'رصيد افتتاحي من Excel', p_vehicle: null, p_site: null, p_key: openKey(id, o.loc, o.batch) });
          nQty++;
        }
      } catch (e) { bad.push(`الصف ${r.line} (${r.name}): ${msg(e)}`); }
    }
    busy = false;
    try { ctx = await load(); } catch (_) { /* المعاينة تبقى كما هي */ }
    res = plan(rows, ctx);
    draw(html`<section class="panel ${bad.length ? 'warn' : ''}" data-im-done role="status"><p class="pad"><b>تم حفظ ${num(nItems)} صنف و${num(nQty)} كمية.</b> <a href="#/warehouse">فتح الأصناف</a></p>${raw(bad.length ? html`<ul class="pad">${raw(bad.map((x) => html`<li class="bad">${x}</li>`).join(''))}</ul>` : '')}</section>`);
  };
  draw();
  el.onchange = async (e) => {
    const f = e.target.closest('[data-im-file]')?.files[0]; if (!f) return;
    try { rows = readRows(await readXlsx(f)); } catch (_) { rows = null; }
    if (!rows?.length) { toast('لم أجد أصنافاً في الملف. استعمل القالب، وصيغة xlsx.', 'error'); e.target.value = ''; return; }
    file = f.name; res = plan(rows, ctx); draw();
  };
  el.onclick = (e) => {
    const a = e.target.closest('[data-im]')?.dataset.im;
    if (a === 'tpl') saveBlob(writeXlsx([{ name: 'الأصناف', columns: COLS.map(([k, header, type, width]) => ({ header, type, width, value: (r) => r[k] })), rows: [] },
      { name: 'الأقسام', columns: [{ header: 'باركود القسم', type: 'text', width: 20, value: (r) => r.barcode }, { header: 'الاسم', type: 'text', width: 30, value: (r) => r.name }], rows: ctx.locs.filter((l) => !l.is_structural) }]), 'قالب-أصناف-المستودع.xlsx');
    else if (a === 'save' && !busy) save();
  };
}
