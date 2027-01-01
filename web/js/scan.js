// مسح الباركود بكاميرا الجوال (1.59): QR وباركود المورد (EAN/UPC/Code128...).
// المتصفح الذي فيه BarcodeDetector يُستعمل مباشرة؛ والآيفون يحمّل ZXing (Apache-2.0، web/vendor) عند فتح الكاميرا فقط.
import { html, icon, toast } from './ui.js';

const GO = '#/warehouse/go/';
export const codeUrl = (code) => `${location.origin}${location.pathname}${GO}${encodeURIComponent(code)}`;
// الملصق الجديد رابط، والقديم نص الرمز: الاثنان يعطيان الرمز نفسه
export function pickCode(text) {
  const t = String(text || '').trim(); const i = t.indexOf(GO);
  if (i < 0) return t;
  try { return decodeURIComponent(t.slice(i + GO.length)); } catch (_) { return t.slice(i + GO.length); }
}
const same = (a, b) => String(a || '').toUpperCase() === String(b || '').toUpperCase();
export const findItem = (items, code) => items.find((i) => same(i.barcode, code) || same(i.item_no, code));
export const findLoc = (locs, code) => locs.find((l) => same(l.barcode, code));

const FORMATS = ['qr_code', 'code_128', 'code_39', 'ean_13', 'ean_8', 'upc_a', 'upc_e', 'itf', 'data_matrix'];
let engine = null;
async function native() {
  if (!('BarcodeDetector' in window)) return null;
  try {
    const s = await window.BarcodeDetector.getSupportedFormats();
    if (!['qr_code', 'ean_13', 'code_128'].every((f) => s.includes(f))) return null;
    const d = new window.BarcodeDetector({ formats: FORMATS.filter((f) => s.includes(f)) });
    return async (canvas) => (await d.detect(canvas))[0]?.rawValue || null;
  } catch (_) { return null; }
}
async function zxing() {
  if (!window.ZXing) {
    await new Promise((res, rej) => {
      const s = document.createElement('script');
      s.src = new URL('../vendor/zxing-library-0.23.0/zxing.min.js', import.meta.url).href;
      s.onload = res; s.onerror = () => { s.remove(); rej(new Error('SCAN_LIB')); };
      document.head.appendChild(s);
    });
  }
  const Z = window.ZXing, F = Z.BarcodeFormat;
  const reader = new Z.MultiFormatReader();
  reader.setHints(new Map([[Z.DecodeHintType.TRY_HARDER, true],
    [Z.DecodeHintType.POSSIBLE_FORMATS, [F.QR_CODE, F.EAN_13, F.EAN_8, F.UPC_A, F.UPC_E, F.CODE_128, F.CODE_39, F.ITF, F.DATA_MATRIX]]]));
  return async (canvas) => {
    const { width: w, height: h } = canvas;
    const px = canvas.getContext('2d', { willReadFrequently: true }).getImageData(0, 0, w, h).data;
    const g = new Uint8ClampedArray(w * h);
    for (let i = 0, j = 0; i < g.length; i++, j += 4) g[i] = (px[j] * 2 + px[j + 1] * 5 + px[j + 2]) >> 3;
    try { return reader.decodeWithState(new Z.BinaryBitmap(new Z.HybridBinarizer(new Z.RGBLuminanceSource(g, w, h)))).getText(); }
    catch (_) { return null; }
  };
}
const getEngine = () => (engine ||= native().then((d) => d || zxing()).catch((e) => { engine = null; throw e; }));

function toCanvas(src, sw, sh, max) {
  const k = Math.min(1, max / Math.max(sw, sh)); const c = document.createElement('canvas');
  c.width = Math.round(sw * k); c.height = Math.round(sh * k);
  const x = c.getContext('2d', { willReadFrequently: true }); x.fillStyle = '#fff'; x.fillRect(0, 0, c.width, c.height);
  x.drawImage(src, 0, 0, c.width, c.height); return c;
}
export async function decodeImage(file) {
  const img = new Image(); const url = URL.createObjectURL(file);
  try {
    await new Promise((res, rej) => { img.onload = res; img.onerror = () => rej(new Error('IMAGE')); img.src = url; });
    const dec = await getEngine();
    for (const m of [1000, 1800, 600]) { const t = await dec(toCanvas(img, img.naturalWidth, img.naturalHeight, m)); if (t) return pickCode(t); }
    return null;
  } finally { URL.revokeObjectURL(url); }
}

// نافذة المسح: ترجع الرمز أو null. فيها بديلان دائماً: صورة للباركود، أو كتابة الرقم (تصلح لقارئ USB).
export function scanCode({ title = 'مسح الباركود', hint = 'وجّه الكاميرا إلى الباركود.' } = {}) {
  return new Promise((resolve) => {
    const w = document.createElement('div');
    w.className = 'modal wh-scan'; w.setAttribute('role', 'dialog'); w.setAttribute('aria-modal', 'true'); w.setAttribute('aria-label', title);
    w.innerHTML = html`<div class="modal-panel"><div class="modal-head"><h2>${title}</h2><button type="button" class="icon-btn" data-x aria-label="إغلاق">${icon('close')}</button></div>
      <div class="modal-body"><div class="wh-cam"><video playsinline muted autoplay></video><i aria-hidden="true"></i></div><p class="muted" role="status" data-st>جارٍ تشغيل الكاميرا…</p>
      <form class="wh-scan-man"><input name="code" dir="ltr" autocomplete="off" autocapitalize="characters" placeholder="أو اكتب الرقم" aria-label="رقم الباركود"><button class="btn btn-primary">فتح</button>
      <label class="btn">${icon('camera')}<span>صورة</span><input type="file" accept="image/*" class="sr" data-img></label></form></div></div>`;
    document.body.appendChild(w); document.body.classList.add('modal-open');
    const v = w.querySelector('video'), st = w.querySelector('[data-st]');
    let stream = null, done = false, timer = 0;
    const finish = (code) => {
      if (done) return; done = true; clearTimeout(timer); stream?.getTracks().forEach((t) => t.stop());
      window.removeEventListener('hashchange', gone); w.remove();
      if (!document.querySelector('.modal')) document.body.classList.remove('modal-open');
      if (code) { try { navigator.vibrate?.(60); } catch (_) {} }
      resolve(code || null);
    };
    const gone = () => finish(null);
    window.addEventListener('hashchange', gone);
    w.addEventListener('click', (e) => { if (e.target === w || e.target.closest('[data-x]')) finish(null); });
    w.addEventListener('keydown', (e) => { if (e.key === 'Escape') { e.stopPropagation(); finish(null); } });
    w.querySelector('form').addEventListener('submit', (e) => { e.preventDefault(); const c = pickCode(e.target.elements.code.value); if (c) finish(c); });
    w.querySelector('[data-img]').addEventListener('change', async (e) => {
      const f = e.target.files[0]; if (!f) return; st.textContent = 'جارٍ قراءة الصورة…';
      let c = null; try { c = await decodeImage(f); } catch (_) {}
      e.target.value = ''; if (c) finish(c); else st.textContent = 'لم أجد باركود واضحاً في الصورة. قرّب الكاميرا وصوّر مرة ثانية.';
    });
    (async () => {
      if (!navigator.mediaDevices?.getUserMedia) { st.textContent = 'هذا المتصفح لا يفتح الكاميرا. استعمل «صورة» أو اكتب الرقم.'; return; }
      try {
        const s = await navigator.mediaDevices.getUserMedia({ audio: false, video: { facingMode: { ideal: 'environment' }, width: { ideal: 1280 }, height: { ideal: 720 } } });
        if (done) { s.getTracks().forEach((t) => t.stop()); return; }
        stream = s; v.srcObject = s; await v.play().catch(() => {});
      } catch (e) {
        st.textContent = e?.name === 'NotAllowedError' ? 'الكاميرا غير مسموحة لهذا الموقع. اسمح بها من إعدادات المتصفح، أو استعمل «صورة» أو اكتب الرقم.' : 'تعذر فتح الكاميرا. استعمل «صورة» أو اكتب الرقم.'; return;
      }
      let dec; try { dec = await getEngine(); } catch (_) { st.textContent = 'تعذر تحميل قارئ الباركود. تأكد من الإنترنت أو اكتب الرقم.'; return; }
      st.textContent = hint;
      const tick = async () => {
        if (done) return;
        if (v.readyState >= 2 && v.videoWidth) { let t = null; try { t = await dec(toCanvas(v, v.videoWidth, v.videoHeight, 900)); } catch (_) {} if (t) { finish(pickCode(t)); return; } }
        timer = setTimeout(tick, 180);
      };
      tick();
    })();
  });
}

// زر «مسح» بجانب قائمة اختيار داخل آخر نموذج مفتوح. find(code) ترجع قيمة الخيار أو null.
export function scanInto(name, find, what = 'الصنف') {
  const form = [...document.querySelectorAll('.modal form')].pop(); const f = form?.elements[name]; if (!f) return;
  const b = document.createElement('button'); b.type = 'button'; b.className = 'btn btn-sm wh-scan-btn'; b.dataset.scanFor = name;
  b.innerHTML = String(html`${icon('camera')}<span>مسح ${what}</span>`);
  f.closest('.field').after(b);
  b.addEventListener('click', async () => {
    const c = await scanCode({ title: 'مسح ' + what }); if (!c) return;
    const val = find(c);
    if (val == null || (f.tagName === 'SELECT' && ![...f.options].some((o) => o.value === String(val)))) { toast(`الباركود ${c} ليس من الخيارات المتاحة هنا.`, 'error'); return; }
    f.value = val; f.dispatchEvent(new Event('change', { bubbles: true })); toast(f.tagName === 'SELECT' ? f.selectedOptions[0].textContent : c, 'ok');
  });
}
