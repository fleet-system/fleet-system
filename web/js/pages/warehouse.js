// المستودعات (1.45، 0033): مستودعات + أقسام/رفوف بشجرة + أصناف + باركود (QR) وملصقات للطباعة. المرحلة 1: بدون كميات.
// القراءة بصلاحية view، والكتابة (دوال wh_*) للمدير أو من عنده edit. الحذف ممنوع: أرشفة بسبب.
import * as api from '../api.js';
import { html, raw, icon, toast } from '../ui.js';
import { num, errorText } from '../fmt.js';
import { openForm, confirmBox, saved } from '../form.js';
import qrcode from '../../vendor/qrcode-generator-1.4.4.js';
import * as ops from './warehouse-ops.js';
import { codeUrl, scanInto } from '../scan.js';
import { latestPhotos, showPhotos } from '../item-photo.js';

export const LOC_TYPES = { section: 'قسم', shelf: 'رف', container: 'حاوية/صندوق', quarantine: 'حجر', damaged: 'تالف' };
export const UNITS = ['حبة', 'كيس', 'كرتون', 'علبة', 'لتر', 'كجم', 'متر', 'طن', 'رول', 'طقم'];
const ERR = {
  NAME_EXISTS: 'هذا الاسم مستخدم من قبل.', NAME_REQUIRED: 'الاسم مطلوب.', COMPANY_REQUIRED: 'اختر الشركة.',
  SITE_NOT_IN_COMPANY: 'الموقع المختار ليس تابعاً لهذه الشركة.', CODE_EXISTS: 'رمز القسم مستخدم في هذا المستودع.',
  BAD_CODE: 'الرمز حروف إنجليزية كبيرة وأرقام وشرطة فقط (حتى 20 خانة)، مثل A1 أو A1-S2.', BAD_PARENT: 'القسم الأب غير صالح.',
  BARCODE_EXISTS: 'هذا الباركود مسجل لصنف آخر.', BAD_BARCODE: 'الباركود لا يبدأ بـ WH- (محجوز لباركود الأقسام).',
  HAS_ACTIVE_CHILDREN: 'يوجد تحته أقسام فعّالة؛ أرشفها أولاً.', REASON_REQUIRED: 'اكتب سبب الأرشفة.', PERMISSION_DENIED: 'ليست لديك صلاحية التعديل.',
};
const needsSql = (e) => /wh_|does not exist|schema cache/i.test(String(e?.message || ''));
const errMsg = (e) => { const m = String(e?.message || ''); const k = Object.keys(ERR).find((x) => m.includes(x)); return k ? ERR[k] : errorText(e); };

export function qrSvg(text, cell = 4) {
  const q = qrcode(0, 'M'); q.addData(String(text)); q.make();
  return q.createDataURL(cell, 0);
}
// ترتيب الأقسام كشجرة: [{...row, depth}]
export function buildTree(rows) {
  const by = new Map(); rows.forEach((r) => { const k = r.parent_id || ''; if (!by.has(k)) by.set(k, []); by.get(k).push(r); });
  const out = []; const ids = new Set(rows.map((r) => r.id));
  const walk = (pid, d) => (by.get(pid) || []).sort((a, b) => a.code.localeCompare(b.code)).forEach((r) => { out.push({ ...r, depth: d }); walk(r.id, d + 1); });
  walk('', 0);
  rows.filter((r) => r.parent_id && !ids.has(r.parent_id)).forEach((r) => out.push({ ...r, depth: 0 }));
  return out;
}

async function archive(kind, id, label) {
  const ok = await openForm({ title: `أرشفة ${label}`, submitText: 'أرشفة', draft: false, intro: 'لا يُحذف شيء: يُنقل إلى الأرشيف مع سبب ويمكن استرجاعه.',
    fields: [{ name: 'reason', label: 'السبب', required: true, full: true }], onSubmit: (v) => api.rpc('wh_archive', { p_kind: kind, p_id: id, p_reason: v.reason }) });
  return !!ok;
}

export async function warehouseForm(w, companies, sites) {
  return openForm({ title: w ? 'تعديل المستودع' : 'مستودع جديد', submitText: 'حفظ', recordId: w?.id,
    fields: [
      { name: 'name', label: 'اسم المستودع', required: true, full: true },
      { name: 'company_id', label: 'الشركة', type: 'select', required: true, placeholder: '— اختر الشركة —', options: companies.map((c) => [c.id, c.name]) },
      { name: 'site_id', label: 'الموقع (المزرعة)', type: 'select', placeholder: '— بدون —', options: sites.map((s) => [s.id, s.name]), help: 'يجب أن يتبع نفس الشركة.' },
      { name: 'address', label: 'العنوان / وصف المكان', full: true },
      { name: 'notes', label: 'ملاحظات', type: 'textarea', rows: 2, full: true },
    ],
    values: w || {},
    onSubmit: (v) => api.rpc('wh_warehouse_save', { p_id: w?.id || null, p_name: v.name, p_company_id: v.company_id || null, p_site_id: v.site_id || null,
      p_address: v.address || null, p_lat: w?.lat ?? null, p_lng: w?.lng ?? null, p_notes: v.notes || null }),
  });
}

export async function locationForm(w, rows, loc) {
  const parents = buildTree(rows.filter((r) => r.is_active && r.id !== loc?.id));
  return openForm({ title: loc ? 'تعديل القسم' : 'قسم / رف جديد', recordId: loc?.id,
    intro: loc ? 'الرمز والباركود لا يتغيران بعد الإنشاء (حتى لا يبطل الملصق المطبوع).' : 'الباركود يُبنى تلقائياً: <b class="num">' + w.code + '-الرمز</b>.',
    fields: [
      { name: 'name', label: 'الاسم', required: true, full: true },
      ...(loc ? [] : [
        { name: 'code', label: 'الرمز (إنجليزي)', required: true, dir: 'ltr', help: 'مثل A1 أو B2-S1' },
        { name: 'parent_id', label: 'داخل', type: 'select', placeholder: '— مباشرة في المستودع —', options: parents.map((p) => [p.id, '— '.repeat(p.depth) + p.name + ' (' + p.code + ')']) },
      ]),
      { name: 'loc_type', label: 'النوع', type: 'select', placeholder: false, options: Object.entries(LOC_TYPES) },
      { name: 'count_days', label: 'جرد دوري كل (يوم)', type: 'number' },
      { name: 'is_structural', label: 'قسم تنظيمي فقط (لا تُخزَّن فيه أصناف مباشرة)', type: 'checkbox', full: true },
      { name: 'exclude', label: 'لا يُحسب من المتاح (حجر/تالف)', type: 'checkbox', full: true },
      { name: 'notes', label: 'ملاحظات', type: 'textarea', rows: 2, full: true },
    ],
    values: loc ? { ...loc, count_days: loc.count_every_days, exclude: loc.exclude_from_available } : { loc_type: 'section' },
    onSubmit: (v) => api.rpc('wh_location_save', { p_id: loc?.id || null, p_warehouse_id: w.id, p_parent_id: v.parent_id || null, p_code: v.code || loc?.code,
      p_name: v.name, p_loc_type: v.loc_type, p_structural: !!v.is_structural, p_exclude: !!v.exclude, p_count_days: v.count_days || null, p_notes: v.notes || null }),
  });
}

export async function itemForm(it, cats, preset = {}) {
  const done = openForm({ title: it ? 'تعديل الصنف' : 'صنف جديد', recordId: it?.id,
    intro: it ? 'الباركود ثابت بعد الإنشاء.' : 'اترك الباركود فارغاً ليُنشأ رقم داخلي (IT-000001)، أو امسح باركود المورد من الصنف.',
    fields: [
      { name: 'name', label: 'اسم الصنف', required: true, full: true },
      ...(it ? [] : [{ name: 'barcode', label: 'باركود المورد (اختياري)', dir: 'ltr', full: true }]),
      { name: 'category_id', label: 'التصنيف', type: 'select', placeholder: '— بدون —', options: cats.map((c) => [c.id, c.name]) },
      { name: 'unit', label: 'الوحدة', type: 'combo', options: UNITS },
      { name: 'min_qty', label: 'الحد الأدنى', type: 'number', decimal: true }, { name: 'reorder_qty', label: 'كمية إعادة الطلب', type: 'number', decimal: true },
      { name: 'last_cost', label: 'سعر الشراء (اختياري)', type: 'number', decimal: true },
      { name: 'track_batch', label: 'يُتتبع بالدفعات', type: 'checkbox' }, { name: 'track_expiry', label: 'له تاريخ صلاحية', type: 'checkbox' },
      { name: 'notes', label: 'ملاحظات', type: 'textarea', rows: 2, full: true },
    ],
    values: it || { unit: 'حبة', ...preset },
    onSubmit: (v) => api.rpc('wh_item_save', { p_id: it?.id || null, p_name: v.name, p_barcode: v.barcode || null, p_category_id: v.category_id || null, p_unit: v.unit || null,
      p_min_qty: v.min_qty ?? 0, p_reorder_qty: v.reorder_qty ?? 0, p_track_batch: !!v.track_batch, p_track_expiry: !!v.track_expiry, p_last_cost: v.last_cost ?? null, p_notes: v.notes || null }),
  });
  if (!it) scanInto('barcode', (c) => c, 'الباركود');
  return done;
}

// ملصقات الباركود: QR + الاسم + النص (للطباعة)
export function labelsHtml(list) {
  return html`<div class="wh-labels">${raw(list.map((l) => html`<figure class="wh-label"><img src="${qrSvg(codeUrl(l.code), 5)}" alt="باركود ${l.code}" width="110" height="110"><figcaption><b>${l.title}</b><span class="num" dir="ltr">${l.code}</span>${raw(l.sub ? html`<small>${l.sub}</small>` : '')}</figcaption></figure>`).join(''))}</div>`;
}

export async function renderWarehouse(el, id, sub) {
  if (id === 'stock') return ops.renderStock(el);
  if (id === 'receive') return ops.renderReceive(el, sub);
  if (id === 'requests') return ops.renderRequests(el, sub);
  if (id === 'counts') return ops.renderCounts(el, sub);
  if (id === 'assets') return ops.renderAssets(el, sub);
  if (id === 'go') return ops.renderGo(el, sub);
  if (id === 'import') return (await import('./warehouse-import.js')).renderImport(el);
  const canEdit = api.can('edit');
  let wh, locs, items, cats, companies, sites;
  try {
    [wh, locs, items, cats, companies, sites] = await Promise.all([
      api.get('wh_warehouses', { select: '*', order: 'wh_seq.asc' }), api.get('wh_locations', { select: '*', order: 'code.asc' }),
      api.get('wh_items', { select: '*', order: 'item_seq.asc' }), api.get('wh_categories', { select: '*', order: 'name.asc' }),
      api.get('companies', { select: 'id,name', is_active: 'eq.true', order: 'name.asc' }), api.get('sites', { select: 'id,name,company_id', is_active: 'eq.true', order: 'name.asc' }),
    ]);
  } catch (e) {
    el.innerHTML = needsSql(e) ? html`<div class="empty"><h1>المستودعات</h1><p>هذه الصفحة تحتاج تحديث قاعدة البيانات أولاً (0033).</p></div>` : html`<div class="empty"><h1>المستودعات</h1><p>${errorText(e)}</p></div>`;
    return;
  }
  const cname = (cid) => companies.find((c) => c.id === cid)?.name || '—';
  const sname = (sid) => sites.find((s) => s.id === sid)?.name || '—';
  const reload = () => renderWarehouse(el, id);
  const act = async (fn) => { try { await fn(); } catch (e) { toast(errMsg(e), 'error'); } };

  if (id === 'items-labels' || id === 'labels') {
    el.innerHTML = html`<div class="no-print print-bar"><a class="back" href="#/warehouse">${icon('back')}<span>المستودعات</span></a><div class="btn-row"><button class="btn btn-primary" data-wh="print">${icon('print')}<span>طباعة الملصقات</span></button></div></div>
      ${raw(labelsHtml(items.filter((i) => i.is_active).map((i) => ({ title: i.name, code: i.barcode, sub: i.item_no }))))}`;
    el.onclick = (e) => { if (e.target.closest('[data-wh=print]')) window.print(); };
    return;
  }
  const w = id && wh.find((x) => x.id === id);
  if (id && !w) { el.innerHTML = html`<div class="empty"><h1>المستودع غير موجود</h1><a class="btn btn-primary" href="#/warehouse">المستودعات</a></div>`; return; }

  if (w) {
    const mine = locs.filter((l) => l.warehouse_id === w.id);
    const tree = buildTree(mine.filter((l) => l.is_active));
    const old = mine.filter((l) => !l.is_active);
    el.innerHTML = html`<div class="no-print print-bar"><a class="back" href="#/warehouse">${icon('back')}<span>المستودعات</span></a>
      <div class="btn-row">${raw(canEdit ? html`<button class="btn btn-primary" data-wh="loc-new">${icon('plus')}<span>قسم / رف جديد</span></button><button class="btn" data-wh="wh-edit">${icon('edit')}<span>تعديل المستودع</span></button><button class="btn" data-wh="wh-arch">أرشفة</button>` : '')}
      <button class="btn" data-wh="print">${icon('print')}<span>طباعة الملصقات</span></button></div></div>
      <div class="page-head"><div><h1>${w.name} <span class="code num">${w.code}</span></h1><p class="muted small">${cname(w.company_id)} · ${sname(w.site_id)}${raw(w.address ? ' · ' + w.address : '')}</p></div></div>
      ${raw(w.is_active ? '' : html`<p class="form-error">هذا المستودع مؤرشف (${w.archive_reason || ''}).</p>`)}
      <section class="panel no-print"><header><h2>الأقسام والرفوف <span class="count num">${num(tree.length)}</span></h2></header>
        ${raw(tree.length ? html`<div class="table-wrap"><table class="log"><thead><tr><th>القسم</th><th>الرمز / الباركود</th><th>النوع</th><th>جرد كل</th><th></th></tr></thead><tbody>
          ${raw(tree.map((l) => html`<tr data-loc="${l.id}"><td style="padding-inline-start:${12 + l.depth * 22}px"><b>${l.name}</b>${raw(l.is_structural ? ' <span class="tag">تنظيمي</span>' : '')}${raw(l.exclude_from_available ? ' <span class="tag">خارج المتاح</span>' : '')}</td>
            <td class="num" dir="ltr">${l.barcode}</td><td>${LOC_TYPES[l.loc_type]}</td><td class="num">${l.count_every_days ? l.count_every_days + ' يوم' : '—'}</td>
            <td>${raw(canEdit ? html`<button class="btn btn-sm" data-wh="loc-edit" data-id="${l.id}">تعديل</button> <button class="btn btn-sm" data-wh="loc-arch" data-id="${l.id}">أرشفة</button>` : '')}</td></tr>`).join(''))}</tbody></table></div>` : '<p class="muted pad">لا توجد أقسام بعد. أضف أول قسم.</p>')}
        ${raw(old.length ? html`<details class="pad"><summary>الأقسام المؤرشفة (${num(old.length)})</summary>${raw(old.map((l) => html`<p>${l.name} <span class="num">${l.barcode}</span> · ${l.archive_reason || ''} ${raw(canEdit ? html`<button class="btn btn-sm" data-wh="loc-restore" data-id="${l.id}">استرجاع</button>` : '')}</p>`).join(''))}</details>` : '')}
      </section>
      ${raw(labelsHtml(tree.map((l) => ({ title: l.name, code: l.barcode, sub: w.name }))))}`;
    el.onclick = (e) => act(async () => {
      const b = e.target.closest('[data-wh]'); if (!b) return;
      const a = b.dataset.wh, loc = mine.find((l) => l.id === b.dataset.id);
      if (a === 'print') { window.print(); return; }
      if (a === 'loc-new') { if (await locationForm(w, mine)) { saved('تمت إضافة القسم'); reload(); } }
      else if (a === 'loc-edit') { if (await locationForm(w, mine, loc)) { saved('تم تعديل القسم'); reload(); } }
      else if (a === 'loc-arch') { if (await archive('location', loc.id, 'القسم ' + loc.name)) { saved('تمت الأرشفة'); reload(); } }
      else if (a === 'loc-restore') { await api.rpc('wh_archive', { p_kind: 'location', p_id: loc.id, p_reason: null, p_restore: true }); saved('تم الاسترجاع'); reload(); }
      else if (a === 'wh-edit') { if (await warehouseForm(w, companies, sites.filter((s) => true))) { saved('تم حفظ المستودع'); reload(); } }
      else if (a === 'wh-arch') { if (await archive('warehouse', w.id, 'المستودع ' + w.name)) { saved('تمت الأرشفة'); location.hash = '#/warehouse'; } }
    });
    return;
  }

  // الرئيسية: المستودعات + الأصناف
  const st = el._whSt || (el._whSt = { q: '', cat: '' });
  let photos = {}; latestPhotos().then((m) => { photos = m; if (Object.keys(m).length && el.querySelector('[data-wh-filters]') && !el.contains(document.activeElement)) draw(); });
  const active = wh.filter((x) => x.is_active);
  const cnt = (wid) => locs.filter((l) => l.warehouse_id === wid && l.is_active).length;
  const draw = () => {
    const words = st.q.trim().toLowerCase().split(/\s+/).filter(Boolean);
    const rows = items.filter((i) => i.is_active && (!st.cat || i.category_id === st.cat) && words.every((x) => (i.name + ' ' + i.barcode + ' ' + i.item_no).toLowerCase().includes(x)));
    const catName = (cid) => cats.find((c) => c.id === cid)?.name || '—';
    el.innerHTML = html`${raw(ops.tabs(''))}<div class="page-head row"><h1>المستودعات والأصناف</h1>
      <div class="btn-row">${raw(canEdit ? html`<button class="btn btn-primary" data-wh="wh-new">${icon('plus')}<span>مستودع جديد</span></button>` : '')}</div></div>
      <section class="panel"><header><h2>المستودعات <span class="count num">${num(active.length)}</span></h2></header>
        ${raw(active.length ? html`<div class="wh-cards">${raw(active.map((x) => html`<a class="wh-card" href="#/warehouse/${x.id}" data-wh-card="${x.id}"><b>${x.name}</b><span class="code num">${x.code}</span><small>${cname(x.company_id)}</small><small>${sname(x.site_id)} · <span class="num">${num(cnt(x.id))}</span> قسم</small></a>`).join(''))}</div>`
          : '<p class="muted pad">لا توجد مستودعات بعد. أضف أول مستودع واربطه بالشركة والمزرعة.</p>')}</section>
      <section class="panel"><header><h2>الأصناف <span class="count num">${num(rows.length)}</span></h2>
        <div class="btn-row no-print">${raw(canEdit ? html`<button class="btn btn-sm btn-primary" data-wh="item-new">${icon('plus')}<span>صنف جديد</span></button><button class="btn btn-sm" data-wh="cat-new">تصنيف جديد</button><a class="btn btn-sm" href="#/warehouse/import">إدخال من Excel</a>` : '')}<a class="btn btn-sm" href="#/warehouse/labels">ملصقات الباركود</a></div></header>
        <form class="filters" data-wh-filters><label><span>بحث</span><input type="search" name="q" value="${st.q}" placeholder="اسم أو باركود"></label>
          <label><span>التصنيف</span><select name="cat"><option value="">الكل</option>${raw(cats.filter((c) => c.is_active).map((c) => html`<option value="${c.id}" ${raw(c.id === st.cat ? 'selected' : '')}>${c.name}</option>`).join(''))}</select></label></form>
        ${raw(rows.length ? html`<div class="table-wrap"><table class="log"><thead><tr><th>الصنف</th><th>الباركود</th><th>التصنيف</th><th>الوحدة</th><th>الحد الأدنى</th><th></th></tr></thead><tbody>
          ${raw(rows.map((i) => html`<tr data-item="${i.id}"><td><a class="wh-item" href="#/warehouse/go/${encodeURIComponent(i.barcode)}">${raw(photos[i.id] ? html`<img data-photo="${photos[i.id]}" alt="">` : '')}<b>${i.name}</b></a></td><td class="num" dir="ltr">${i.barcode}</td><td>${catName(i.category_id)}</td><td>${i.unit}</td><td class="num">${num(i.min_qty)}</td>
            <td>${raw(canEdit ? html`<button class="btn btn-sm" data-wh="item-edit" data-id="${i.id}">تعديل</button> <button class="btn btn-sm" data-wh="item-arch" data-id="${i.id}">أرشفة</button>` : '')}</td></tr>`).join(''))}</tbody></table></div>` : '<p class="muted pad">لا توجد أصناف بهذه التصفية.</p>')}</section>`;
    showPhotos(el);
    const f = el.querySelector('[data-wh-filters]');
    f.addEventListener('submit', (e) => e.preventDefault());
    f.addEventListener('input', (e) => { st.q = f.q.value; st.cat = f.cat.value; const pos = e.target.name === 'q' ? f.q.selectionStart : null; draw(); if (pos !== null) { const q = el.querySelector('[name=q]'); q.focus(); q.setSelectionRange(pos, pos); } });
  };
  draw();
  el.onclick = (e) => act(async () => {
    const b = e.target.closest('[data-wh]'); if (!b) return;
    const a = b.dataset.wh, it = items.find((i) => i.id === b.dataset.id);
    if (a === 'wh-new') { const r = await warehouseForm(null, companies, sites); if (r?.id) { saved('تم إنشاء المستودع ' + r.code); location.hash = '#/warehouse/' + r.id; } }
    else if (a === 'item-new') { if (await itemForm(null, cats.filter((c) => c.is_active))) { saved('تمت إضافة الصنف'); reload(); } }
    else if (a === 'item-edit') { if (await itemForm(it, cats.filter((c) => c.is_active))) { saved('تم تعديل الصنف'); reload(); } }
    else if (a === 'item-arch') { if (await archive('item', it.id, 'الصنف ' + it.name)) { saved('تمت الأرشفة'); reload(); } }
    else if (a === 'cat-new') { const r = await openForm({ title: 'تصنيف جديد', draft: false, fields: [{ name: 'name', label: 'اسم التصنيف', required: true, full: true }], onSubmit: (v) => api.rpc('wh_category_save', { p_id: null, p_name: v.name }) }); if (r) { saved('تمت الإضافة'); reload(); } }
  });
}
