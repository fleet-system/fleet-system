"""Warehouses phase 1 (0033 + pages/warehouse.js): create warehouse (company+site), sections/shelves with barcodes, items, labels,
archive, viewer is read-only, mobile has no horizontal scroll. Usage: python3 -I ui_warehouse.py OUTDIR (fleet_ui reset)"""
import sys, os, subprocess
from playwright.sync_api import sync_playwright
OUT = sys.argv[1]; os.makedirs(OUT, exist_ok=True)
BASE = 'http://localhost:8787/'
problems, passed = [], []
def ok(c, m): (passed if c else problems).append(m)
PSQL = ['psql', '-h', '/tmp', '-p', '5433', '-U', 'postgres', '-X', '-q', '-At', '-d', 'fleet_ui']
def sql(q): return subprocess.run(PSQL + ['-c', q], capture_output=True, text=True).stdout.strip()
def ctx(b, w=1280):
    c = b.new_context(viewport={'width': w, 'height': 900}, device_scale_factor=2, locale='ar-SA', timezone_id='Asia/Riyadh')
    g = c.new_page(); g.route('**/fonts.googleapis.com/**', lambda r: r.abort())
    g.on('pageerror', lambda e: problems.append(f'page error: {e}')); return c, g
def login(g, email='admin@test.local'):
    g.goto(BASE); g.wait_for_selector('form.login-card')
    g.fill('input[name=email]', email); g.fill('input[name=password]', 'test1234'); g.click('button[type=submit]'); g.wait_for_selector('.panels')

with sync_playwright() as p:
    b = p.chromium.launch(executable_path=os.environ.get('CHROME_BIN') or None)
    c, g = ctx(b); login(g)
    ok(g.locator('.sidebar [data-nav=warehouse]').count() == 1, 'sidebar has the warehouses entry')
    g.goto(BASE + '#/warehouse'); g.wait_for_selector('[data-wh=wh-new]')
    g.click('[data-wh=wh-new]'); g.wait_for_selector('.modal [name=name]')
    g.fill('.modal [name=name]', 'مستودع اختبار')
    g.select_option('.modal [name=company_id]', index=1)
    g.select_option('.modal [name=site_id]', index=1)
    g.click('.modal [data-save]'); g.wait_for_timeout(1200)
    ok(sql("select count(*) from wh_warehouses") == '1' or 'SITE' in g.inner_text('.modal') , 'warehouse saved or site/company mismatch explained')
    if sql("select count(*) from wh_warehouses") != '1':
        # the first site may belong to another company: pick the company that owns the site
        g.select_option('.modal [name=company_id]', value=sql("select company_id from sites where is_active limit 1"))
        g.select_option('.modal [name=site_id]', value=sql("select id from sites where is_active limit 1"))
        g.click('.modal [data-save]'); g.wait_for_timeout(1200)
    ok(sql("select code||'|'||name from wh_warehouses") == 'WH-001|مستودع اختبار', 'warehouse WH-001 saved with company and site')
    ok('#/warehouse/' in g.url, 'opened the warehouse page after create')
    g.wait_for_selector('[data-wh=loc-new]')
    g.click('[data-wh=loc-new]'); g.wait_for_selector('.modal [name=code]')
    g.fill('.modal [name=name]', 'قسم الأعلاف'); g.fill('.modal [name=code]', 'a1'); g.click('.modal [data-save]'); g.wait_for_selector('tr[data-loc]')
    g.click('[data-wh=loc-new]'); g.wait_for_selector('.modal [name=code]')
    g.fill('.modal [name=name]', 'رف 1'); g.fill('.modal [name=code]', 'A1-S1')
    g.select_option('.modal [name=parent_id]', index=1); g.select_option('.modal [name=loc_type]', 'shelf'); g.click('.modal [data-save]'); g.wait_for_timeout(1000)
    ok(sql("select string_agg(barcode, ',' order by code) from wh_locations") == 'WH-001-A1,WH-001-A1-S1', 'two location barcodes built from the warehouse code')
    ok(sql("select parent_id is not null from wh_locations where code='A1-S1'") == 't', 'shelf is under the section')
    ok(g.locator('tr[data-loc]').count() == 2 and g.locator('.wh-label img').count() == 2, 'tree shows 2 rows and 2 QR labels')
    g.screenshot(path=f'{OUT}/wh-detail.png', full_page=True)
    # duplicate code shows a clear Arabic message
    g.click('[data-wh=loc-new]'); g.wait_for_selector('.modal [name=code]')
    g.fill('.modal [name=name]', 'مكرر'); g.fill('.modal [name=code]', 'A1'); g.click('.modal [data-save]'); g.wait_for_timeout(800)
    ok('مستخدم' in g.inner_text('.modal .form-error') or 'مستخدم' in g.inner_text('body'), 'duplicate code explained in Arabic')
    g.click('.modal [data-close]'); g.wait_for_selector('.modal [data-yes]'); g.click('.modal [data-yes]'); g.wait_for_timeout(500)
    ok(g.locator('.modal').count() == 0, 'form closed after discarding')
    # archive a shelf with reason
    g.click('[data-wh=loc-arch][data-id="' + sql("select id from wh_locations where code='A1-S1'") + '"]'); g.wait_for_selector('.modal [name=reason]')
    g.fill('.modal [name=reason]', 'اختبار'); g.click('.modal [data-save]'); g.wait_for_timeout(1000)
    ok(sql("select is_active::text||'|'||archive_reason from wh_locations where code='A1-S1'") == 'false|اختبار', 'shelf archived with reason, row kept')
    # items
    g.goto(BASE + '#/warehouse'); g.wait_for_selector('[data-wh=item-new]')
    g.click('[data-wh=item-new]'); g.wait_for_selector('.modal [name=name]')
    g.fill('.modal [name=name]', 'علف دجاج'); g.fill('.modal [name=min_qty]', '10'); g.click('.modal [data-save]'); g.wait_for_selector('tr[data-item]')
    ok(sql("select barcode||'|'||item_no||'|'||min_qty from wh_items") == 'IT-000001|IT-000001|10.000', 'item saved with automatic barcode')
    g.fill('[data-wh-filters] [name=q]', 'غير موجود'); g.wait_for_timeout(300)
    ok(g.locator('tr[data-item]').count() == 0, 'search filters items')
    g.fill('[data-wh-filters] [name=q]', 'علف'); g.wait_for_timeout(300)
    ok(g.locator('tr[data-item]').count() == 1, 'search finds the item')
    g.goto(BASE + '#/warehouse/labels'); g.wait_for_selector('.wh-label')
    ok(g.locator('.wh-label img').count() == 1, 'item labels page shows a QR')
    g.screenshot(path=f'{OUT}/wh-labels.png'); c.close()
    # viewer: read only
    c, v = ctx(b); login(v, 'viewer@test.local'); v.goto(BASE + '#/warehouse'); v.wait_for_selector('.wh-card, .panel')
    ok(v.locator('[data-wh=wh-new]').count() == 0 and v.locator('[data-wh=item-new]').count() == 0, 'viewer sees no add buttons')
    ok(v.locator('.wh-card').count() == 1, 'viewer can read the warehouse'); c.close()
    # mobile
    c, m = ctx(b, 390); login(m); m.goto(BASE + '#/warehouse'); m.wait_for_selector('.wh-card')
    ok(m.evaluate('document.documentElement.scrollWidth <= window.innerWidth + 1'), 'no horizontal scroll on mobile (list)')
    m.goto(BASE + '#/warehouse/' + sql("select id from wh_warehouses")); m.wait_for_selector('tr[data-loc]')
    ok(m.evaluate('document.documentElement.scrollWidth <= window.innerWidth + 1'), 'no horizontal scroll on mobile (detail)')
    m.screenshot(path=f'{OUT}/wh-mobile.png', full_page=True); c.close(); b.close()
print(f'PASS {len(passed)}')
for x in passed: print('  ok  ', x)
print(f'FAIL {len(problems)}')
for x in problems: print('  FAIL', x)
