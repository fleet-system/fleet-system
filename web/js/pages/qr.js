// ملصقات الباركود للسيارات (1.45): #/qr لكل السيارات، #/qr/<id> لسيارة واحدة. الطباعة من المتصفح.
import * as api from '../api.js';
import { html, raw, icon, toast, $ } from '../ui.js';
import { vehicleQr } from '../vehicle-qr.js';

export async function renderQr(el, id) {
  const rows = await api.get('v_vehicles_overview', { select: 'id,code,plate_no,make,model,vehicle_type', order: 'code', ...(id ? { id: `eq.${id}` } : {}) });
  if (id && !rows.length) { el.innerHTML = html`<div class="empty"><h1>السيارة غير موجودة</h1><a class="btn btn-primary" href="#/vehicles">قائمة السيارات</a></div>`; return; }
  const label = (v) => html`<div class="qr-label" data-qr-id="${v.id}">
      <img src="${vehicleQr(v.id)}" alt="باركود ${v.plate_no}" width="150" height="150">
      <b class="qr-plate">${v.plate_no || ''}</b>
      <span class="qr-code num">${v.code}</span>
      <small class="qr-type">${[v.make, v.model].filter(Boolean).join(' ') || v.vehicle_type || ''}</small>
    </div>`;
  el.innerHTML = html`<div class="no-print print-bar"><a class="back" href="#/${id ? `vehicles/${id}` : 'vehicles'}">${icon('back')}<span>${id ? 'بطاقة السيارة' : 'السيارات'}</span></a>
    <div class="row">${raw(id ? html`<a class="btn" href="#/qr">كل السيارات</a>` : '')}<button class="btn btn-primary" data-qr-print>${icon('print')}<span>طباعة الملصقات</span></button></div></div>
    <p class="muted small no-print">كل باركود يفتح بطاقة سيارته كاملة (بياناتها، الوثائق، الصيانة والفواتير) بعد تسجيل الدخول، وبحسب صلاحيات المستخدم. لا توجد بيانات داخل الباركود نفسه سوى رابط البطاقة.</p>
    <div class="qr-sheet">${raw(rows.map(label).join(''))}</div>`;
  el.onclick = (e) => { if (e.target.closest('[data-qr-print]')) { toast('في نافذة الطباعة اختر «حفظ كـ PDF» أو الطابعة.', 'ok'); setTimeout(() => window.print(), 300); } };
}
