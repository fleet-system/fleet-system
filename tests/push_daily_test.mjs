// Runs the real supabase/functions/push/index.ts (types stripped, web-push and the network stubbed): the daily job sends two independent messages.
import { readFileSync, writeFileSync, mkdtempSync, copyFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { pathToFileURL } from 'node:url';
import { riyadhDay } from '../supabase/functions/push/logic.js';
let pass = 0, fail = 0; const ok = (c, m) => { if (c) { pass++; console.log('ok  ', m); } else { fail++; console.log('FAIL', m); } };
const d = mkdtempSync('/tmp/push-'), src = new URL('../supabase/functions/push/', import.meta.url);
copyFileSync(new URL('logic.js', src), d + '/logic.js'); writeFileSync(d + '/package.json', '{"type":"module"}');
writeFileSync(d + '/wp.js', 'export default { setVapidDetails() {}, generateVAPIDKeys: () => ({ publicKey: "p", privateKey: "k" }), sendNotification: async (s, m) => { globalThis.SENT.push([s.endpoint, JSON.parse(m)]); } };');
writeFileSync(d + '/index.js', stripTypeScriptTypes(readFileSync(new URL('index.ts', src), 'utf8')).replace(/'npm:web-push@[^']+'/, "'./wp.js'"));
let handler; globalThis.SENT = []; const day = riyadhDay();
globalThis.Deno = { env: { get: (k) => (k === 'SUPABASE_URL' ? 'http://x' : 'key') }, serve: (h) => { handler = h; } };
const LOG = []; let stockDown = false, docs = [], perms = [];
const tables = { push_private: () => [{ vapid_public: 'p', vapid_private: 'k', cron_key: 'secret' }], v_document_status: () => docs,
  v_wh_item_totals: () => { if (stockDown) throw 0; return [{ name: 'علف', min_qty: 5, available_qty: 1 }]; }, v_wh_balance: () => [] };
globalThis.fetch = async (u, o) => {
  const p = new URL(u), t = p.pathname.replace('/rest/v1/', ''), R = (b, s = 200) => new Response(b === null ? '' : JSON.stringify(b), { status: s });
  if (t === 'push_log' && o.method === 'POST') { LOG.push(JSON.parse(o.body)); return R(null); }
  if (t === 'push_log') return R(LOG.filter((x) => 'eq.' + x.kind === p.searchParams.get('kind') && 'eq.' + x.ref === p.searchParams.get('ref')));
  if (t === 'rpc/push_targets') { const q = JSON.parse(o.body).p_perm; perms.push(q); return R([{ id: '1', endpoint: 'dev-' + q, fail_count: 0 }]); }
  if (o.method === 'PATCH') return R(null);
  try { return R(tables[t]()); } catch (_) { return R({ message: 'down' }, 500); }
};
await import(pathToFileURL(d + '/index.js'));
const run = async (k = 'secret') => { const r = await handler(new Request('http://x', { method: 'POST', headers: { 'x-cron-key': k }, body: '{"action":"daily"}' })); return [r.status, await r.json()]; };
ok((await run('bad'))[0] === 403 && !SENT.length, 'wrong cron key refused');
let r = await run();
ok(r[0] === 200 && r[1].skipped === 'nothing' && r[1].stock.sent === 1 && SENT.length === 1 && SENT[0][0] === 'dev-edit' && SENT[0][1].tag === 'daily-stock', 'no document alert: the stock alert is still sent, to warehouse keepers');
r = await run(); ok(SENT.length === 1 && r[1].stock.skipped === 'already_sent', 'second run the same day sends nothing');
LOG.length = 0; SENT.length = 0; perms = []; stockDown = true; docs = [{ doc_type: 'insurance', status: 'expired', days_left: -1, subject_label: 'x' }];
r = await run(); ok(r[0] === 200 && r[1].sent === 1 && SENT.length === 1 && SENT[0][1].tag === 'daily-docs' && SENT[0][0] === 'dev-view', 'warehouse data unavailable: the documents alert is not affected');
ok(LOG.length === 1 && LOG[0].kind === 'daily' && LOG[0].ref === day, 'failed stock alert is not logged as sent');
stockDown = false; r = await run(); ok(r[1].stock.sent === 1 && r[1].skipped === 'already_sent', 'and is retried on the next run');
console.log(`PASS ${pass} FAIL ${fail}`); process.exit(fail ? 1 : 0);
