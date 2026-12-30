// 1.43: «العهدة الشخصية»: حركات ورقة عهدة_شخصية (جدول personal_custody) للقراءة فقط، مع فلاتر ومجاميع لكل عهدة.
// بيانات مالية: الصفحة لمن عنده view_sensitive فقط. الصرف = movement_type «صرف»، والاستلام = «استلام عهدة».
import * as api from '../api.js';
import { html, raw } from '../ui.js';
import { num, money, date, errorText } from '../fmt.js';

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
const st = { holder: '', project: '', plate: '', type: '', from: '', to: '', q: '' };

export async function renderCustody(el) {
  el.innerHTML = '<div class="loading">جارٍ التحميل…</div>';
  let all;
  try { all = await api.get('personal_custody', { select: '*', is_active: 'is.true', order: 'entry_date.desc.nullslast,source_row.desc' }); } catch (e) { el.innerHTML = html`<div class="form-error">${errorText(e)}</div>`; return; }
  const uniq = (k) => [...new Set(all.map((r) => r[k]).filter(Boolean))].sort();
  const opt = (v, t, sel) => html`<option value="${v}" ${raw(v === sel ? 'selected' : '')}>${t}</option>`;
  const draw = () => {
    const words = norm(st.q).split(/\s+/).filter(Boolean);
    const rows = all.filter((r) => (!st.holder || r.holder === st.holder) && (!st.project || r.project === st.project) && (!st.plate || r.plate_text === st.plate)
      && (!st.type || (st.type === 'in' ? isReceipt(r) : !isReceipt(r))) && (!st.from || (r.entry_date || '') >= st.from) && (!st.to || (r.entry_date || '') <= st.to)
      && (!words.length || words.every((w) => norm([r.description, r.doc_no, r.holder, r.project, r.plate_text, r.notes].join(' ')).includes(w))));
    const t = totals(rows);
    const holders = byHolder(rows);
    el.innerHTML = html`
      <div class="page-head"><div><h1>العهدة الشخصية</h1><p class="muted small">من ورقة عهدة_شخصية · للقراءة فقط</p></div>
        <form class="filters" data-cu-filters aria-label="تصفية العهدة">
          <label><span>صاحب العهدة</span><select name="holder">${raw(opt('', 'الكل', st.holder))}${raw(uniq('holder').map((x) => opt(x, x, st.holder)).join(''))}</select></label>
          <label><span>المشروع</span><select name="project">${raw(opt('', 'كل المشاريع', st.project))}${raw(uniq('project').map((x) => opt(x, x, st.project)).join(''))}</select></label>
          <label><span>اللوحة</span><select name="plate">${raw(opt('', 'كل اللوحات', st.plate))}${raw(uniq('plate_text').map((x) => opt(x, x, st.plate)).join(''))}</select></label>
          <label><span>الحركة</span><select name="type">${raw(opt('', 'الكل', st.type))}${raw(opt('out', 'صرف', st.type))}${raw(opt('in', 'استلام عهدة', st.type))}</select></label>
          <label class="sm"><span>من</span><input type="date" name="from" value="${st.from}"></label>
          <label class="sm"><span>إلى</span><input type="date" name="to" value="${st.to}"></label>
          <label><span>بحث</span><input type="search" name="q" value="${st.q}" placeholder="بيان، رقم فاتورة"></label>
        </form></div>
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
          ${raw(rows.map((r) => html`<tr data-cu-row="${isReceipt(r) ? 'in' : 'out'}"><td class="num">${date(r.entry_date)}</td><td>${r.holder || '—'}</td><td>${r.project || '—'}</td>
            <td>${raw(r.vehicle_id ? html`<a href="#/vehicles/${r.vehicle_id}" class="plate">${r.plate_text}</a>` : html`<span class="plate">${r.plate_text || '—'}</span>`)}</td>
            <td>${r.description || '—'}</td><td><span class="tag">${r.movement_type || '—'}</span></td><td class="num">${r.doc_no || '—'}</td><td class="num strong">${num(r.amount, 2)}</td></tr>`).join(''))}
          </tbody><tfoot><tr><td colspan="7">صرف ${money(t.out)} · استلام ${money(t.inn)} · رصيد</td><td class="num strong">${money(t.bal)}</td></tr></tfoot></table></div>` : '<p class="muted pad">لا توجد حركات بهذه التصفية.</p>')}
      </section>`;
  };
  draw();
  el.addEventListener('change', (e) => { if (!e.target.closest('[data-cu-filters]')) return; st[e.target.name] = e.target.value; draw(); });
  el.addEventListener('input', (e) => { if (e.target.name !== 'q') return; st.q = e.target.value; const pos = e.target.selectionStart; draw(); const q = el.querySelector('input[name=q]'); q.focus(); try { q.setSelectionRange(pos, pos); } catch { /* */ } });
}
