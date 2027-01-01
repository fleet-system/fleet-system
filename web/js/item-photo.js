// صورة الصنف في المستودع (1.60، 0042): مرفق عادي entity_type=wh_item وcategory=item_photo. الصورة الأحدث هي الظاهرة، والقديمة تبقى محفوظة.
import * as api from './api.js';
import { toast } from './ui.js';
import { uploadOne } from './attachments.js';

// { item_id: مسار أحدث صورة }. أي خطأ لا يمنع فتح الصفحة.
export async function latestPhotos(itemId = null) {
  try {
    const rows = await api.get('attachments', { select: 'entity_id,storage_path', entity_type: 'eq.wh_item', category: 'eq.item_photo', deleted_at: 'is.null', ...(itemId ? { entity_id: `eq.${itemId}` } : {}), order: 'uploaded_at.desc', limit: itemId ? 1 : 2000 });
    const m = {}; rows.forEach((r) => { m[r.entity_id] ||= r.storage_path; }); return m;
  } catch (_) { return {}; }
}

const cache = new Map();
const urlOf = (p) => { if (!cache.has(p)) cache.set(p, api.signedUrl(p, 3600).catch((e) => { cache.delete(p); throw e; })); return cache.get(p); };
// يحمّل الصور الظاهرة على الشاشة فقط (img[data-photo])
export function showPhotos(root) {
  const load = async (img) => { try { img.src = await urlOf(img.dataset.photo); } catch (_) { img.remove(); } };
  const io = new IntersectionObserver((es) => es.forEach((e) => { if (e.isIntersecting) { io.unobserve(e.target); load(e.target); } }), { rootMargin: '200px' });
  root.querySelectorAll('img[data-photo]').forEach((i) => io.observe(i));
}

// يفتح الكاميرا أو الألبوم ويحفظ الصورة. يعيد true عند النجاح.
export function addPhoto(itemId) {
  return new Promise((resolve, reject) => {
    const inp = Object.assign(document.createElement('input'), { type: 'file', accept: 'image/*' });
    inp.dataset.itemPhoto = ''; inp.style.display = 'none';
    const end = (fn, v) => { inp.remove(); fn(v); };
    inp.addEventListener('cancel', () => end(resolve, false));
    inp.addEventListener('change', async () => {
      const f = inp.files[0];
      if (!f) return end(resolve, false);
      if (!/^image\//.test(f.type) && !/\.(hei[cf])$/i.test(f.name)) { toast('اختر صورة.', 'error'); return end(resolve, false); }
      if (f.size > 20 * 1048576) { toast('الصورة أكبر من 20 ميجابايت.', 'error'); return end(resolve, false); }
      toast('جارٍ رفع الصورة…', 'ok');
      try { await uploadOne({ entity_type: 'wh_item', entity_id: itemId, file: f, category: 'item_photo' }); end(resolve, true); }
      catch (e) { end(reject, /check constraint|attachments_.*_check/i.test(String(e?.message)) ? new Error('صور الأصناف تحتاج تحديث قاعدة البيانات (0042).') : e); }
    });
    document.body.appendChild(inp); inp.click();
  });
}
