// 1.55: تعريب العرض: أسماء قطع الغيار والماركات الإنجليزية داخل بيانات الفواتير تظهر بالعربي.
// العرض فقط: لا يغيّر قاعدة البيانات ولا Excel، وأرقام القطع (مثل 898020247) تبقى كما هي.
// لإضافة كلمة جديدة: سطر في PARTS (اسم قطعة) أو WORDS (ماركة/وصف).
const PARTS = {
  'STOP SOLENOID': 'سلونيد إيقاف المحرك', 'END CAP': 'غطاء طرفي', CUTOUT: 'قاطع كهرباء', 'FUSE SET': 'طقم فيوزات', FUSE: 'فيوز',
  SHELLAC: 'لاصق شيلاك', SHALLAK: 'لاصق شيلاك', 'LOCK TITE': 'لاصق براغي', 'FUEL FILTER': 'فلتر ديزل', 'OIL FILTER': 'فلتر زيت', 'AIR FILTER': 'فلتر هواء',
  'GEAR OIL': 'زيت قير', 'ENGINE OIL': 'زيت مكينة', 'SHOCK ABSORBER FRT': 'مساعد أمامي', 'SHOCK ABSORBER': 'مساعد', 'SHOCK FRT': 'مساعد أمامي',
  'BALL JOINT UP': 'ركبة مقص علوية', 'BALL JOINT DWN': 'ركبة مقص سفلية', 'BALL JOINT': 'ركبة مقص', 'TIE ROD END': 'طرف دركسون',
  'BREAK PAD': 'فحمات فرامل', 'BRAKE PAD': 'فحمات فرامل', 'BUSH ARM DWN': 'جلبة مقص سفلي', 'BELT ENG': 'سير مكينة', 'BELT AC': 'سير مكيف',
  EVAPORATOR: 'ثلاجة مكيف', NOZZLE: 'بخاخ ديزل', 'REAR LAMP': 'إسطب خلفي', 'STUB KALFI': 'إسطب خلفي', DISC: 'صحن كلتش', 'SAHAN +FAMA': 'صحن وفحمات',
  'JILDA SISTHA FRT': 'جلدة أمامية', 'JILDA MEGAS FOOK': 'جلدة مقص علوي', 'VISMAR THAVASN': 'فيسمار',
  'ORING SET': 'طقم حلقات مطاطية', ORING: 'حلقة مطاطية', 'OIL COOLER GAS': 'وجه مبرد الزيت', 'GASKIT KIT AFTER COOLER': 'طقم وجيه مبرد الهواء',
  'REBUILD KIT W/PUMP': 'طقم تجديد مع الطرمبة', 'PUMP SERVICE CHARGE': 'أجرة صيانة الطرمبة', 'INJECTOR SERVICE CHARGE': 'أجرة صيانة البخاخات',
  'BEARING SLEEVE': 'جلبة رولمان بلي', CONTACTOR: 'كونتاكتور كهرباء', 'CLOTH BUNDLE WHITE': 'ربطة قماش أبيض', 'DIESEL SPRAY GUN ITALY': 'مسدس رش ديزل إيطالي',
  SHARA: 'شراع', DIAGNOSIS: 'تشخيص', 'AIRPORT PARKING': 'مواقف المطار',
};
const WORDS = {
  ISUZU: 'إيسوزو', TOYOTA: 'تويوتا', MITSUBISHI: 'ميتسوبيشي', SUZUKI: 'سوزوكي', BOBCAT: 'بوب كات', DMAX: 'ديماكس', 'D-MAX': 'ديماكس',
  SHELL: 'شل', PETROMIN: 'بترومين', CHEETAH: 'شيتا', SCHNEIDER: 'شنايدر', ABRO: 'أبرو', 'SUPER GITI': 'سوبر جيتي', 'TOOLS LAND': 'تولز لاند',
  YMC: 'واي إم سي', TAIWAN: 'تايواني', JPN: 'ياباني', LTR: 'لتر', RH: 'يمين', LH: 'يسار', FRT: 'أمامي', 'VET PIONEERS': 'رواد البيطرة', ALQASSIM: 'القصيم',
  'PANADOL EXTRA': 'بنادول إكسترا', BRUFEN: 'بروفين', CLARITIN: 'كلاريتين', CLARINASE: 'كلاريناز', SCOPINAL: 'سكوبينال', TAB: 'حبة',
};
const AR = /[\u0621-\u064A]/;
const MAP = new Map([...Object.entries(PARTS).map(([k, v]) => [k, [v, true]]), ...Object.entries(WORDS).map(([k, v]) => [k, [v, false]])]);
const rx = (k) => k.replace(/[.*+?^${}()|[\]\\/]/g, '\\$&').replace(/ /g, '\\s+');
const RX = new RegExp(`(?<![A-Za-z0-9_./@-])(${[...MAP.keys()].sort((a, b) => b.length - a.length).map(rx).join('|')})(?![A-Za-z0-9_/@]|-[A-Za-z]|\\.[A-Za-z])`, 'gi');
const GENERIC = /(غيار|كهرباء|عدد|قطعة|مستعملة)\s*$/;  // «قطع غيار» ليست اسم القطعة نفسها

export function arText(text) {
  const s = String(text ?? '');
  if (!/[A-Za-z]{2}/.test(s)) return s;
  let out = '', at = 0;
  for (const m of s.matchAll(RX)) {
    out += s.slice(at, m.index); at = m.index + m[0].length;
    const [ar, part] = MAP.get(m[0].toUpperCase().replace(/\s+/g, ' '));
    const before = out.trimEnd();
    // الاسم العربي مكتوب قبله مباشرة (مثل: «فلتر ديزل FUEL FILTER») فلا نكرره
    if (before.endsWith(ar) || (part && AR.test(before.slice(-1)) && !GENERIC.test(before))) { out = before; continue; }
    out += ar;
  }
  if (!at) return s;
  // «شراع (شراع)» تصير «شراع»
  return (out + s.slice(at)).replace(/ {2,}/g, ' ').replace(/([\u0621-\u064A]{3,}) \(\1\)/g, '$1');
}

// يعرّب كل نص يظهر في الصفحة (الجداول والبطاقات والنوافذ) دون لمس حقول الإدخال حتى لا يُحفظ نص مترجم بدل الأصلي
const SKIP = 'input,textarea,select,option,script,style,code,pre,svg,[contenteditable],[data-noar],[dir=ltr]';
function node(t) {
  if (!/[A-Za-z]{2}/.test(t.data) || !t.parentElement || t.parentElement.closest(SKIP)) return;
  const v = arText(t.data);
  if (v !== t.data) { if (!t.parentElement.title) t.parentElement.title = t.data.trim(); t.data = v; }
}
function walk(n) {
  if (n.nodeType === 3) { node(n); return; }
  if (n.nodeType !== 1) return;
  const w = document.createTreeWalker(n, NodeFilter.SHOW_TEXT); const all = [];
  while (w.nextNode()) all.push(w.currentNode);
  all.forEach(node);
}
export function arabizePage(root = document.body) {
  walk(root);
  new MutationObserver((ms) => { for (const m of ms) { if (m.type === 'characterData') node(m.target); else m.addedNodes.forEach(walk); } })
    .observe(root, { childList: true, subtree: true, characterData: true });
}
