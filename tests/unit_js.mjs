// Unit tests for formatting, date parsing and the XLSX writer/reader (no browser needed).
// Usage: TZ=America/New_York node tests/unit_js.mjs   (run under several TZ values)
import * as fmt from '../web/js/fmt.js';
import * as X from '../web/js/xlsx.js';
import * as PM from '../web/js/predict.js';
import * as OF from '../web/js/office.js';
import * as CM from '../web/js/cost-merge.js';
import * as WI from '../web/js/wh-import.js';

let pass = 0; const fails = [];
const eq = (got, exp, msg) => { if (JSON.stringify(got) === JSON.stringify(exp)) pass++; else fails.push(`${msg}: got ${JSON.stringify(got)} expected ${JSON.stringify(exp)}`); };
const throws = (fn, frag, msg) => { try { fn(); fails.push(`${msg}: no error`); } catch (e) { if (!frag || e.message.includes(frag)) pass++; else fails.push(`${msg}: wrong message ${e.message}`); } };

// ---- parseDate
eq(fmt.parseDate('2026/10/12'), '2026-10-12', 'plain');
eq(fmt.parseDate('٢٠٢٦/١٠/١٢'), '2026-10-12', 'Arabic-Indic digits');
eq(fmt.parseDate('۲۰۲۶/۱۰/۱۲'), '2026-10-12', 'Persian digits');
eq(fmt.parseDate('2026-1-5'), '2026-01-05', 'dash + single digits');
eq(fmt.parseDate(' 2026.03.07 '), '2026-03-07', 'dots + spaces');
eq(fmt.parseDate('2028/02/29'), '2028-02-29', 'leap day 2028');
eq(fmt.parseDate('2000/02/29'), '2000-02-29', 'leap day 2000 (div by 400)');
eq(fmt.parseDate(''), null, 'empty -> null');
eq(fmt.parseDate(null), null, 'null -> null');
throws(() => fmt.parseDate('2026/02/31'), 'غير موجود', '31 Feb');
throws(() => fmt.parseDate('2027/02/29'), 'غير موجود', 'non-leap 29 Feb');
throws(() => fmt.parseDate('2100/02/29'), 'غير موجود', '2100 not leap');
throws(() => fmt.parseDate('2026/13/01'), 'غير موجود', 'month 13');
throws(() => fmt.parseDate('2026/04/31'), 'غير موجود', '31 April');
throws(() => fmt.parseDate('2026/00/10'), 'غير موجود', 'month 0');
throws(() => fmt.parseDate('12/10/2026'), 'YYYY/MM/DD', 'DD/MM/YYYY rejected');
throws(() => fmt.parseDate('abc'), 'YYYY/MM/DD', 'garbage');
throws(() => fmt.parseDate('0026/01/01'), 'غير موجود', 'year < 1900');

// ---- date / dateTime (always Riyadh, whatever the device timezone)
eq(fmt.date('2026-10-12'), '2026/10/12', 'date');
eq(fmt.date('2026-10-12T23:59:00+03:00'), '2026/10/12', 'date from timestamp text keeps the day');
eq(fmt.date(null), '—', 'date null');
const strip = (s) => s.replace(/[⁦⁩]/g, '');
eq(strip(fmt.dateTime('2026-10-11T21:30:00Z')), '2026/10/12 00:30', 'UTC 21:30 = Riyadh next day 00:30');
eq(strip(fmt.dateTime('2026-10-12T00:00:00+03:00')), '2026/10/12 00:00', 'midnight shows 00 not 24');
eq(strip(fmt.dateTime('2026-12-31T23:59:00+03:00')), '2026/12/31 23:59', 'year end');
eq(fmt.dateTime('garbage'), '—', 'invalid timestamp');
const riyadhToday = new Date(Date.now() + 3 * 3600e3).toISOString().slice(0, 10);
eq(fmt.todayISO(), riyadhToday, `todayISO is Riyadh date (device TZ=${process.env.TZ || 'default'})`);

// ---- numbers & money
eq(fmt.money(1234.5), '1,234.50 ر.س', 'money');
eq(fmt.money(0), '0.00 ر.س', 'money zero');
eq(fmt.money(null), '—', 'money null');
eq(fmt.money('11305'), '11,305.00 ر.س', 'money from numeric string (PostgREST numeric)');
eq(fmt.money(0.1 + 0.2), '0.30 ر.س', 'float noise hidden');
eq(fmt.num(1500000), '1,500,000', 'num thousands');
eq(fmt.km(91300), '91,300 كم', 'km');
eq(fmt.toWestern('٠١٢٣٤٥٦٧٨٩'), '0123456789', 'toWestern');

// ---- XLSX serials
eq(X.dateToSerial('1900-03-01'), 61, 'serial 1900-03-01 = 61 (Excel)');
eq(X.dateToSerial('2026-10-12'), 46307, 'serial 2026-10-12');
eq(X.serialToDate(46307), '2026-10-12', 'serial back');
eq(X.serialToDate(46307.99), '2026-10-12', 'serial with time keeps day');
for (const d of ['2000-02-29', '2024-12-31', '2028-02-29', '2050-06-15']) eq(X.serialToDate(X.dateToSerial(d)), d, `round trip ${d}`);

// ---- XLSX write -> read round trip (Arabic, escaping, numbers, dates, many rows)
const rows = Array.from({ length: 1500 }, (_, i) => ({ code: `VEH-${String(i + 1).padStart(4, '0')}`, name: i === 0 ? 'نص <b>&"خاص"</b>' : `سيارة ${i}`, odo: i * 1000, cost: i * 1.5, d: '2026-10-12' }));
const blob = X.writeXlsx([{ name: 'السيارات', columns: [
  { header: 'الرقم', type: 'text', value: (r) => r.code }, { header: 'الاسم', type: 'text', value: (r) => r.name },
  { header: 'العداد', type: 'int', value: (r) => r.odo }, { header: 'التكلفة', type: 'money', value: (r) => r.cost }, { header: 'التاريخ', type: 'date', value: (r) => r.d }], rows }]);
// reader needs DOMParser (browser) -> it is covered by ui_phase7; here the file is checked with openpyxl
const { writeFileSync, mkdtempSync } = await import('node:fs'); const { execFileSync } = await import('node:child_process');
const tmp = mkdtempSync('/tmp/unitjs-') + '/t.xlsx'; writeFileSync(tmp, Buffer.from(await blob.arrayBuffer()));
const py = `import openpyxl,json,sys; ws=openpyxl.load_workbook(sys.argv[1]).active; print(json.dumps([ws.title, ws.max_row, ws.cell(2,2).value, ws.cell(1501,1).value, ws.cell(4,4).value, str(ws.cell(2,5).value), ws.sheet_view.rightToLeft]))`;
const o = JSON.parse(execFileSync('python3', ['-I', '-c', py, tmp]).toString());
eq(o, ['السيارات', 1501, 'نص <b>&"خاص"</b>', 'VEH-1500', 3, '2026-10-12 00:00:00', true], 'xlsx 1500 rows readable by openpyxl (escaping, money, date, RTL)');


// ---- 1.36 الصيانة التنبؤية (منطق خالص)
{
  const T = '2026-11-20';
  eq(PM.daysBetween('2026-10-31', '2026-11-20'), 20, 'pm daysBetween');
  eq(PM.addDays('2026-12-25', 10), '2027-01-04', 'pm addDays over year end');
  eq(PM.tireKind('بنشر كفر'), 'puncture', 'pm tire puncture'); eq(PM.tireKind('رقعة ألماني داخلية'), 'puncture', 'pm tire patch');
  eq(PM.tireKind('كفرات جورني 205/70/15'), 'purchase', 'pm tire purchase'); eq(PM.tireKind('كفر تركيب مع ترصيص + كفرات مستعملة'), 'purchase', 'pm used tires = purchase');
  eq(PM.tireKind('خدمة كفرات - سيارة مستعملة'), 'service', 'pm tire service'); eq(PM.tireKind('تغيير كفر'), 'service', 'pm tire swap');
  eq(Math.round(PM.usageRate([{ date: '2026-10-01', km: 1000 }, { date: '2026-10-11', km: 3000 }])), 200, 'pm usage rate 200 km/day');
  eq(PM.usageRate([{ date: '2026-10-01', km: 1000 }, { date: '2026-10-03', km: 3000 }]), null, 'pm usage rate needs 7+ days');
  const V = [{ id: 'a', plate_no: 'A 1', oil_interval_km: 10000, odometer: 105000, odometer_updated_at: '2026-11-10' }, { id: 'b', plate_no: 'B 2', oil_interval_km: 10000, odometer: 0 }, { id: 'c', plate_no: 'C 3', oil_interval_km: 10000, odometer: 0 }];
  const r = PM.analyze({ today: T, vehicles: V,
    oil: [{ vehicle_id: 'a', change_date: '2026-10-01', odometer: 98000 }, { vehicle_id: 'b', change_date: '2026-07-01', odometer: 0 }],
    readings: [],
    costs: [
      { vehicle_id: 'a', category: 'oil', line_date: '2026-10-01', notes: 'الممشى 98000 | x', amount: 100 },
      { vehicle_id: 'b', category: 'maintenance', line_date: '2026-07-10', description: 'شغل يد إصلاح مكيف تعبئة فريون', amount: 400 },
      { vehicle_id: 'b', category: 'maintenance', line_date: '2026-07-20', description: 'قطع غيار ثلاجة مكيف', amount: 300 },
      { vehicle_id: 'b', category: 'maintenance', line_date: '2026-10-15', description: 'تعبئة فريون مكيف', amount: 200 },
      { vehicle_id: 'b', category: 'maintenance', line_date: '2026-10-16', description: 'شغل يد: ديسك وصحن وفحمة كلتش', amount: 3000 },
      { vehicle_id: 'c', category: 'tires', line_date: '2026-09-01', description: 'بنشر كفر', quantity: 1, amount: 10 },
      { vehicle_id: 'c', category: 'tires', line_date: '2026-10-01', description: 'بنشر كفر', quantity: 1, amount: 10 },
      { vehicle_id: 'c', category: 'tires', line_date: '2026-11-01', description: 'بنشر كفر', quantity: 2, amount: 10 },
      { vehicle_id: 'c', category: 'tires', line_date: '2026-11-02', description: 'كفرات جديدة 4', quantity: 4, amount: 800 },
    ] });
  const a = r.rows.find((x) => x.v.id === 'a'), b = r.rows.find((x) => x.v.id === 'b'), c = r.rows.find((x) => x.v.id === 'c');
  eq(Math.round(a.rate), 175, 'pm rate from oil km + odometer (7000 km / 40 days)');
  eq([a.oil.dueKm, a.oil.basis, a.oil.leftKm], [108000, 'km', 108000 - (105000 + 175 * 10)], 'pm oil due by km');
  eq(a.oil.level, 'warn', 'pm oil due within 14 days -> warn');
  eq(b.oil.level, 'bad', 'pm oil no km, 142 days old -> overdue');
  eq(b.faults.map((f) => [f.key, f.times]), [['ac', 2]], 'pm AC recurring twice (Jul parts+labor = 1, Oct = 1); clutch once = not recurring');
  eq(b.faults.some((f) => f.key === 'brakes'), false, 'pm clutch disc is not brakes');
  eq(b.cost.flag, 'rising', 'pm rising cost (3200 vs 700)');
  eq(c.tires.punctures, 3, 'pm punctures in 90 days');
  eq(c.alerts.some((x) => x.kind === 'puncture'), true, 'pm puncture alert');
  eq([c.tires.lastDate, c.tires.basis, c.tires.dueDate], ['2026-11-02', 'age', '2028-11-01'], 'pm tire due by age');
  eq(r.rows[0].level, 'bad', 'pm sorted: urgent first');
}
{ // 1.37/1.38: مكتب الأسطول
  eq(OF.routeAgent('السيارة 1624 تحتاج غيار زيت'), 'oil', 'office route: oil');
  eq(OF.routeAgent('جهز طلب صيانة المكيف خربان'), 'maintenance', 'office route: maintenance');
  eq(OF.routeAgent('الاستمارة تنتهي جدد التأمين'), 'docs', 'office route: docs');
  eq(OF.routeAgent('فاتورة غير مدفوعة للمورد'), 'expenses', 'office route: expenses');
  eq(OF.routeAgent('أضف الصف في ملف الإكسل'), 'expenses', 'office route: excel sync goes to expenses');
  eq(OF.routeAgent('السيارة ما لها قراءة عداد'), 'fleet', 'office route: fleet');
  eq(OF.routeAgent('طلب شراء قطع غيار من مورد'), 'purchasing', 'office route: purchasing');
  eq(OF.routeAgent('صار حادث للسيارة'), 'manager', 'office route: accidents has no task queue yet, stays with the manager');
  eq([OF.agentById('custody').id, OF.agentById('excel').id, OF.agentById('food').id, OF.AGENTS.length, OF.TASK_AGENTS.length], ['expenses', 'fleet', 'purchasing', 9, 8], 'office: db ids map to the new agents');
  eq(OF.routeAgent('مرحبا كيف الحال'), 'manager', 'office route: unknown stays with the manager');
  eq([OF.levelOf(0).lv, OF.levelOf(49).lv, OF.levelOf(50).lv, OF.levelOf(3000).lv, OF.levelOf(9999).pct], [1, 1, 2, 10, 100], 'office levels');
  const o = OF.buildOffice({ now: '2026-11-20T08:00:00Z',
    requests: [{ id: 'r1', request_no: 'MR-1', status: 'approved', fault: 'مكيف' }, { id: 'r2', status: 'completed' }],
    docs: [{ owner_type: 'vehicle', owner_id: 'v1', doc_type: 'registration', status: 'expired', subject_label: 'A' }, { status: 'valid' }],
    costs: [{ category: 'maintenance', payment_status: 'غير مدفوع', amount: 100, synced_at: '2026-11-10T00:00:00Z' }, { category: 'oil', payment_status: 'مدفوع', synced_at: '2026-11-09T00:00:00Z' }],
    alerts: [{ kind: 'oil', level: 'bad', text: 'زيت', plate: 'P1', vid: 'v1' }, { kind: 'cost', level: 'warn', text: 'مصاريف', plate: 'P1', vid: 'v1' }],
    vehicles: [{ id: 'v1', plate_no: 'P1', odometer_updated_at: '2026-09-01T00:00:00Z' }, { id: 'v2', plate_no: 'P2', odometer_updated_at: '2026-11-19T00:00:00Z' }],
    tasks: [{ id: 't1', agent: 'docs', status: 'needs_you', title: 'جدد', is_active: true }, { id: 't2', agent: 'docs', status: 'done', done_at: '2026-11-20T07:00:00Z', title: 'x' }] });
  const g = (id) => o.agents.find((a) => a.id === id);
  eq([g('maintenance').items.length, g('maintenance').state], [1, 'working'], 'office maintenance: 1 open request');
  eq([g('docs').state, g('docs').delivered, g('docs').level.xp], ['waiting', true, 5 + 20], 'office docs waiting + delivered + xp');
  eq([g('expenses').items.map((x) => x.kind).sort().join(), o.syncAge], ['cost,sync,unpaid', 10], 'office expenses: unpaid + stale sync + cost spike');
  eq([g('fleet').items.length, g('fleet').scanned, g('fleet').spark[12]], [1, 2, 1], 'office fleet: stale odometer, scanned, spark');
  eq([g('oil').items.length, g('oil').state, g('accidents').state, g('purchasing').scanned], [1, 'alert', 'idle', 0], 'office oil alert, accidents idle');
  const br = OF.buildBrief(o, [{ id: 't1', agent: 'docs', status: 'needs_you', title: 'جدد' }]);
  eq([br.counts.needs_you, br.broke.length >= 2], [1, true], 'office brief: needs you + broke');
}

// ---- 1.53 mergeCosts: كل فاتورة مرة واحدة
{
  const vexp = [{ category: 'maintenance', record_id: 'm1', expense_date: '2026-12-01', total: 95 }, { category: 'maintenance', record_id: 'm2', expense_date: '2026-12-02', total: 40 }, { category: 'oil_change', record_id: 'o1', expense_date: '2026-12-03', total: 175 }, { category: 'accident', record_id: 'a1', expense_date: '2026-12-04', total: 500 }];
  const legacy = [{ id: 'm1', invoice_no: 'DUP-1' }, { id: 'm2', invoice_no: 'OLD-2' }, { id: 'o1', invoice_no: null }];
  const lines = [{ id: 'c1', category: 'maintenance', invoice_no: 'DUP-1', amount: '95', line_date: '2026-12-01', vehicle_id: 'v1' }, { id: 'c2', category: 'tires', invoice_no: 'T-1', amount: 10, line_date: '2026-12-05', vehicle_id: 'v1' }, { id: 'c3', category: 'batteries', invoice_no: 'B-1', amount: 15, line_date: null }];
  const r = CM.mergeCosts(vexp, legacy, lines, (id) => (id === 'v1' ? { site_id: 's1', site_company_id: 'k1' } : null));
  eq(r.length, 5, 'merge: dup legacy removed, undated line skipped');
  eq(r.reduce((s, x) => s + x.total, 0), 95 + 40 + 175 + 500 + 10 - 0, 'merge: total counts each invoice once');
  eq(r.find((x) => x.record_id === 'c2').site_id, 's1', 'merge: site from vehicle');
  eq(r.find((x) => x.record_id === 'c2').category, 'tires', 'merge: tires category');
}

// ---- 1.55 تعريب أسماء القطع، وتكلفة كل سيارة
{
  const { arText } = await import('../web/js/parts-ar.js');
  for (const [a, b] of [
    ['بوب كات: STOP SOLENOID 12V (ES1008ZT / 1503ES-12A5)', 'بوب كات: سلونيد إيقاف المحرك 12V (ES1008ZT / 1503ES-12A5)'],
    ['فلتر ديزل FUEL FILTER 10414-1235', 'فلتر ديزل 10414-1235'], ['قطع غيار FUEL FILTER 10414-1235', 'قطع غيار فلتر ديزل 10414-1235'],
    ['(BELT ENG 898020247، BELT AC 897985121)', '(سير مكينة 898020247، سير مكيف 897985121)'], ['SHARA (شراع) × 1', 'شراع × 1'],
    ['مساعد أمامي YMC SHOCK ABSORBER FRT ×1', 'مساعد أمامي واي إم سي ×1'],
    ['user@shell.com', 'user@shell.com'], ['ب ح د DJB 1624', 'ب ح د DJB 1624'], ['DJB-1624-plate.pdf', 'DJB-1624-plate.pdf'], ['نص  عربي', 'نص  عربي'], [null, '']]) eq(arText(a), b, `arText: ${a}`);
  const VC = await import('../web/js/vehicle-cost.js');
  const P = [{ date: '2026-01-01', km: 1000 }, { date: '2026-04-01', km: 6000 }];
  eq(VC.distance(P, '2026-01-01', '2026-12-31').km, 5000, 'distance between first and last reading');
  eq([VC.distance(P.slice(0, 1), '2026-01-01', '2026-12-31'), VC.distance([...P, { date: '2026-05-01', km: 500 }], '2026-01-01', '2026-12-31')], [null, null], 'one reading or a reading going down = no guess');
  const ex = [['v1', 'maintenance', '2026-02-01', 1000], ['v1', 'tires', '2026-08-01', 700], ['v1', 'accident', '2026-02-02', 9000], ['v2', 'oil_change', '2026-02-01', 100], [null, 'maintenance', '2026-02-01', 50], ['v1', 'maintenance', '2025-02-01', 5]]
    .map(([vehicle_id, category, expense_date, total]) => ({ vehicle_id, category, expense_date, total }));
  const r = VC.vehicleCosts({ vehicles: [{ id: 'v1' }, { id: 'v2' }], expenses: ex, points: { v1: P }, from: '2026-01-01', to: '2026-12-31' });
  eq([r.total, r.unlinked, r.rows[0].total, r.rows[0].perKm, r.rows[1].perKm], [1800, 50, 1700, 0.2, null], 'vehicle cost: totals, unlinked, cost per km over the readings window only');
}

// ---- 1.57 أعلى صفحة السيارة
{
  const { heroModel } = await import('../web/js/vehicle-hero.js');
  const m = heroModel({ today: '2027-01-15', v: { id: 'v1', odometer: 9000, odometer_updated_at: '2026-12-20T09:00:00Z', oil_next_odometer: 14000, oil_remaining_km: 2500 },
    odo: [{ vehicle_id: 'v1', reading: 4000, read_at: '2026-06-01T08:00:00Z' }], oil: [{ id: 'o1', vehicle_id: 'v1', change_date: '2026-06-01', odometer: 4000, invoice_no: 'A1' }],
    costs: [{ category: 'oil_change', record_id: 'o1', vehicle_id: 'v1', expense_date: '2026-06-01', total: 200 }, { category: 'accident', record_id: 'x', vehicle_id: 'v1', expense_date: '2026-12-01', total: 9999 }],
    lines: [{ id: 'c1', category: 'oil', vehicle_id: 'v1', line_date: '2026-06-01', invoice_no: 'A1', amount: 200 }, { id: 'c2', category: 'maintenance', vehicle_id: 'v1', line_date: '2026-12-10', invoice_no: 'B1', amount: 800 }, { id: 'c3', category: 'tires', vehicle_id: 'v1', line_date: '2025-01-01', invoice_no: 'C1', amount: 5000 }] });
  eq([m.year, m.perKm, m.km, m.left, m.oilPct], [1000, 0.2, 5000, 2500, 25], 'vehicle hero: last year counted once, no accidents, cost per km, oil left');
  eq(m.months.map((x) => [x.key, x.total]), [['2026-08', 0], ['2026-09', 0], ['2026-10', 0], ['2026-11', 0], ['2026-12', 800], ['2027-01', 0]], 'vehicle hero: six months across the new year');
  const e = heroModel({ today: '2027-01-15', v: { id: 'v2', odometer: 0 } });
  eq([e.year, e.perKm, e.left, e.oilPct], [0, null, null, null], 'vehicle hero: nothing recorded = no guess');
}

// ---- 1.60 البحث الواحد
{
  const { findItems } = await import('../web/js/quick.js');
  const d = { pages: [{ id: 'oil', t: 'تغيير الزيت' }, { id: 'documents', t: 'الوثائق والتنبيهات' }, { id: 'costs', t: 'تكاليف الصيانة' }], actions: [{ id: 'oil?new=1', t: 'إضافة تغيير زيت' }], cars: [{ id: '1', plate_no: 'ب ح د DJB 1624', code: 'VEH-0001', make: 'تويوتا' }, { id: '2', plate_no: 'أ ب ج 99', code: 'VEH-1624' }] };
  const ids = (q) => { const r = findItems(q, d); return [...r.pages, ...r.actions, ...r.cars].map((x) => x.id); };
  eq([ids('زيت'), ids('تأمين'), ids('1624 ب ح د'), ids('1624'), ids('ا ب ج'), ids('  ')], [['oil', 'oil?new=1'], ['documents'], ['1'], ['1', '2'], ['2'], []], 'one search: pages, related words, actions, plates in any order, plate before code');
}

// ---- warehouse item import (1.59)
{
  const ctx = { items: [{ id: 'i1', name: 'علف دجاج', barcode: 'IT-000001' }, { id: 'i2', name: 'زيت', barcode: '628100' }], cats: [{ id: 'c1', name: 'أعلاف' }],
    locs: [{ id: 'L1', barcode: 'WH-001-A1' }, { id: 'L2', barcode: 'WH-001-Z', is_structural: true }], opened: new Set([WI.openKey('i1', 'L1', '')]) };
  const H = ['ملاحظة', 'اسم الصنف', 'باركود المورد', 'التصنيف', 'الحد الأدنى', 'يتتبع بالدفعات (نعم/لا)', 'له صلاحية (نعم/لا)', 'باركود القسم', 'الكمية الموجودة', 'رقم الدفعة', 'تاريخ الصلاحية'];
  const rows = WI.readRows([{ name: 'x', rows: [['عنوان']] }, { name: 'y', rows: [['كشف'], H,
    [null, 'لقاح', 6281234567890, 'أدوية', '١٠', 'نعم', 'نعم', 'wh-001-a1', 5, 'B1', { serial: 46388 }], [],
    [null, 'علف  دجاج', null, 'اعلاف', null, null, null, 'WH-001-A1', 7], [null, 'لقاح', null, null, null, null, null, 'WH-001-A1', 3, 'B2', '2027/05/01'],
    [null, 'مسمار', null, null, 'كثير'], [null, null, '55'], [null, 'برغي', null, null, null, null, null, 'WH-9', 2], [null, 'صامولة', null, null, null, null, null, 'WH-001-Z', 2],
    [null, 'شيء', '628100'], [null, 'لقاح'], [null, 'سماد', null, null, null, 'نعم', null, 'WH-001-A1', 2], [null, 'حبل', null, null, null, 'ربما']] }]);
  eq(rows.length, 11, 'import: blank rows skipped, sheet found by its header');
  const pl = WI.plan(rows, ctx), st = pl.map((r) => r.status);
  eq(st, ['new', 'exists', 'same', 'error', 'error', 'error', 'error', 'error', 'error', 'error', 'error'], 'import: row states');
  eq([pl[0].def.barcode, pl[0].def.min_qty, pl[0].def.track_expiry, pl[0].open.expiry, pl[0].open.loc, pl[0].newCat], ['6281234567890', 10, true, '2027-01-01', 'L1', true], 'import: numeric barcode, Arabic digits, Excel date, section');
  eq([pl[1].itemId, pl[1].open.done, pl[1].newCat], ['i1', true, false], 'import: existing item matched by name, opening quantity not repeated');
  eq(pl[0].line, 3, 'import: line number matches the Excel row');
  eq([pl[3].errors[0].includes('ليس رقماً'), pl[4].errors[0], pl[5].errors[0].includes('WH-9'), pl[6].errors[0].includes('تنظيمي'), pl[7].errors[0].includes('باسم مختلف'), pl[8].errors[0].includes('مكرر'), pl[9].errors[0], pl[10].errors[0].includes('نعم أو لا')],
    [true, 'اسم الصنف فارغ', true, true, true, true, 'اكتب رقم الدفعة', true], 'import: each bad row explains itself');
  eq(WI.readRows([{ name: 'z', rows: [['a', 'b']] }]), null, 'import: file without the header is refused');
}

console.log(`unit_js TZ=${process.env.TZ || 'default'}: PASS ${pass}, FAIL ${fails.length}`);
for (const f of fails) 
console.log('  FAIL', f);
process.exit(fails.length ? 1 : 0);
