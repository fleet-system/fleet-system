"""Warehouse operations (0036-0040, pages/warehouse-ops.js): stock + movements, issue requests with signatures, stocktake, assets, farm page.
Usage: python3 -I ui_warehouse_ops.py OUTDIR (fleet_ui reset)"""
import sys, os, subprocess
from playwright.sync_api import sync_playwright
OUT = sys.argv[1]; os.makedirs(OUT, exist_ok=True)
BASE = 'http://localhost:8787/'
problems, passed = [], []
def ok(c, m): (passed if c else problems).append(m)
PSQL = ['psql', '-h', '/tmp', '-p', '5433', '-U', 'postgres', '-X', '-q', '-At', '-d', 'fleet_ui']
def sql(q): return subprocess.run(PSQL + ['-c', q], capture_output=True, text=True).stdout.strip()
ADMIN = "set role authenticated; set request.jwt.claim.sub='a0000000-0000-0000-0000-000000000001'; "
def asadmin(q): return sql(ADMIN + q)
def ctx(b, w=1280):
    c = b.new_context(viewport={'width': w, 'height': 900}, device_scale_factor=1, locale='ar-SA', timezone_id='Asia/Riyadh')
    g = c.new_page(); g.route('**/fonts.googleapis.com/**', lambda r: r.abort())
    g.on('pageerror', lambda e: problems.append(f'page error: {e}')); return c, g
def login(g, email='admin@test.local'):
    g.goto(BASE); g.wait_for_selector('form.login-card')
    g.fill('input[name=email]', email); g.fill('input[name=password]', 'test1234'); g.click('button[type=submit]'); g.wait_for_selector('.panels')
def modal_save(g, wait=900):
    g.click('.modal [data-save]'); g.wait_for_timeout(wait)

# seed (fake data): warehouse tied to a site and its company, two sections, one item
asadmin("select wh_warehouse_save(null,'مستودع الاختبار',(select company_id from sites where is_active order by name limit 1),(select id from sites where is_active order by name limit 1),null,null,null,null)")
asadmin("select wh_location_save(null,(select id from wh_warehouses limit 1),null,'A1','قسم أ','section',false,false,null,null)")
asadmin("select wh_location_save(null,(select id from wh_warehouses limit 1),null,'A2','قسم ب','section',false,false,null,null)")
asadmin("select wh_item_save(null,'صنف اختبار',null,null,'حبة',3,0,false,false,2,null)")

import atexit
atexit.register(lambda: print('PASS', len(passed), 'FAIL', len(problems), *['\nFAIL '+x for x in problems]))
with sync_playwright() as p:
    b = p.chromium.launch(executable_path=os.environ.get('CHROME_BIN') or None)
    c, g = ctx(b); login(g)
    # ---- stock + movement through the UI
    g.goto(BASE + '#/warehouse/stock'); g.wait_for_selector('[data-op=receipt]')
    ok(g.locator('.wh-tabs a').count() == 7, 'seven tabs on the warehouse area')
    g.click('[data-op=receipt]'); g.wait_for_selector('.modal [name=itm]')
    g.select_option('.modal [name=itm]', index=1); g.select_option('.modal [name=to]', index=1); g.fill('.modal [name=qty]', '10'); modal_save(g)
    ok(sql("select coalesce(sum(qty),0) from wh_stock") == '10.000', 'receipt of 10 reaches the balance')
    ok('صنف اختبار' in g.inner_text('main, .content, body'), 'stock page lists the item')
    g.click('[data-op=issue]'); g.wait_for_selector('.modal [name=from]')
    g.select_option('.modal [name=itm]', index=1); g.select_option('.modal [name=from]', index=1); g.fill('.modal [name=qty]', '99'); modal_save(g, 700)
    ok(sql("select coalesce(sum(qty),0) from wh_stock") == '10.000', 'over-issue refused, balance unchanged')
    ok('لا تكفي' in g.inner_text('body'), 'over-issue explained in Arabic')
    g.keyboard.press('Escape'); g.wait_for_timeout(300)
    if g.locator('.modal').count(): 
        try: g.click('.modal [data-close]'); g.wait_for_timeout(200); g.click('.modal [data-yes]')
        except Exception: pass
    g.goto(BASE + '#/warehouse/stock'); g.wait_for_selector('[data-op=receipt]')
    # ---- request flow
    g.goto(BASE + '#/warehouse/requests'); g.wait_for_selector('[data-rq=new]'); g.click('[data-rq=new]'); g.wait_for_selector('.modal [name=purpose]')
    g.select_option('.modal [name=wh]', index=1); g.fill('.modal [name=purpose]', 'إصلاح مضخة'); g.select_option('.modal [name=itm]', index=1); g.fill('.modal [name=qty]', '4'); modal_save(g, 1200)
    ok('#/warehouse/requests/' in g.url and sql("select status from wh_requests") == 'draft', 'request saved as draft and opened')
    g.click('[data-rq=submit]'); g.wait_for_timeout(900)
    ok(sql("select status from wh_requests") == 'submitted', 'submitted')
    g.click('[data-rq=approve]'); g.wait_for_timeout(900)
    ok(sql("select status from wh_requests") == 'approved', 'approved (admin)')
    asadmin("select add_signature('other','wh_issue:'||(select id from wh_requests)::text,'wh_issuer','data:image/png;base64,AAAA')")
    g.reload(); g.wait_for_selector('[data-rq=issue]'); g.click('[data-rq=issue]'); g.wait_for_selector('.modal [name=loc0]')
    g.select_option('.modal [name=loc0]', index=1); modal_save(g, 1200)
    ok(sql("select status from wh_requests") == 'issued' and sql("select coalesce(sum(qty),0) from wh_stock") == '6.000', 'issued, stock reduced to 6')
    g.click('[data-rq=receive]'); g.wait_for_timeout(700)
    ok(sql("select status from wh_requests") == 'issued', 'receipt without signature refused')
    asadmin("select add_signature('other','wh_receipt:'||(select id from wh_requests)::text,'requester','data:image/png;base64,AAAA')")
    g.reload(); g.wait_for_selector('[data-rq=receive]'); g.click('[data-rq=receive]'); g.wait_for_timeout(900)
    ok(sql("select status from wh_requests") == 'received', 'received after the signature')
    g.screenshot(path=f'{OUT}/wh-request.png', full_page=True)
    # ---- stocktake
    g.goto(BASE + '#/warehouse/counts'); g.wait_for_selector('[data-cn=new]'); g.click('[data-cn=new]'); g.wait_for_selector('.modal [name=loc]')
    g.select_option('.modal [name=loc]', index=1); modal_save(g, 1200)
    ok('#/warehouse/counts/' in g.url, 'count started and opened')
    cnt = g.locator('input[data-line]')
    if cnt.count():
        cnt.first.fill('5'); cnt.first.dispatch_event('change'); g.wait_for_timeout(700)
        g.click('[data-cn=finish]'); g.wait_for_timeout(800); g.click('[data-cn=approve]'); g.wait_for_timeout(1000)
        ok(sql("select status from wh_counts") == 'approved' and sql("select coalesce(sum(qty),0) from wh_stock") == '5.000', 'count approved and stock corrected to 5')
    else:
        ok(False, 'count has lines to count')
    ok(asadmin("select count(*) from wh_verify()").splitlines()[-1] == '0', 'ledger equals stock after the UI flow')
    # ---- assets
    g.goto(BASE + '#/warehouse/assets'); g.wait_for_selector('[data-as=new]'); g.click('[data-as=new]'); g.wait_for_selector('.modal [name=name]')
    g.fill('.modal [name=name]', 'مضخة ري'); modal_save(g, 1200)
    ok('#/warehouse/assets/' in g.url and sql("select asset_no from wh_assets") == 'AS-000001', 'asset created AS-000001')
    g.click('[data-as=handover]'); g.wait_for_selector('.modal [name=nm]'); g.fill('.modal [name=nm]', 'علي'); modal_save(g, 1200)
    ok(sql("select status||'|'||holder_name from wh_assets") == 'assigned|علي', 'asset handed over')
    g.goto(BASE + '#/warehouse/assets'); g.wait_for_selector('.panel.warn')
    ok('AS-000001' in g.inner_text('.panel.warn'), 'unsigned handover is flagged on the list')
    # ---- farm page
    g.goto(BASE + '#/farms'); g.wait_for_selector('.wh-card')
    ok(g.locator('.wh-card').count() >= 1, 'farm cards listed')
    g.click('.wh-card >> nth=0'); g.wait_for_selector('.wh-kv'); body = g.inner_text('body')
    ok('التكلفة الإجمالية' in body and 'السيارات' in body and 'المستودعات' in body and 'الأصول' in body and 'المشتريات' in body, 'farm page shows cost, vehicles, warehouses, assets, purchases')
    g.screenshot(path=f'{OUT}/wh-farm.png', full_page=True)
    # ---- viewer is read-only
    c2, v = ctx(b); login(v, 'viewer@test.local')
    v.goto(BASE + '#/warehouse/stock'); v.wait_for_selector('.wh-tabs')
    ok(v.locator('[data-op]').count() == 0, 'viewer sees no movement buttons')
    v.goto(BASE + '#/warehouse/assets'); v.wait_for_selector('.wh-tabs'); ok(v.locator('[data-as=new]').count() == 0, 'viewer cannot add assets')
    # ---- mobile
    c3, m = ctx(b, 390); login(m)
    for h in ('#/warehouse/stock', '#/warehouse/requests', '#/warehouse/assets', '#/farms'):
        m.goto(BASE + h); m.wait_for_timeout(900)
        ok(m.evaluate('document.documentElement.scrollWidth <= window.innerWidth + 2'), f'no horizontal scroll on mobile {h}')
    b.close()
