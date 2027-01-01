// Unit tests for supabase/functions/push/logic.js (messages, dedupe day, key checks). Usage: node push_logic_test.mjs
import { dailyMessage, stockMessage, requestMessage, testMessage, riyadhDay, sameKey, isGone, isUuid } from '../supabase/functions/push/logic.js';
let pass = 0, fail = 0;
const ok = (c, m) => { if (c) { pass++; console.log('ok  ', m); } else { fail++; console.log('FAIL', m); } };

ok(dailyMessage([]) === null && dailyMessage([{ doc_type: 'registration', status: 'valid', days_left: 300 }]) === null, 'nothing expired or expiring: no daily message');
const rows = [
  { doc_type: 'registration', status: 'expired', days_left: -400, subject_label: 'ب ح د 1624' },
  { doc_type: 'registration', status: 'expired', days_left: -10, subject_label: 'x' },
  { doc_type: 'periodic_inspection', status: 'expired', days_left: -5, subject_label: 'y' },
  { doc_type: 'insurance', status: 'expiring', days_left: 25, subject_label: 'ح ك و 2377' },
  { doc_type: 'periodic_inspection', status: 'expiring', days_left: 13, subject_label: 'ح ك و UKJ 2377' },
  { doc_type: 'delegate_license', status: 'expired', days_left: -3, subject_label: 'z' },
];
const m = dailyMessage(rows);
ok(m && m.title === 'تنبيهات وثائق السيارات' && m.url === '#/dashboard', 'daily message title and link');
ok(m.body.includes('منتهية: 3') && m.body.includes('استمارة 2') && m.body.includes('فحص 1'), `expired counted by type, delegate licences left out [${m.body}]`);
ok(m.body.includes('تنتهي قريباً: 2') && m.body.includes('فحص ح ك و UKJ 2377 بعد 13 يوم'), 'nearest expiring document named');
ok(!dailyMessage(rows.filter((r) => r.status === 'expiring')).body.includes('منتهية'), 'only expiring: no expired line');

const D = '2027-01-01';
ok(stockMessage([{ name: 'a', min_qty: 5, available_qty: 5 }, { name: 'b', min_qty: 0, available_qty: 0 }], [{ item_name: 'c', batch_id: '1', expiry_date: '2027-03-01', qty: 4 }, { item_name: 'd', expiry_date: null, qty: 4 }], D) === null && stockMessage(null, null, D) === null, 'enough stock and far expiry: no stock message');
const sm = stockMessage([{ name: 'علف', min_qty: '10.000', available_qty: '4.500' }, { name: 'زيت', min_qty: 5, available_qty: 0 }], [
  { item_name: 'لقاح', batch_id: '1', expiry_date: '2027-01-20', qty: 3 }, { item_name: 'لقاح', batch_id: '1', expiry_date: '2027-01-20', qty: 2 },
  { item_name: 'دواء', batch_id: '2', expiry_date: '2026-12-31', qty: 1 }, { item_name: 'سماد', batch_id: '3', expiry_date: '2027-01-31', qty: 1 }, { item_name: 'صفر', batch_id: '4', expiry_date: '2026-01-01', qty: 0 }], D);
ok(sm.title === 'تنبيه المستودعات' && sm.url === '#/warehouse/stock' && sm.tag !== 'daily-docs', 'stock message title, link and its own tag');
ok(sm.body.includes('تحت الحد الأدنى: 2 — زيت (0 من 5)، علف (4.5 من 10)'), `low items, emptiest first [${sm.body}]`);
ok(sm.body.includes('منتهية الصلاحية: 1 — دواء') && sm.body.includes('تنتهي خلال 30 يوماً: 2 — أقربها لقاح 2027/01/20'), 'expired and expiring batches counted once each');

ok(requestMessage({ id: 'a', status: 'new' }) === null && requestMessage(null) === null, 'request not pending: no message');
const r = requestMessage({ id: 'abc', status: 'pending_supervisor', request_no: 'MR-000004', plate_no: 'ب ح د 1624', fault: 'صوت في المحرك '.repeat(10) });
ok(r.title === 'طلب صيانة بانتظار اعتمادك' && r.url === '#/requests/abc' && r.body.startsWith('MR-000004 • ب ح د 1624 • ') && r.body.length < 130, `request message [${r.body}]`);
ok(testMessage().title.includes('تفعيل'), 'test message');

ok(riyadhDay(new Date('2026-10-17T21:30:00Z')) === '2026-10-18' && riyadhDay(new Date('2026-10-17T20:59:00Z')) === '2026-10-17', 'day key uses Riyadh time');
ok(sameKey('abc123', 'abc123') && !sameKey('abc123', 'abc124') && !sameKey('', '') && !sameKey('a', 'ab'), 'cron key comparison');
ok(isGone(404) && isGone(410) && !isGone(500) && !isGone(429), 'only 404/410 archive a device');
ok(isUuid('b0000000-0000-0000-0000-000000000001') && !isUuid("x' or 1=1") && !isUuid(''), 'request id must be a uuid');

console.log(`PASS ${pass} FAIL ${fail}`);
process.exit(fail ? 1 : 0);
