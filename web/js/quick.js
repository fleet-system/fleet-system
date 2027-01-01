// 1.59: وصول سريع (صفحات مثبتة وآخر السيارات) وبحث واحد في الأعلى للصفحات والأوامر والسيارات.
// التثبيت وآخر السيارات يُحفظان على الجهاز فقط (معرّفات بلا لوحات ولا أسماء)، لكل مستخدم على حدة.
import * as api from './api.js';
import { lookups, siteName } from './data.js';
import { html, raw, icon, $, $$ } from './ui.js';

const norm = (s) => String(s || '').toLowerCase().replace(/[ً-ْـ]/g, '').replace(/[أإآٱ]/g, 'ا').replace(/ى/g, 'ي').replace(/ة/g, 'ه').replace(/\s+/g, ' ').trim();
// كلمات يكتبها المستخدم ولا تظهر في اسم الصفحة
const WORDS = {
  dashboard: 'الرئيسية', calendar: 'مواعيد تواريخ', vehicles: 'مركبات معدات', documents: 'استمارة تأمين فحص رخصة وثيقة انتهاء', handovers: 'تسليم استلام نموذج', sites: 'شركة موقع مشروع',
  oil: 'زيوت غيار', requests: 'طلبات ورشة عطل', predict: 'توقعات كفرات بطارية', costs: 'فواتير مصاريف كفرات بطاريات', 'vehicle-costs': 'تكاليف مصاريف كيلو', purchase: 'امر شراء مورد',
  custody: 'عهد فواتير', attachments: 'فاتورة صور ملفات', reports: 'تقرير طباعة', excel: 'اكسل استيراد تصدير', users: 'مستخدم صلاحية', audit: 'سجل تعديل', backup: 'نسخة احتياطية', settings: 'اعدادات شكل اشعارات',
  farms: 'مزرعة', warehouse: 'مستودع مخزون اصناف', qr: 'باركود ملصقات', renewal: 'تجديد استمارة', delegates: 'مفوض رخصة',
};
const DEFAULT_PINS = ['costs', 'calendar', 'farms', 'reports'];
const MAX_PINS = 8, MAX_CARS = 6;
let ctx = { pages: [], actions: [] };
export const setQuick = (c) => { ctx = c; };

const key = (k) => `fleet-${k}:${api.currentUser()?.id || ''}`;
const read = (k) => { try { const x = JSON.parse(localStorage.getItem(key(k))); return Array.isArray(x) ? x : null; } catch { return null; } };
const write = (k, v) => { try { localStorage.setItem(key(k), JSON.stringify(v)); } catch { /* التخزين مقفل */ } };
const pinIds = () => read('pins') || DEFAULT_PINS;
const pinned = () => pinIds().map((id) => ctx.pages.find((p) => p.id === id)).filter(Boolean);
export function rememberCar(id) { write('recent-cars', [id, ...(read('recent-cars') || []).filter((x) => x !== id)].slice(0, MAX_CARS)); }
const recentCars = (cars) => (read('recent-cars') || []).map((id) => cars.find((c) => c.id === id)).filter(Boolean);

// حساب خالص (مختبر في unit_js): كل كلمة يجب أن تظهر بأي ترتيب، والمطابقة في الاسم قبل الكلمات المرادفة
export function findItems(q, { pages = [], actions = [], cars = [] }) {
  const words = norm(q).split(' ').filter(Boolean);
  if (!words.length) return { pages: [], actions: [], cars: [] };
  const hit = (s) => { const h = norm(s); return words.every((w) => h.includes(w)); };
  const rank = (list, name, more) => list.map((x) => [x, hit(name(x)) ? (norm(name(x)).startsWith(words[0]) ? 0 : 1) : hit(`${name(x)} ${more(x)}`) ? 2 : 9])
    .filter((x) => x[1] < 9).sort((a, b) => a[1] - b[1]).map((x) => x[0]);
  return {
    pages: rank(pages, (p) => p.t, (p) => WORDS[p.id] || '').slice(0, 5),
    actions: rank(actions, (a) => a.t, () => 'اضافة جديد').slice(0, 4),
    cars: rank(cars, (c) => c.plate_no, (c) => [c.code, c.vehicle_type, c.make, c.model, c.manufacture_year].join(' ')).slice(0, 6),
  };
}

const carText = (c) => [c.make, c.model].filter(Boolean).join(' ') || c.vehicle_type || c.code;

// ---------- البحث الواحد ----------
export function bindSearch(form) {
  const input = form.q, box = document.createElement('div');
  box.className = 'qs'; box.id = 'qs-list'; box.hidden = true; box.setAttribute('role', 'listbox'); box.setAttribute('aria-label', 'نتائج سريعة');
  form.append(box);
  Object.entries({ role: 'combobox', 'aria-controls': 'qs-list', 'aria-expanded': 'false', 'aria-autocomplete': 'list', placeholder: 'ابحث عن سيارة أو صفحة أو أمر' }).forEach(([k, v]) => input.setAttribute(k, v));
  let cars = [], at = -1;
  const rows = () => $$('a', box);
  const mark = (i) => {
    at = i; rows().forEach((a, n) => a.setAttribute('aria-selected', String(n === i)));
    if (i < 0) input.removeAttribute('aria-activedescendant');
    else { input.setAttribute('aria-activedescendant', rows()[i].id); rows()[i].scrollIntoView({ block: 'nearest' }); }
  };
  const show = (open) => { box.hidden = !open; input.setAttribute('aria-expanded', String(open)); if (!open) mark(-1); };
  const draw = () => {
    const q = input.value.trim(), f = q ? findItems(q, { ...ctx, cars }) : { cars: recentCars(cars), pages: pinned(), actions: ctx.actions };
    let n = 0;
    const row = (href, ic, t, sub = '', cls = '') => html`<a role="option" aria-selected="false" tabindex="-1" id="qs-${n++}" href="${href}" class="${cls}">${icon(ic)}<span>${t}</span>${raw(sub ? html`<small>${sub}</small>` : '')}</a>`;
    const group = (t, list) => (list.length ? html`<div role="group" aria-label="${t}"><p aria-hidden="true">${t}</p>${raw(list.join(''))}</div>` : '');
    const carRows = f.cars.map((c) => row(`#/vehicles/${c.id}`, 'car', c.plate_no, [carText(c), c.site_id ? siteName(c.site_id) : ''].filter(Boolean).join(' · '), 'qs-car'));
    const pageRows = f.pages.map((p) => row(`#/${p.id}`, p.ic, p.t));
    const actRows = f.actions.map((a) => row(`#/${a.id}`, 'plus', a.t));
    box.innerHTML = group(q ? 'السيارات' : 'آخر السيارات', carRows) + group(q ? 'الصفحات' : 'صفحاتك المثبتة', pageRows) + group('أوامر', actRows)
      + (q ? html`<div role="group" aria-label="بحث كامل">${raw(row(`#/search?q=${encodeURIComponent(q)}`, 'search', `كل النتائج عن «${q}»`, 'الطلبات والموظفون والمفوّضون', 'qs-all'))}</div>` : '');
    at = -1; input.removeAttribute('aria-activedescendant');
  };
  const open = () => {
    if (!cars.length) lookups().then((l) => { cars = l.vehicles; if (!box.hidden) draw(); }).catch(() => {});
    draw(); show(true);
  };
  input.addEventListener('focus', open);
  input.addEventListener('click', () => { if (box.hidden) open(); });
  input.addEventListener('input', () => { if (box.hidden) open(); else draw(); });
  input.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') { if (!box.hidden) e.preventDefault(); show(false); return; } // المتصفح يمسح الحقل مع Escape فتُفتح القائمة من جديد
    const n = rows().length;
    if (!n || box.hidden) return;
    if (e.key === 'ArrowDown') { e.preventDefault(); mark((at + 1) % n); }
    else if (e.key === 'ArrowUp') { e.preventDefault(); mark(at <= 0 ? n - 1 : at - 1); }
    else if (e.key === 'Enter' && at >= 0 && !e.isComposing) { e.preventDefault(); rows()[at].click(); }
  });
  form.addEventListener('submit', () => { show(false); input.blur(); });
  box.addEventListener('mousedown', (e) => e.preventDefault()); // يبقى التركيز في الحقل حتى يكتمل الضغط
  box.addEventListener('click', (e) => { const a = e.target.closest('a'); if (!a) return; if (!a.classList.contains('qs-all')) input.value = ''; show(false); input.blur(); });
  form.addEventListener('focusout', (e) => { if (!form.contains(e.relatedTarget)) show(false); });
  // السيارات المعروضة تُقرأ من الذاكرة المشتركة؛ عند تعديلها تُحدَّث في الفتح التالي
  window.addEventListener('hashchange', () => { cars = []; if (document.activeElement !== input) show(false); });
}

// ---------- وصول سريع في لوحة التحكم ----------
export function renderQuick(el, editing = false) {
  const pins = pinIds(), full = pins.length >= MAX_PINS;
  lookups().then(({ vehicles }) => {
    const cars = recentCars(vehicles);
    el.innerHTML = html`<section class="qk" aria-labelledby="quick-t">
      <header><h2 id="quick-t">وصول سريع</h2><button type="button" class="link" data-quick-edit aria-expanded="${editing}">${editing ? 'تم' : 'تعديل'}</button></header>
      ${raw(editing ? html`<fieldset class="qk-pick"><legend>اختر حتى ${MAX_PINS} صفحات تظهر هنا وفي البحث</legend>${raw(ctx.pages.filter((p) => p.id !== 'dashboard').map((p) => html`<label><input type="checkbox" value="${p.id}" ${raw(pins.includes(p.id) ? 'checked' : full ? 'disabled' : '')}><span>${p.t}</span></label>`).join(''))}</fieldset>`
        : html`<div class="qk-row">${raw(pinned().map((p) => html`<a href="#/${p.id}" data-pin="${p.id}">${icon(p.ic)}<span>${p.t}</span></a>`).join('') || '<p class="muted">اضغط «تعديل» لتثبيت صفحاتك.</p>')}</div>
          ${raw(cars.length ? html`<div class="qk-row qk-cars" role="group" aria-label="آخر السيارات"><span class="muted">آخر السيارات</span>${raw(cars.map((c) => html`<a href="#/vehicles/${c.id}" data-recent="${c.id}"><b>${c.plate_no}</b><small>${carText(c)}</small></a>`).join(''))}</div>` : '')}`)}
    </section>`;
    $('[data-quick-edit]', el).onclick = () => { renderQuick(el, !editing); };
    $$('.qk-pick input', el).forEach((x) => { x.onchange = () => {
      const now = pinIds().filter((id) => id !== x.value && ctx.pages.some((p) => p.id === id));
      write('pins', x.checked ? [...now, x.value].slice(0, MAX_PINS) : now);
      const stop = pinIds().length >= MAX_PINS;
      $$('.qk-pick input', el).forEach((y) => { y.disabled = stop && !y.checked; });
    }; });
  }).catch(() => { el.innerHTML = ''; });
}
