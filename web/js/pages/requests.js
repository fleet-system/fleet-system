// طلبات الصيانة: إنشاء ← إرسال لاعتماد المشرف ← اعتماد/رفض ← قيد الصيانة ← مكتمل
// تحل محل شاشة «الصيانة الدورية»؛ سجلات الصيانة والفواتير السابقة تبقى كما هي وتُفتح من صفحة «سجل فواتير الصيانة».
import * as api from '../api.js';
import * as data from '../data.js';
import { html, raw, icon, toast, $ } from '../ui.js';
import { label, LABELS, num, date, dateTime, todayISO, errorText } from '../fmt.js';
import { openForm, confirmBox, saved, userError } from '../form.js';
import { renderList } from '../listpage.js';
import { attachmentsDialog, mountAttachments } from '../attachments.js';
import { notifyRequest } from '../push.js';
import { maintForm } from './ops.js';
import { signSlot, loadSignatures, bindSignSlots } from '../signature.js';

const STATUS = Object.entries(LABELS.mr_status);
const TAG = { new: 't-no_date', pending_supervisor: 't-expiring', approved: 't-valid', in_progress: 't-mr-progress', completed: 't-mr-done', rejected: 't-expired' };
export const mrTag = (s) => html`<span class="tag ${TAG[s] || ''}">${label('mr_status', s)}</span>`;
const DONE_MSG = 'تأكيد إنجاز الصيانة؟ بعد الإكمال تُقفل بيانات الطلب، ويمكن تسجيل فاتورة الصيانة وإرفاق صورها.', DONE_OPT = { title: 'إنجاز الصيانة', okText: 'تم الإنجاز' };
const OPEN = ['new', 'pending_supervisor'];
const subjectOf = (r) => {
  const v = data.vehicleById(r.vehicle_id);
  return v ? `${v.vehicle_type || 'سيارة'} ${v.code}` : r.equipment_text || '—';
};
const projectOf = (r) => [r.site_id ? data.siteName(r.site_id) : '', r.project_text].filter(Boolean).join(' — ') || '—';
const meterText = (r) => (r.meter_reading == null ? '—' : `${num(r.meter_reading)} ${r.meter_unit === 'hours' ? 'ساعة' : 'كم'}`);
const short = (t, n = 70) => (!t ? '—' : t.length > n ? `${t.slice(0, n)}…` : t);
const needsSql = (e) => /maintenance_requests|relation .* does not exist|schema cache/i.test(String(e?.message || ''));
const sqlNote = html`<div class="empty"><h1>طلبات الصيانة</h1><p>هذه الشاشة تحتاج تحديث قاعدة البيانات أولاً: شغّل ملف <b>0007_maintenance_requests.sql</b> في Supabase ← SQL Editor ثم حدّث الصفحة.</p></div>`;

function vehicleFill(v) {
  if (!v) return {};
  return {
    plate_no: v.plate_no, model: [v.make, v.model, v.manufacture_year].filter(Boolean).join(' '),
    site_id: v.site_id || '', driver_id: v.current_driver_id || '',
    driver_name: v.current_driver_id ? data.employeeName(v.current_driver_id) : '', meter_reading: v.odometer || '', meter_unit: 'km',
  };
}

// ---------------------------------------------------------------------
// النموذج: إضافة / تعديل
// ---------------------------------------------------------------------
export async function requestForm(vehicleId = null, row = null) {
  await data.lookups(true);
  const isNew = !row;
  const st = row?.status || 'new';
  const v0 = data.vehicleById(vehicleId || row?.vehicle_id);
  const head = { name: 'head', type: 'info' };
  let fields;
  if (OPEN.includes(st)) {
    fields = [
      head,
      { type: 'section', label: 'بيانات الطلب' },
      { name: 'site_id', label: 'المشروع', type: 'select', options: data.siteOptions(false), placeholder: '— اختر المشروع —' },
      { name: 'project_text', label: 'تفاصيل المشروع (اكتب أي شيء)' },
      { type: 'section', label: 'بيانات السيارة أو المعدة' },
      { name: 'vehicle_id', label: 'المعدة / السيارة', type: 'select', options: data.vehicleOptions(), placeholder: '— معدة غير مسجلة في النظام —', full: true, help: 'اختيار السيارة يعبّئ اللوحة والموديل والمستخدم والعداد من ملفها، ويمكنك تعديلها.' },
      { name: 'equipment_text', label: 'اسم المعدة (إن لم تكن مسجلة)' },
      { name: 'plate_no', label: 'رقم اللوحة' },
      { name: 'model', label: 'الموديل' },
      { name: 'driver_id', label: 'المستخدم (من الموظفين)', type: 'select', options: data.employeeOptions(), placeholder: '— غير محدد —' },
      { name: 'driver_name', label: 'اسم المستخدم (أو اكتبه)' },
      { name: 'meter_reading', label: 'كيلو متر / الساعة', type: 'number', min: 0 },
      { name: 'meter_unit', label: 'وحدة القراءة', type: 'select', placeholder: false, options: Object.entries(LABELS.meter_unit) },
      { type: 'section', label: 'تفاصيل طلب الصيانة' },
      { name: 'fault', label: 'العطل', type: 'textarea', rows: 4, required: true, full: true },
      { name: 'fault_cause', label: 'سبب العطل', type: 'textarea', rows: 4, full: true },
      { name: 'technician_opinion', label: 'رأي الفني', type: 'textarea', rows: 4, full: true },
      { name: 'site_notes', label: 'ملاحظات الموقع', type: 'textarea', rows: 4, full: true },
      { name: 'last_change_date', label: 'تاريخ آخر تغيير', type: 'date', help: 'تاريخ آخر تغيير أو صيانة مرتبطة بهذا العطل' },
      ...(st === 'new' ? [{ name: 'send', label: 'إرسال الطلب لاعتماد المشرف بعد الحفظ', type: 'checkbox', full: true }] : []),
    ];
  } else if (['approved', 'in_progress'].includes(st)) {
    fields = [head,
      { name: 'technician_opinion', label: 'رأي الفني', type: 'textarea', rows: 5, full: true },
      { name: 'last_change_date', label: 'تاريخ آخر تغيير', type: 'date' },
      { name: 'notes', label: 'ملاحظات إضافية', type: 'textarea', rows: 3, full: true }];
  } else {
    fields = [head, { name: 'notes', label: 'ملاحظات إضافية', type: 'textarea', rows: 3, full: true }];
  }
  const values = isNew ? { vehicle_id: v0?.id || '', meter_unit: 'km', send: true, ...vehicleFill(v0) } : { ...row };
  const headBox = () => html`<dl class="mr-head"><div><dt>التاريخ</dt><dd class="num">${date(row?.request_date || todayISO())}</dd></div>
    <div><dt>رقم الطلب</dt><dd class="num">${row?.request_no || 'يُنشأ تلقائياً عند الحفظ'}</dd></div>
    <div><dt>الحالة</dt><dd>${mrTag(st)}</dd></div></dl>`;
  return openForm({
    title: isNew ? 'طلب صيانة جديد' : `تعديل طلب الصيانة ${row.request_no}`, wide: true, fields, values,
    intro: isNew ? 'يُسجَّل التاريخ ورقم الطلب تلقائياً. بعد الحفظ يمكنك إرفاق صور العطل والفواتير والتقارير من صفحة الطلب.'
      : OPEN.includes(st) ? '' : 'الطلب معتمد: بياناته الأساسية مقفلة كالنموذج الورقي الموقّع. يمكن إضافة رأي الفني والملاحظات فقط.',
    onChange(ctx, name) {
      ctx.live('head', headBox());
      if (name === 'vehicle_id') { const f = vehicleFill(data.vehicleById(ctx.values.vehicle_id)); for (const [k, x] of Object.entries(f)) ctx.set(k, x); }
      if (name === 'driver_id' && ctx.values.driver_id) ctx.set('driver_name', data.employeeName(ctx.values.driver_id));
    },
    onSubmit: async (v) => {
      const { send, head: _h, ...rec } = v;
      for (const k of ['vehicle_id', 'driver_id', 'site_id']) if (k in rec && !rec[k]) rec[k] = null;
      if (OPEN.includes(st) && !rec.vehicle_id && !rec.equipment_text && !rec.plate_no) throw userError('اختر السيارة من القائمة، أو اكتب اسم المعدة أو رقم اللوحة.');
      if (send) rec.status = 'pending_supervisor';
      if (isNew) { const [r] = await api.insert('maintenance_requests', rec); if (send) notifyRequest(r?.id); return r; }
      const [r] = await api.update('maintenance_requests', { id: `eq.${row.id}` }, rec);
      if (send) notifyRequest(r?.id);
      return r;
    },
  });
}

// اعتماد أو رفض (مشرف الصيانة + المسؤول المعتمد)
async function decide(row) {
  const me = api.currentUser();
  return openForm({
    title: `اعتماد طلب الصيانة ${row.request_no}`,
    intro: 'يُسجَّل اسم مشرف الصيانة والمعتمد ووقت القرار في الطلب وفي سجل التعديلات. بعد الاعتماد تُقفل بيانات الطلب الأساسية.',
    fields: [
      { name: 'decision', label: 'القرار', type: 'select', required: true, placeholder: false, options: [['approved', 'اعتماد الطلب'], ['rejected', 'رفض الطلب']], full: true },
      { name: 'supervisor_name', label: 'مشرف الصيانة (الاسم والتوقيع)', required: true },
      { name: 'approver_name', label: 'المسؤول المعتمد', required: true },
      { name: 'approval_notes', label: 'ملاحظات الاعتماد / سبب الرفض', type: 'textarea', rows: 3, full: true },
    ],
    values: { decision: 'approved', supervisor_name: row.supervisor_name || me?.full_name || '', approver_name: row.approver_name || me?.full_name || '' },
    submitText: 'تأكيد القرار',
    onSubmit: async (v) => {
      if (v.decision === 'rejected' && !v.approval_notes) throw userError('اكتب سبب رفض الطلب.');
      const [r] = await api.update('maintenance_requests', { id: `eq.${row.id}` }, { status: v.decision, supervisor_name: v.supervisor_name, approver_name: v.approver_name, approval_notes: v.approval_notes || null });
      return r;
    },
  });
}

// 1.57: لوحة الطلبات بأعمدة حسب الحالة (بأسلوب LubeLogger)، وعلى كل بطاقة زر الخطوة التالية فقط حسب صلاحية المستخدم
const DONE_SHOWN = 10;
const COLUMNS = [['wait', 'بانتظار الاعتماد', OPEN], ['approved', 'معتمد', ['approved']], ['work', 'قيد الصيانة', ['in_progress']], ['done', 'مكتمل', ['completed']]];
const nextStep = (r) => {
  if (r.status === 'new' && api.can('edit')) return ['send', 'إرسال للاعتماد'];
  if (r.status === 'pending_supervisor' && api.can('approve_maintenance')) return ['decide', 'اعتماد أو رفض'];
  if (r.status === 'approved' && api.can('edit')) return ['start', 'بدء الصيانة'];
  if (r.status === 'in_progress' && api.can('edit')) return ['done', 'تم الإنجاز'];
  return null;
};
export const daysAgo = (iso, today) => { const n = Math.round((Date.parse(today) - Date.parse(iso)) / 864e5); return n <= 0 ? 'اليوم' : n === 1 ? 'أمس' : n === 2 ? 'منذ يومين' : `منذ ${num(n)} ${n <= 10 ? 'أيام' : 'يوماً'}`; };
function requestBoard(list) {
  const rejected = list.filter((r) => r.status === 'rejected').length;
  return html`<div class="board" role="region" aria-label="لوحة طلبات الصيانة" tabindex="0">${raw(COLUMNS.map(([k, t, states]) => {
    const all = list.filter((r) => states.includes(r.status)), rows = k === 'done' ? all.slice(0, DONE_SHOWN) : all;
    return html`<section class="bcol b-${k}" data-col="${k}"><h2>${t} <span class="count num">${num(all.length)}</span></h2>
      ${raw(rows.map((r) => { const a = nextStep(r), end = r.status === 'completed' && r.completed_at; return html`<article class="bcard">
        <a href="#/requests/${r.id}"><span class="bc-top"><b class="plate">${r.plate_no || r.equipment_text || '—'}</b><span class="code">${r.request_no}</span></span>
          <span class="bc-fault">${short(r.fault, 90)}</span>
          <span class="bc-meta">${[r.model, r.site_id ? data.siteName(r.site_id) : r.project_text].filter(Boolean).join(' · ') || '—'}</span>
          <span class="bc-meta">${end ? `اكتمل ${daysAgo(r.completed_at.slice(0, 10), todayISO())}` : daysAgo(r.request_date, todayISO())}${r.status === 'new' ? ' · لم يُرسل بعد' : ''}</span></a>
        ${raw(a ? html`<button class="btn btn-sm" data-row-act="${a[0]}" data-id="${r.id}">${a[1]}</button>` : '')}</article>`; }).join('') || '<p class="bc-none">لا يوجد</p>')}
      ${raw(all.length > rows.length ? html`<p class="bc-none">و<span class="num">${num(all.length - rows.length)}</span> طلب أقدم في «جدول»</p>` : '')}</section>`;
  }).join(''))}</div>${raw(rejected ? html`<p class="muted small">طلبات مرفوضة: <b class="num">${num(rejected)}</b> (تظهر في «جدول»)</p>` : '')}`;
}

// ---------------------------------------------------------------------
// القائمة
// ---------------------------------------------------------------------
export async function renderRequests(el, id, params) {
  await data.lookups(true);
  if (id) return renderRequest(el, id, params);
  let rows;
  try { rows = await api.get('maintenance_requests', { select: '*', deleted_at: 'is.null', order: 'request_date.desc,request_no.desc' }); }
  catch (e) { if (needsSql(e)) { el.innerHTML = String(sqlNote); return; } throw e; }
  const open = (r) => { location.hash = `#/requests/${r.id}`; };
  renderList({
    el, rows, title: 'طلبات الصيانة', addLabel: 'طلب صيانة جديد', board: requestBoard, boardKey: 'fleet-requests-view',
    dateOf: (r) => r.request_date, siteOf: (r) => r.site_id,
    searchText: (r) => `${r.request_no} ${r.plate_no || ''} ${r.equipment_text || ''} ${r.model || ''} ${r.project_text || ''} ${r.site_id ? data.siteName(r.site_id) : ''} ${r.driver_name || ''} ${r.fault || ''} ${data.vehicleById(r.vehicle_id)?.code || ''}`,
    extraFilter: { label: 'الحالة', options: STATUS, test: (r, x) => r.status === x },
    summary: (list) => {
      const c = (s) => list.filter((r) => r.status === s).length;
      const waiting = c('new') + c('pending_supervisor'), working = c('approved') + c('in_progress');
      return html`${raw(waiting ? html`<div class="warn-box"><span>${icon('alert')}</span><span><b class="num">${num(waiting)}</b> طلب لم يُعتمد بعد، و<b class="num">${num(working)}</b> طلب معتمد لم يُنجز.</span></div>` : '')}
        <div class="chips">${raw(STATUS.map(([k, t]) => html`<span class="chip ${TAG[k]}">${t} <b class="num">${num(c(k))}</b></span>`).join(''))}</div>
        <p class="muted small"><a href="#/maintenance">سجل فواتير الصيانة السابقة (التكاليف والبنود) ←</a></p>`;
    },
    columns: [
      ['رقم الطلب', (r) => raw(html`<a href="#/requests/${r.id}" class="code strong">${r.request_no}</a>`)],
      ['التاريخ', (r) => date(r.request_date), 'num'],
      ['المشروع', projectOf],
      ['المعدة / السيارة', (r) => raw(html`<b class="plate">${r.plate_no || '—'}</b><small>${subjectOf(r)}</small>`)],
      ['المستخدم', (r) => r.driver_name || '—'],
      ['العطل', (r) => short(r.fault)],
      ['تاريخ آخر تغيير', (r) => date(r.last_change_date), 'num'],
      ['الحالة', (r) => raw(mrTag(r.status))],
    ],
    actions: (r) => [['عرض', 'view', true], ['طباعة', 'print'], ['المرفقات', 'att'], ...(api.can('edit') && r.status !== 'completed' && r.status !== 'rejected' ? [['تعديل', 'edit']] : [])],
    onAdd: async () => { const r = await requestForm(); if (r) { saved(`تم حفظ الطلب ${r.request_no}`); open(r); } },
    onAction: async (k, r) => {
      if (k === 'view') open(r);
      if (k === 'print') location.hash = `#/requests/${r.id}?print=1`;
      if (k === 'att') await attachmentsDialog({ entity_type: 'maintenance_request', entity_id: r.id, title: `مرفقات ${r.request_no}` });
      const again = () => renderRequests(el, null, new URLSearchParams());
      if (k === 'edit' && await requestForm(null, r)) { saved(); again(); }
      const move = async (status, msg) => {
        try { await api.update('maintenance_requests', { id: `eq.${r.id}` }, { status }); saved(msg); await again(); return true; }
        catch (e) { toast(errorText(e), 'error'); return false; }
      };
      if (k === 'send' && await move('pending_supervisor', 'أُرسل الطلب لاعتماد المشرف')) notifyRequest(r.id);
      if (k === 'decide' && await decide(r)) { saved('تم تسجيل القرار'); again(); }
      if (k === 'start') await move('in_progress', 'الطلب الآن قيد الصيانة');
      if (k === 'done' && await confirmBox(DONE_MSG, DONE_OPT)) await move('completed', 'اكتملت الصيانة');
    },
    empty: 'لا توجد طلبات صيانة بعد. اضغط «طلب صيانة جديد».',
  });
  if (params?.get('new') === '1') {
    history.replaceState(null, '', '#/requests');
    const r = await requestForm(params.get('vehicle') || null);
    if (r) { saved(`تم حفظ الطلب ${r.request_no}`); open(r); }
  }
}

// ---------------------------------------------------------------------
// صفحة الطلب = النموذج الرسمي (نفسه يُطبع) + الإجراءات + المرفقات + سجل السيارة
// ---------------------------------------------------------------------
export function requestSheet(r, company, history = [], sigs = {}) {
  const box = (t, v, cls = '') => html`<section class="mr-box ${cls}"><h3>${t}</h3><p>${v || ''}</p></section>`;
  const decided = r.status === 'approved' || r.status === 'in_progress' || r.status === 'completed' || r.status === 'rejected';
  return html`<article class="official mr-sheet">
    <header class="off-head">
      <div><b class="off-company">${company || 'نظام إدارة الأسطول والمواقع الزراعية'}</b><span>${r.site_id ? data.siteName(r.site_id) : ''}</span></div>
      <div class="off-title"><h1>طلب صيانة</h1><span class="off-state mr-state">${label('mr_status', r.status)}</span></div>
      <div class="off-meta"><span>التاريخ: <b class="num">${date(r.request_date)}</b></span><span>رقم الطلب: <b class="num">${r.request_no}</b></span></div>
    </header>
    <table class="off-grid">
      <tbody>
        <tr><th>المشروع</th><td colspan="3">${projectOf(r)}</td></tr>
        <tr><th>المعدة / السيارة</th><td>${subjectOf(r)}</td><th>رقم اللوحة</th><td class="plate">${r.plate_no || '—'}</td></tr>
        <tr><th>الموديل</th><td>${r.model || '—'}</td><th>المستخدم</th><td>${r.driver_name || '—'}</td></tr>
        <tr><th>كيلو متر / الساعة</th><td class="num">${meterText(r)}</td><th>تاريخ آخر تغيير</th><td class="num">${date(r.last_change_date)}</td></tr>
      </tbody>
    </table>
    ${box('العطل', r.fault)}
    ${box('سبب العطل', r.fault_cause)}
    ${box('رأي الفني', r.technician_opinion)}
    ${box('ملاحظات الموقع', r.site_notes)}
    ${raw(r.approval_notes ? String(box(r.status === 'rejected' ? 'سبب الرفض' : 'ملاحظات الاعتماد', r.approval_notes, 'small-box')) : '')}
    <div class="signs signs-n mr-signs">
      ${raw(signSlot('requester', sigs.requester, { entityType: 'maintenance_request', entityId: r.id }))}
      <div><span>مشرف الصيانة</span><b>${r.supervisor_name || ' '}</b><em> </em>${raw(signSlot('supervisor', sigs.supervisor, { entityType: 'maintenance_request', entityId: r.id, title: 'التوقيع' }))}</div>
      <div><span>الاعتماد</span><b>${r.approver_name || ' '}</b><em>${decided ? label('mr_status', r.status === 'rejected' ? 'rejected' : 'approved') : 'لم يُعتمد بعد'}</em>
        <small class="num">${r.decided_at ? dateTime(r.decided_at) : ' '}</small>${raw(signSlot('approver', sigs.approver, { entityType: 'maintenance_request', entityId: r.id, title: 'التوقيع والختم' }))}</div>
    </div>
    ${raw(history.length ? html`<p class="mr-hist num">طلبات سابقة لهذه السيارة: ${raw(history.slice(0, 5).map((h) => html`${h.request_no} (${date(h.request_date)} · ${label('mr_status', h.status)})`).join('، '))}</p>` : '')}
    <footer class="off-foot num">طُبع من نظام إدارة الأسطول والمواقع الزراعية — ${date(todayISO())}</footer>
  </article>`;
}

async function renderRequest(el, id, params) {
  let r;
  try { [r] = await api.get('maintenance_requests', { select: '*', id: `eq.${id}` }); }
  catch (e) { if (needsSql(e)) { el.innerHTML = String(sqlNote); return; } throw e; }
  if (!r) { el.innerHTML = html`<div class="empty"><h1>الطلب غير موجود</h1><a class="btn btn-primary" href="#/requests">طلبات الصيانة</a></div>`; return; }
  const sigs = await loadSignatures('maintenance_request', r.id);
  const history = r.vehicle_id ? (await api.get('maintenance_requests', { select: 'id,request_no,request_date,status,fault,last_change_date', vehicle_id: `eq.${r.vehicle_id}`, deleted_at: 'is.null', order: 'request_date.desc,request_no.desc' })).filter((h) => h.id !== r.id) : [];
  const company = r.company_id ? data.companyName(r.company_id) : '';
  const { linked, since } = await requestCosts(r);
  const archived = !!r.deleted_at;
  if (archived) { try { const [x] = await api.get('v_requests_archive', { select: 'deleted_by_name', id: `eq.${r.id}` }); r.deleted_by_name = x?.deleted_by_name; } catch (_) { /* قبل تحديث قاعدة البيانات */ } }
  const canEdit = api.can('edit') && !archived, canApprove = api.can('approve_maintenance') && !archived;
  const btn = (act, t, ic, primary = false) => html`<button class="btn ${primary ? 'btn-primary' : ''}" data-act="${act}">${ic ? icon(ic) : ''}<span>${t}</span></button>`;
  const acts = [];
  if (canEdit && OPEN.includes(r.status)) acts.push(btn('edit', 'تعديل الطلب', 'edit'));
  if (canEdit && r.status === 'new') acts.push(btn('send', 'إرسال للاعتماد', 'shield', true));
  if (canApprove && OPEN.includes(r.status)) acts.push(btn('decide', 'اعتماد أو رفض', 'shield', true));
  if (canEdit && r.status === 'approved') acts.push(btn('start', 'بدء الصيانة', 'wrench', true));
  if (canEdit && ['approved', 'in_progress'].includes(r.status)) acts.push(btn('done', 'تم إنجاز الصيانة', 'wrench', r.status === 'in_progress'), btn('edit', 'رأي الفني والملاحظات', 'edit'));
  if (api.can('create') && r.vehicle_id && ['approved', 'in_progress', 'completed'].includes(r.status) && !r.maintenance_id) acts.push(btn('invoice', 'تسجيل فاتورة الصيانة', 'invoice'));
  el.innerHTML = html`
    <div class="no-print print-bar mr-bar">
      <a class="back" href="${archived ? '#/settings/requests?tab=archive' : '#/requests'}">${icon('back')}<span>${archived ? 'طلبات الصيانة المحذوفة' : 'طلبات الصيانة'}</span></a>
      <div class="btn-row">
        ${raw(acts.join(''))}
        ${btn('print', 'طباعة', 'print')}${btn('pdf', 'تصدير PDF', 'doc')}
        ${raw(api.can('create') && !archived ? String(btn('new', 'طلب صيانة جديد', 'plus')) : '')}
        ${raw(canEdit ? String(btn('archive', 'حذف الطلب إلى السجل', 'clock')) : '')}
      </div>
    </div>
    ${raw(archived ? html`<div class="bad-box archived-box no-print">${icon('alert')}<div><b>هذا الطلب في سجل طلبات الصيانة المحذوفة</b> — حُذف من القوائم بتاريخ <span class="num">${dateTime(r.deleted_at)}</span>${r.deleted_by_name ? ` بواسطة ${r.deleted_by_name}` : ''}${r.delete_reason ? ` · السبب: ${r.delete_reason}` : ''}.
      كل بياناته ومرفقاته وفاتورته المرتبطة محفوظة، ولا يظهر في التنبيهات.${raw(api.can('edit') ? html`<div class="btn-row"><button class="btn btn-primary" data-act="restore">${icon('shield')}<span>استرجاع الطلب</span></button></div>` : '')}</div></div>` : '')}
    ${requestSheet(r, company, history, sigs)}
    <section class="panel no-print mr-track">
      <div class="tab-head"><h2>متابعة الطلب</h2>${mrTag(r.status)}</div>
      <ol class="mr-steps">
        <li class="done"><b>إنشاء الطلب</b><span class="num">${dateTime(r.created_at)}</span></li>
        <li class="${r.status !== 'new' ? 'done' : ''}"><b>إرسال لاعتماد المشرف</b></li>
        <li class="${r.decided_at ? 'done' : ''} ${r.status === 'rejected' ? 'bad' : ''}"><b>${r.status === 'rejected' ? 'مرفوض' : 'الاعتماد'}</b><span class="num">${r.decided_at ? dateTime(r.decided_at) : ''}</span></li>
        <li class="${r.started_at ? 'done' : ''}"><b>قيد الصيانة</b><span class="num">${r.started_at ? dateTime(r.started_at) : ''}</span></li>
        <li class="${r.completed_at ? 'done' : ''}"><b>مكتمل</b><span class="num">${r.completed_at ? dateTime(r.completed_at) : ''}</span></li>
      </ol>
      ${raw(r.maintenance_id ? html`<p>فاتورة الصيانة المرتبطة: <a href="#/maintenance">عرض في سجل فواتير الصيانة</a></p>` : '')}
      ${raw(r.vehicle_id ? html`<p><a href="#/vehicles/${r.vehicle_id}?tab=maint">فتح ملف السيارة ←</a></p>` : '')}
    </section>
    ${raw(costsSection(linked, since, r))}
    <section class="panel no-print">
      <div class="tab-head"><h2>صور العطل والفواتير والتقارير</h2></div>
      <div class="att-box"></div>
    </section>
    <section class="panel no-print">
      <div class="tab-head"><h2>سجل طلبات الصيانة السابقة لهذه السيارة</h2><span class="count num">${num(history.length)}</span></div>
      ${raw(!r.vehicle_id ? '<p class="muted pad">الطلب لمعدة غير مسجلة كسيارة في النظام.</p>' : history.length ? html`<div class="table-wrap"><table class="rtable"><thead><tr><th>رقم الطلب</th><th>التاريخ</th><th>العطل</th><th>تاريخ آخر تغيير</th><th>الحالة</th></tr></thead><tbody>
        ${raw(history.map((h) => html`<tr><td data-l="رقم الطلب"><a class="code strong" href="#/requests/${h.id}">${h.request_no}</a></td><td data-l="التاريخ" class="num">${date(h.request_date)}</td><td data-l="العطل">${short(h.fault)}</td><td data-l="تاريخ آخر تغيير" class="num">${date(h.last_change_date)}</td><td data-l="الحالة">${mrTag(h.status)}</td></tr>`).join(''))}
        </tbody></table></div>` : '<p class="muted pad">لا توجد طلبات سابقة لهذه السيارة.</p>')}
    </section>`;

  const reload = () => renderRequest(el, id, new URLSearchParams());
  const setStatus = async (status, msg) => {
    try { await api.update('maintenance_requests', { id: `eq.${r.id}` }, { status }); saved(msg); reload(); }
    catch (e) { toast(errorText(e), 'error'); }
  };
  bindSignSlots(el, reload);
  el.onclick = async (e) => {
    const b = e.target.closest('[data-act]'); if (!b) return;
    const a = b.dataset.act;
    if (a === 'print') window.print();
    if (a === 'pdf') { toast('في نافذة الطباعة اختر «حفظ كـ PDF» (على الآيفون: مشاركة ← حفظ في الملفات).', 'ok'); setTimeout(() => window.print(), 400); }
    if (a === 'edit' && await requestForm(null, r)) { saved(); reload(); }
    if (a === 'send') { await setStatus('pending_supervisor', 'أُرسل الطلب لاعتماد المشرف'); notifyRequest(r.id); }
    if (a === 'decide' && await decide(r)) { saved('تم تسجيل القرار'); reload(); }
    if (a === 'start') await setStatus('in_progress', 'الطلب الآن قيد الصيانة');
    if (a === 'done' && await confirmBox(DONE_MSG, DONE_OPT)) await setStatus('completed', 'اكتملت الصيانة');
    if (a === 'invoice') {
      const m = await maintForm(r.vehicle_id);
      if (m?.id) { await api.update('maintenance_requests', { id: `eq.${r.id}` }, { maintenance_id: m.id }); saved('تم تسجيل الفاتورة وربطها بالطلب'); reload(); }
    }
    if (a === 'new') { const n = await requestForm(r.vehicle_id); if (n) { saved(`تم حفظ الطلب ${n.request_no}`); location.hash = `#/requests/${n.id}`; } }
    if (a === 'archive' && await archiveRequest(r)) location.hash = '#/requests';
    if (a === 'restore' && await restoreRequest(r)) reload();
  };
  // المرفقات تُحمَّل بعد ربط الأزرار حتى لا تعمل الأزرار ببيانات قديمة أثناء التحميل
  await mountAttachments($('.att-box', el), { entity_type: 'maintenance_request', entity_id: r.id, title: `مرفقات ${r.request_no}` });
  if (params?.get('print') === '1') setTimeout(() => window.print(), 300);
}

// 1.40: ربط الطلب بفواتيره من ملف Excel (cost_lines، قراءة فقط، بدون تغيير في قاعدة البيانات):
//  * «فواتير هذا الطلب»: الصفوف التي عمود «رقم الطلب» فيها = رقم الطلب (MR-000003 أو 3)؛ المزامنة تحفظه في notes «رقم الطلب X».
//  * «فواتير السيارة منذ تاريخ الطلب»: صيانة/كفرات/بطاريات لنفس السيارة بتاريخ الطلب أو بعده (غير المربوطة برقم طلب آخر).
export const orderNoOf = (notes) => { const m = /رقم الطلب\s*([^|]+)/.exec(notes || ''); return m ? m[1].trim() : null; };
export const sameRequestNo = (a, b) => {
  if (!a || !b) return false;
  const n = (x) => String(x).trim().toUpperCase().replace(/^MR-?/, '').replace(/^0+(?=\d)/, '');
  return n(a) === n(b);
};
const COST_SEL = 'id,category,vehicle_id,plate_text,line_date,description,supplier,invoice_no,amount,payment_status,attachment_url,notes';
export async function requestCosts(r) {
  try {
    const [tagged, veh] = await Promise.all([
      api.get('cost_lines', { select: COST_SEL, is_active: 'is.true', notes: 'like.*رقم الطلب*', order: 'line_date.desc.nullslast' }),
      r.vehicle_id ? api.get('cost_lines', { select: COST_SEL, is_active: 'is.true', vehicle_id: `eq.${r.vehicle_id}`, order: 'line_date.desc.nullslast' }) : [],
    ]);
    const linked = tagged.filter((c) => sameRequestNo(orderNoOf(c.notes), r.request_no));
    const ids = new Set(linked.map((c) => c.id));
    const since = veh.filter((c) => !ids.has(c.id) && c.category !== 'oil' && !orderNoOf(c.notes) && c.line_date && r.request_date && c.line_date >= r.request_date);
    return { linked, since };
  } catch (_) { return { linked: [], since: [] }; } // قبل إضافة جدول التكاليف أو بدون صلاحية
}
const COST_LABEL = { maintenance: 'الصيانة', oil: 'الزيت', tires: 'الكفرات', batteries: 'البطاريات' };
function costRows(list) {
  const total = list.reduce((s, c) => s + Number(c.amount || 0), 0);
  return html`<div class="table-wrap"><table class="rtable"><thead><tr><th>التاريخ</th><th>النوع</th><th>البيان</th><th>رقم الفاتورة</th><th>الدفع</th><th>المبلغ</th></tr></thead><tbody>
    ${raw(list.map((c) => html`<tr data-req-cost="${c.id}"><td data-l="التاريخ" class="num">${date(c.line_date)}</td><td data-l="النوع">${COST_LABEL[c.category] || c.category}</td>
      <td data-l="البيان">${short(c.description)}${c.supplier ? ` — ${c.supplier}` : ''}</td>
      <td data-l="رقم الفاتورة" class="num">${c.invoice_no || '—'}${raw(c.attachment_url ? html` <a href="${c.attachment_url}" target="_blank" rel="noopener" aria-label="المرفق">${icon('invoice')}</a>` : '')}</td>
      <td data-l="الدفع">${c.payment_status || '—'}</td><td data-l="المبلغ" class="num strong">${num(c.amount, 2)}</td></tr>`).join(''))}
    </tbody><tfoot><tr><td colspan="5">الإجمالي</td><td class="num strong">${num(total, 2)}</td></tr></tfoot></table></div>`;
}
function costsSection(linked, since, r) {
  return html`<section class="panel no-print mr-costs">
      <div class="tab-head"><h2>فواتير هذا الطلب</h2><span class="count num">${num(linked.length)}</span></div>
      ${raw(linked.length ? costRows(linked) : html`<p class="muted pad">لا توجد فاتورة مكتوب عليها رقم الطلب <b class="num">${r.request_no}</b> في عمود «رقم الطلب» بملف Excel.</p>`)}
      ${raw(since.length ? html`<h3>فواتير السيارة منذ تاريخ الطلب</h3>${raw(costRows(since))}` : '')}
      ${raw(r.vehicle_id ? html`<p><a class="link" href="#/costs?vehicle=${r.vehicle_id}">كل تكاليف السيارة في «تكاليف الصيانة» ←</a></p>` : '')}
    </section>`;
}

// حذف طلب الصيانة = نقله إلى سجل المحذوفات (لا يُمسح شيء، ويمكن استرجاعه)
export async function archiveRequest(r) {
  return openForm({
    title: 'حذف الطلب إلى السجل', draft: false, submitText: 'حذف إلى السجل',
    intro: html`سيُنقل طلب الصيانة <b>${r.request_no}</b> إلى «سجل طلبات الصيانة المحذوفة» في الإعدادات، ويختفي من القوائم والتنبيهات والتقارير.
      لا يُمسح أي شيء: رقمه وبياناته ومرفقاته وفاتورته وسجل تعديلاته تبقى محفوظة، ويمكن استرجاعه في أي وقت.`.toString(),
    fields: [{ name: 'reason', label: 'سبب الحذف (اختياري)', type: 'textarea', full: true }],
    onSubmit: async (v) => { await api.rpc('archive_request', { p_id: r.id, p_reason: v.reason || null }); saved(`نُقل الطلب ${r.request_no} إلى سجل المحذوفات`); return true; },
  });
}
export async function restoreRequest(r) {
  return openForm({
    title: 'استرجاع الطلب', draft: false, submitText: 'استرجاع الطلب',
    intro: html`سيعود طلب الصيانة <b>${r.request_no}</b> إلى قائمة طلبات الصيانة بنفس رقمه وحالته وكل بياناته ومرفقاته.`.toString(),
    fields: [{ name: 'reason', label: 'ملاحظة (اختياري)', type: 'textarea', full: true }],
    onSubmit: async (v) => { await api.rpc('restore_request', { p_id: r.id, p_reason: v.reason || null }); saved(`تم استرجاع الطلب ${r.request_no}`); return true; },
  });
}
