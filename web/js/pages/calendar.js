// 1.55: «تقويم المواعيد» (#/calendar): انتهاء الوثائق + موعد الزيت المتوقع في شهر واحد. قراءة فقط، بنفس صلاحيات الوثائق.
import * as api from '../api.js';
import { html, raw } from '../ui.js';
import { num, date, label, todayISO } from '../fmt.js';
import { loadPredictions } from './predict.js';

const DAYS = ['الأحد', 'الاثنين', 'الثلاثاء', 'الأربعاء', 'الخميس', 'الجمعة', 'السبت'];
const MONTHS = ['يناير', 'فبراير', 'مارس', 'أبريل', 'مايو', 'يونيو', 'يوليو', 'أغسطس', 'سبتمبر', 'أكتوبر', 'نوفمبر', 'ديسمبر'];
const KIND = { doc: 'وثائق', oil: 'زيت متوقع' };
const p2 = (n) => String(n).padStart(2, '0');
const docHref = (r) => (r.owner_type === 'vehicle' ? `#/vehicles/${r.owner_id}?tab=${r.doc_type === 'authorization' ? 'auth' : r.doc_type === 'vehicle_authorization' ? 'basic' : 'docs'}` : r.owner_type === 'delegate' ? '#/delegates' : `#/employees/${r.owner_id}`);

export async function renderCalendar(el) {
  const today = todayISO();
  const [docs, pred] = await Promise.all([
    api.get('v_document_status', { select: 'owner_type,owner_id,doc_type,subject_label,expiry_date' }),
    loadPredictions().catch(() => null),
  ]);
  const events = docs.filter((r) => r.expiry_date).map((r) => ({ kind: 'doc', day: r.expiry_date, t: label('doc_type', r.doc_type), who: r.subject_label, href: docHref(r) }))
    .concat((pred ? pred.rows : []).filter((r) => r.oil && r.oil.dueDate).map((r) => ({ kind: 'oil', day: r.oil.dueDate, t: 'تغيير الزيت', who: r.v.plate_no || r.v.code, href: '#/predict' })));
  const st = { y: Number(today.slice(0, 4)), m: Number(today.slice(5, 7)), kind: '', day: '' };
  const item = (e) => html`<li class="cal-item k-${e.kind} ${raw(e.day < today ? 'late' : '')}"><a href="${e.href}"><span class="num cal-d">${date(e.day)}</span><b>${e.t}</b><span>${e.who}</span>${raw(e.day < today ? '<em>فات موعده</em>' : e.day === today ? '<em>اليوم</em>' : '')}</a></li>`;

  const draw = () => {
    const key = `${st.y}-${p2(st.m)}`;
    const list = events.filter((e) => e.day.startsWith(key) && (!st.kind || e.kind === st.kind)).sort((a, b) => a.day.localeCompare(b.day));
    const by = {}; list.forEach((e) => (by[e.day] ||= []).push(e));
    const first = new Date(Date.UTC(st.y, st.m - 1, 1)).getUTCDay(), n = new Date(Date.UTC(st.y, st.m, 0)).getUTCDate();
    const cells = Array.from({ length: first }, () => '<div class="cal-cell off"></div>').concat(Array.from({ length: n }, (_, i) => {
      const d = `${key}-${p2(i + 1)}`, ev = by[d] || [];
      const cls = `${d === today ? 'today' : ''} ${st.day === d ? 'on' : ''}`;
      const inner = html`<span class="num cal-n">${i + 1}</span>${raw(ev.slice(0, 2).map((e) => html`<span class="cal-ev k-${e.kind} ${raw(d < today ? 'late' : '')}">${e.t}</span>`).join(''))}${raw(ev.length > 2 ? html`<span class="cal-more">+<span class="num">${ev.length - 2}</span></span>` : '')}${raw(ev.length ? html`<span class="cal-dot">${num(ev.length)}</span>` : '')}`;
      return ev.length ? html`<button type="button" class="cal-cell has ${raw(cls)}" data-day="${d}" aria-pressed="${st.day === d}" aria-label="${date(d)}: ${ev.length} موعد">${inner}</button>` : html`<div class="cal-cell ${raw(cls)}">${inner}</div>`;
    }));
    const shown = st.day ? by[st.day] || [] : list;
    el.innerHTML = html`
      <div class="page-head"><h1>تقويم المواعيد</h1><p class="muted">انتهاء الوثائق من تواريخها المسجلة، وموعد الزيت متوقع من سجل كل سيارة.</p></div>
      ${raw(pred ? '' : '<p class="muted note" role="status">تعذر حساب مواعيد الزيت الآن، والوثائق ظاهرة كاملة.</p>')}
      <div class="cal-bar">
        <div class="cal-nav"><button class="btn" data-mv="-1" aria-label="الشهر السابق">السابق</button><h2 aria-live="polite">${MONTHS[st.m - 1]} <span class="num">${st.y}</span></h2><button class="btn" data-mv="1" aria-label="الشهر التالي">التالي</button><button class="btn btn-ghost" data-mv="0">هذا الشهر</button></div>
        <div class="cal-filter">${raw([['', 'الكل'], ...Object.entries(KIND)].map(([k, t]) => html`<button type="button" class="vcat-tab ${raw(st.kind === k ? 'on' : '')}" data-kind="${k}" aria-pressed="${st.kind === k}">${t}</button>`).join(''))}</div>
      </div>
      <div class="cal-grid panel">${raw(DAYS.map((d) => html`<div class="cal-h">${d}</div>`).join(''))}${raw(cells.join(''))}</div>
      <section class="panel cal-list"><header><h2>${raw(st.day ? html`مواعيد <span class="num">${date(st.day)}</span>` : 'مواعيد الشهر')} <span class="count num">${shown.length}</span></h2>${raw(st.day ? '<button class="btn btn-sm" data-day="">كل الشهر</button>' : '')}</header>
        ${raw(shown.length ? `<ul>${shown.map(item).join('')}</ul>` : '<p class="muted pad">لا توجد مواعيد.</p>')}</section>`;
  };
  draw();
  el.addEventListener('click', (e) => {
    const b = e.target.closest('[data-mv],[data-kind],[data-day]'); if (!b) return;
    if (b.dataset.mv !== undefined) {
      const k = Number(b.dataset.mv); st.day = '';
      if (!k) { st.y = Number(today.slice(0, 4)); st.m = Number(today.slice(5, 7)); } else { st.m += k; if (st.m < 1) { st.m = 12; st.y--; } if (st.m > 12) { st.m = 1; st.y++; } }
    } else if (b.dataset.kind !== undefined) { st.kind = b.dataset.kind; st.day = ''; } else st.day = st.day === b.dataset.day ? '' : b.dataset.day;
    const sel = b.dataset.mv !== undefined ? `[data-mv="${b.dataset.mv}"]` : b.dataset.kind !== undefined ? `[data-kind="${b.dataset.kind}"]` : `.cal-cell[data-day="${b.dataset.day}"]`;
    draw(); el.querySelector(sel)?.focus({ preventScroll: true });
  });
}
