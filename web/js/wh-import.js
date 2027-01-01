// إدخال أصناف المستودعات من Excel (1.59): منطق خالص بلا شبكة (يُختبر في tests/unit_js.mjs).
import { toWestern, parseDate } from './fmt.js';
import { serialToDate } from './xlsx.js';

export const COLS = [
  ['name', 'اسم الصنف', 'text', 34], ['barcode', 'باركود المورد', 'text', 20], ['category', 'التصنيف', 'text', 18], ['unit', 'الوحدة', 'text', 10],
  ['min_qty', 'الحد الأدنى', 'number', 12], ['reorder_qty', 'كمية إعادة الطلب', 'number', 16], ['last_cost', 'سعر الشراء', 'number', 12],
  ['track_batch', 'يتتبع بالدفعات (نعم/لا)', 'text', 20], ['track_expiry', 'له صلاحية (نعم/لا)', 'text', 18], ['notes', 'ملاحظات', 'text', 28],
  ['loc', 'باركود القسم', 'text', 18], ['qty', 'الكمية الموجودة', 'number', 15], ['batch', 'رقم الدفعة', 'text', 14], ['expiry', 'تاريخ الصلاحية', 'date', 14],
];
export const norm = (s) => toWestern(String(s ?? '')).trim().replace(/\s+/g, ' ').replace(/[أإآ]/g, 'ا').replace(/ة/g, 'ه').replace(/ى/g, 'ي').toLowerCase();
const text = (v) => (v == null ? '' : typeof v === 'object' ? '' : toWestern(String(v)).trim());
const head = (s) => norm(s).replace(/\(.*$/, '').trim();

// يجد ورقة فيها عنوان «اسم الصنف» في أول 10 صفوف ويرجع الصفوف ككائنات
export function readRows(sheets) {
  for (const sh of sheets) {
    const h = sh.rows.slice(0, 10).findIndex((r) => (r || []).some((c) => head(text(c)) === head('اسم الصنف')));
    if (h < 0) continue;
    const map = {}; Array.from(sh.rows[h], (c) => head(text(c))).forEach((t, i) => { const c = COLS.find((x) => head(x[1]) === t); if (c && map[c[0]] === undefined) map[c[0]] = i; });
    const rows = [];
    sh.rows.slice(h + 1).forEach((r, i) => {
      const o = { line: h + 2 + i }; for (const k in map) o[k] = r[map[k]];
      if (Object.keys(map).some((k) => o[k] != null && o[k] !== '')) rows.push(o);
    });
    return rows;
  }
  return null;
}

/** ctx: { items, cats, locs, opened:Set(مفاتيح الكميات المسجلة من قبل) }
 *  يرجع [{ line, name, status:'new'|'exists'|'same'|'error', errors:[], itemId, def, open }] ؛ same = صنف سبق في الملف نفسه (كمية في قسم آخر) */
export function plan(rows, { items, cats, locs, opened = new Set() }) {
  const byBar = new Map(), byName = new Map();
  items.forEach((i) => { byBar.set(String(i.barcode).toUpperCase(), i); byName.set(norm(i.name), i); });
  const inFile = [], openKeys = new Set();
  return rows.map((r) => {
    const e = []; const t = (k) => text(r[k]);
    const n = (k, label) => { const s = t(k).replace(/,/g, ''); if (s === '') return null; const v = Number(s); if (!Number.isFinite(v) || v < 0) { e.push(`«${label}» ليس رقماً صحيحاً`); return null; } return v; };
    const yes = (k, label) => { const s = norm(r[k] === true ? 'نعم' : r[k] === false ? '' : t(k)); if (['نعم', 'yes', '1', 'y', '✓'].includes(s)) return true; if (['', 'لا', 'no', '0', 'n'].includes(s)) return false; e.push(`«${label}» اكتب نعم أو لا`); return false; };
    const name = t('name'), bar = t('barcode').toUpperCase();
    if (!name) e.push('اسم الصنف فارغ');
    if (/^WH-/.test(bar)) e.push('باركود المورد لا يبدأ بـ WH-');
    const A = bar && byBar.get(bar), B = byName.get(norm(name));
    if (A && B && A.id !== B.id) e.push(`الباركود مسجل لصنف آخر: ${A.name}`);
    else if (A && !B && name) e.push(`الباركود مسجل باسم مختلف: ${A.name}`);
    else if (!A && B && bar && String(B.barcode).toUpperCase() !== bar) e.push(`الصنف مسجل بباركود مختلف: ${B.barcode}`);
    const it = A || B || null;
    const prev = inFile.find((x) => (name && x.n === norm(name)) || (bar && x.bar === bar));
    if (prev && ((bar && prev.bar && bar !== prev.bar) || prev.n !== norm(name))) e.push(`يتعارض مع الصف ${prev.line} (نفس الاسم أو الباركود)`);
    const def = { name, barcode: bar || null, category: t('category') || null, unit: t('unit') || null, min_qty: n('min_qty', 'الحد الأدنى'), reorder_qty: n('reorder_qty', 'كمية إعادة الطلب'), last_cost: n('last_cost', 'سعر الشراء'),
      track_batch: yes('track_batch', 'يتتبع بالدفعات'), track_expiry: yes('track_expiry', 'له صلاحية'), notes: t('notes') || null };
    const src = it || prev?.def || def;
    let open = null; const qty = n('qty', 'الكمية الموجودة'), lc = t('loc').toUpperCase(), batch = t('batch');
    let exp = null;
    if (r.expiry != null && r.expiry !== '') { try { exp = typeof r.expiry === 'object' ? serialToDate(r.expiry.serial) : parseDate(t('expiry')); } catch (_) { e.push('تاريخ الصلاحية غير صحيح (YYYY/MM/DD)'); } }
    if (qty) {
      const l = locs.find((x) => String(x.barcode).toUpperCase() === lc);
      if (!lc) e.push('اكتب باركود القسم للكمية'); else if (!l) e.push(`القسم ${lc} غير موجود`); else if (l.is_structural) e.push(`القسم ${lc} تنظيمي لا يُخزَّن فيه`);
      if (src.track_batch && !batch) e.push('اكتب رقم الدفعة');
      if (src.track_expiry && !exp) e.push('اكتب تاريخ الصلاحية');
      if (exp && !batch) e.push('تاريخ الصلاحية يحتاج رقم دفعة');
      if (l) {
        const k = `${norm(name)}|${l.id}|${batch}`; if (openKeys.has(k)) e.push('نفس الصنف والقسم والدفعة مكرر في الملف'); openKeys.add(k);
        open = { loc: l.id, locCode: l.barcode, qty, batch: batch || null, expiry: exp, cost: def.last_cost, done: !!it && opened.has(openKey(it.id, l.id, batch)) };
      }
    } else if (prev && !e.length) e.push(`مكرر في الملف (الصف ${prev.line})`);
    if (!prev && !e.length) inFile.push({ n: norm(name), bar, line: r.line, def });
    return { line: r.line, name: name || '—', status: e.length ? 'error' : it ? 'exists' : prev ? 'same' : 'new', errors: e, itemId: it?.id || null, def, open, newCat: !!def.category && !cats.some((c) => norm(c.name) === norm(def.category)) };
  });
}
// مفتاح ثابت: إعادة رفع نفس الملف لا تضاعف الكمية
export const openKey = (item, loc, batch) => `opening:${item}:${loc}:${batch || ''}`;
