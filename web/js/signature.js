// التوقيع الموحد لكل الطلبات ومسارات الاعتماد (1.41، 0029 document_signatures)
//  * الاسم والوقت ومعرّف الموقّع يكتبها الخادم (add_signature) من حساب المستخدم الحالي: لا توقيع باسم شخص آخر.
//  * الصلاحية لكل دور تأتي من الدالة signature_role_allowed (نفس صلاحيات الاعتماد الحالية، بلا إضافة).
//  * توقيع معتمد لا يُستبدل إلا من المسؤول (المدير)، والقديم يبقى محفوظاً (is_active = false).
import * as api from './api.js';
import { html, raw, icon, esc, toast } from './ui.js';
import { dateTime, errorText } from './fmt.js';

export const SIGN_ROLES = {
  requester: 'مقدّم الطلب', supervisor: 'مشرف الصيانة', approver: 'المسؤول المعتمد',
  handover_from: 'المسلِّم', handover_to: 'المستلِم', handover_mgmt: 'اعتماد الإدارة',
  renewal_responsible: 'المسؤول عن التجديد', renewal_manager: 'المدير المختص',
  office_owner: 'موافقة المالك', po_approver: 'معتمد أمر الشراء', report_prepared: 'معدّ التقرير', report_approved: 'معتمد التقرير',
};

// هل يملك المستخدم الحالي صلاحية التوقيع بهذا الدور؟ (التحقق النهائي في الخادم)
export function canSignRole(role) {
  if (!api.can('view')) return false;
  if (api.currentUser()?.is_admin) return true;
  if (role === 'requester') return api.can('create');
  if (['supervisor', 'approver', 'po_approver'].includes(role)) return api.can('approve_maintenance');
  if (role === 'office_owner') return false;
  return api.can('edit');
}

// التواقيع الفعّالة لطلب: { role: {image, signer_name, signed_at, id} }
export async function loadSignatures(entityType, entityId) {
  try {
    const rows = await api.get('document_signatures', { select: 'id,role,image,signer_name,signed_at', entity_type: `eq.${entityType}`, entity_id: `eq.${entityId}`, is_active: 'eq.true' });
    return Object.fromEntries(rows.map((r) => [r.role, r]));
  } catch (e) { return {}; } // قبل تنفيذ 0029 تبقى الصفحة تعمل بدون توقيعات
}

// خانة توقيع واحدة داخل النموذج الرسمي (تُطبع كما هي؛ زر الإضافة لا يُطبع)
export function signSlot(role, sig, { entityType, entityId, title, enabled = true, inplace = false } = {}) {
  const name = title || SIGN_ROLES[role] || role;
  if (sig) {
    return html`<div class="sg-slot" data-role="${role}"><span>${name}</span>
      <div class="sg-pad filled"><img alt="توقيع ${name}" src="${sig.image}"></div>
      <b class="sg-who">${sig.signer_name}</b><small class="num sg-when">${dateTime(sig.signed_at)}</small></div>`;
  }
  const btn = enabled && canSignRole(role)
    ? html`<button type="button" class="sg-add no-print" data-sign-role="${role}" data-entity-type="${entityType}" data-entity-id="${entityId}" data-title="${name}" ${raw(inplace ? 'data-inplace="1"' : '')}>+ إضافة توقيع</button>` : '';
  return html`<div class="sg-slot" data-role="${role}"><span>${name}</span><div class="sg-pad">${raw(btn)}</div><b class="sg-who"> </b><small class="sg-when"> </small></div>`;
}

// ربط أزرار «+ إضافة توقيع» داخل عنصر؛ onDone يُستدعى بعد الحفظ لإعادة رسم الصفحة
export function bindSignSlots(root, onDone) {
  if (root._sgHandler) root.removeEventListener('click', root._sgHandler); // إعادة الرسم لا تكرر المستمع
  root._sgHandler = async (e) => {
    const b = e.target.closest('[data-sign-role]'); if (!b) return;
    const ok = await signFlow(b.dataset.entityType, b.dataset.entityId, b.dataset.signRole);
    if (ok && onDone) onDone();
  };
  root.addEventListener('click', root._sgHandler);
}

export async function signFlow(entityType, entityId, role) {
  const img = await signPad({ title: `توقيع ${SIGN_ROLES[role] || role}` });
  if (!img) return false;
  try { await api.rpc('add_signature', { p_entity_type: entityType, p_entity_id: String(entityId), p_role: role, p_image: img }); toast('تم حفظ التوقيع', 'ok'); return true; }
  catch (e) {
    const m = String(e?.message || '');
    toast(/SIGNATURE_LOCKED/.test(m) ? 'هذا الدور موقّع مسبقاً ولا يغيّره إلا المدير.' : /PERMISSION_DENIED/.test(m) ? 'لا تملك صلاحية التوقيع بهذا الدور.' : errorText(e), 'error');
    return false;
  }
}

// نافذة الرسم: إصبع أو ماوس، حفظ، مسح وإعادة. تُرجع PNG شفافاً مقصوصاً أو null عند الإلغاء.
export function signPad({ title = 'إضافة توقيع' } = {}) {
  return new Promise((resolve) => {
    const wrap = document.createElement('div');
    wrap.className = 'modal sg-modal'; wrap.setAttribute('role', 'dialog'); wrap.setAttribute('aria-modal', 'true');
    wrap.innerHTML = html`<div class="modal-panel"><div class="modal-head"><h2>${title}</h2><button type="button" class="icon-btn" data-x aria-label="إغلاق">${icon('close')}</button></div>
      <div class="modal-body"><div class="sg-canvas-wrap"><canvas aria-label="مساحة رسم التوقيع"></canvas><div class="sg-hint">وقّع هنا بإصبعك أو بالماوس</div></div><p class="form-error" role="alert" hidden></p></div>
      <div class="modal-foot"><button type="button" class="btn" data-x>إلغاء</button><button type="button" class="btn" data-clear>مسح وإعادة الكتابة</button><button type="button" class="btn btn-primary" data-ok>حفظ التوقيع</button></div></div>`;
    document.body.appendChild(wrap); document.body.classList.add('modal-open');
    const cv = wrap.querySelector('canvas'), ctx = cv.getContext('2d'), hint = wrap.querySelector('.sg-hint'), err = wrap.querySelector('.form-error');
    let drawing = false, dirty = false, last = null;
    const size = () => { const r = cv.getBoundingClientRect(), d = window.devicePixelRatio || 1; cv.width = Math.round(r.width * d); cv.height = Math.round(r.height * d); ctx.setTransform(d, 0, 0, d, 0, 0); ctx.lineWidth = 2.4; ctx.lineCap = ctx.lineJoin = 'round'; ctx.strokeStyle = '#0b1f5c'; ctx.fillStyle = '#0b1f5c'; };
    const clear = () => { ctx.clearRect(0, 0, cv.width, cv.height); dirty = false; hint.hidden = false; err.hidden = true; };
    const pt = (e) => { const r = cv.getBoundingClientRect(); return { x: e.clientX - r.left, y: e.clientY - r.top }; };
    size();
    cv.addEventListener('pointerdown', (e) => { e.preventDefault(); cv.setPointerCapture(e.pointerId); drawing = true; last = pt(e); hint.hidden = true; err.hidden = true; ctx.beginPath(); ctx.arc(last.x, last.y, 1.2, 0, 7); ctx.fill(); dirty = true; });
    cv.addEventListener('pointermove', (e) => { if (!drawing) return; e.preventDefault(); const p = pt(e); ctx.beginPath(); ctx.moveTo(last.x, last.y); ctx.lineTo(p.x, p.y); ctx.stroke(); last = p; });
    ['pointerup', 'pointercancel'].forEach((t) => cv.addEventListener(t, () => { drawing = false; }));
    const crop = () => {
      const w = cv.width, h = cv.height, d = ctx.getImageData(0, 0, w, h).data; let x0 = w, y0 = h, x1 = 0, y1 = 0;
      for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) if (d[(y * w + x) * 4 + 3] > 8) { if (x < x0) x0 = x; if (x > x1) x1 = x; if (y < y0) y0 = y; if (y > y1) y1 = y; }
      const m = 8, sx = Math.max(0, x0 - m), sy = Math.max(0, y0 - m), sw = Math.min(w, x1 + m) - sx, sh = Math.min(h, y1 + m) - sy;
      const o = document.createElement('canvas'); o.width = sw; o.height = sh; o.getContext('2d').drawImage(cv, sx, sy, sw, sh, 0, 0, sw, sh);
      return o.toDataURL('image/png');
    };
    const done = (v) => { wrap.remove(); if (!document.querySelector('.modal')) document.body.classList.remove('modal-open'); resolve(v); };
    wrap.addEventListener('click', (e) => {
      if (e.target.closest('[data-x]')) done(null);
      else if (e.target.closest('[data-clear]')) clear();
      else if (e.target.closest('[data-ok]')) { if (!dirty) { err.textContent = 'ارسم توقيعك أولاً.'; err.hidden = false; return; } done(crop()); }
    });
    wrap.addEventListener('keydown', (e) => { if (e.key === 'Escape') done(null); });
  });
}

// كتلة توقيعات للتقارير والـPDF (بدون أزرار، بأنماط مضمّنة لأن التقارير تُرسم خارج صفحة النظام)
export function signPrintBlock(sigs, roles, { extra = [] } = {}) {
  const cell = (role) => {
    const s = sigs?.[role]; const lab = SIGN_ROLES[role] || role;
    return html`<div style="flex:1;border-top:1px solid #8a938d;padding-top:6px;text-align:center;color:#5d6b62;font-size:12px">${raw(s ? html`<div style="height:62px;display:flex;align-items:flex-end;justify-content:center;margin-top:-66px"><img src="${s.image}" alt="" style="max-height:60px;max-width:100%"/></div><div style="color:#1d2b22;font-weight:700;margin-top:4px">${s.signer_name}</div><div style="font-size:11px">${dateTime(s.signed_at)}</div>` : '<div style="height:36px"></div>')}${lab}</div>`;
  };
  return html`<div style="display:flex;gap:24px;margin-top:62px">${raw(roles.map(cell).join(''))}${raw(extra.map((x) => html`<div style="flex:1;border-top:1px solid #8a938d;padding-top:6px;text-align:center;color:#5d6b62;font-size:12px"><div style="height:36px"></div>${x}</div>`).join(''))}</div>`;
}

// خانات داخل النوافذ (مثل نافذة تقرير التجديد): بعد الحفظ تُستبدل الخانة في مكانها بدون إعادة رسم الصفحة
if (typeof document !== 'undefined' && !window.__sgInplace) {
  window.__sgInplace = true;
  document.addEventListener('click', async (e) => {
    const b = e.target.closest('[data-inplace][data-sign-role]'); if (!b) return;
    const { entityType, entityId, signRole: role, title } = b.dataset;
    if (!(await signFlow(entityType, entityId, role))) return;
    const sigs = await loadSignatures(entityType, entityId);
    const slot = b.closest('.sg-slot'); if (slot) slot.outerHTML = String(signSlot(role, sigs[role], { entityType, entityId, title, inplace: true }));
  });
}
