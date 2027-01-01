"""Warehouse additions (1.60, 0042): receive a purchase order into a section, undo, farm cost, item photo, low / expiring stock panel, keeper without money permission.
Usage: python3 -I ui_warehouse_po.py OUTDIR (fleet_ui reset)"""
import sys, os, subprocess
import cv2, numpy as np
from playwright.sync_api import sync_playwright
OUT = sys.argv[1]; os.makedirs(OUT, exist_ok=True)
BASE = 'http://localhost:8787/'
problems, passed = [], []
def ok(c, m): (passed if c else problems).append(m)
def sql(q):
    r = subprocess.run(['psql', '-h', '/tmp', '-p', '5433', '-U', 'postgres', '-X', '-q', '-At', '-d', 'fleet_ui', '-c', q], capture_output=True, text=True)
    if r.stderr: print('SQL', r.stderr)
    return r.stdout.strip()
def ctx(b, w=1280):
    c = b.new_context(viewport={'width': w, 'height': 900}, device_scale_factor=2, locale='ar-SA', timezone_id='Asia/Riyadh')
    g = c.new_page(); g.on('pageerror', lambda e: problems.append(f'page error: {e}')); return c, g
def login(g, email='admin@test.local', start='.panels'):
    g.wait_for_selector('form.login-card')
    g.fill('input[name=email]', email); g.fill('input[name=password]', 'test1234'); g.click('button[type=submit]'); g.wait_for_selector(start)
site, sname, comp = sql("select id||'|'||name||'|'||company_id from sites where is_active order by name limit 1").split('|')
po = sql(f"insert into purchase_orders (company, supplier_name, cost_center, total, status) values ('rawa','مؤسسة الأعلاف','{sname}',1150,'approved') returning id").split()[0]
draft = sql("insert into purchase_orders (company, supplier_name, total, status) values ('rawa','مسودة',10,'draft') returning id").split()[0]
with sync_playwright() as p:
    b = p.chromium.launch(executable_path=os.environ.get('CHROME_BIN') or None)
    c, g = ctx(b); g.goto(BASE); login(g)
    def rpc(fn, a): return g.evaluate("async ([fn,a]) => { const m = await import('/js/api.js'); return m.rpc(fn,a); }", [fn, a])
    w = rpc('wh_warehouse_save', dict(p_id=None, p_name='مستودع الاستلام', p_company_id=comp, p_site_id=site, p_address=None, p_lat=None, p_lng=None, p_notes=None))
    l = rpc('wh_location_save', dict(p_id=None, p_warehouse_id=w['id'], p_parent_id=None, p_code='A1', p_name='قسم أ', p_loc_type='section', p_structural=False, p_exclude=False, p_count_days=None, p_notes=None))
    it = rpc('wh_item_save', dict(p_id=None, p_name='علف دجاج', p_barcode=None, p_category_id=None, p_unit='كيس', p_min_qty=50, p_reorder_qty=0, p_track_batch=True, p_track_expiry=True, p_last_cost=None, p_notes=None))
    g.goto(BASE + f'#/purchase/{draft}'); g.wait_for_selector('[data-po-wa]'); ok(g.locator('[data-po-recv]').count() == 0, 'draft order has no receive button')
    g.goto(BASE + f'#/purchase/{po}'); g.wait_for_selector('[data-po-recv]'); g.click('[data-po-recv]'); g.wait_for_selector('[data-rc=add]')
    ok('مؤسسة الأعلاف' in g.inner_text('.page-head') and '1,150' in g.inner_text('.wh-cards'), 'receive page opens from the approved order with its total')
    g.click('[data-rc=add]'); g.wait_for_selector('.modal [name=qty]')
    g.select_option('.modal [name=itm]', it['id']); g.select_option('.modal [name=to]', l['id']); g.fill('.modal [name=qty]', '20'); g.fill('.modal [name=cost]', '23')
    g.click('.modal [data-save]'); g.wait_for_timeout(900)
    ok('الدفع' in g.inner_text('.modal') and sql('select count(*) from wh_movements') == '0', 'batch tracked item asks for the batch and records nothing')
    exp = sql("select to_char(current_date + 10, 'YYYY-MM-DD')")
    g.fill('.modal [name=batch]', 'B-1')
    g.evaluate("v => { const i = document.querySelector('.modal [name=expiry]'); i.value = v; i.dispatchEvent(new Event('input', {bubbles:true})); i.dispatchEvent(new Event('change', {bubbles:true})); }", exp if g.get_attribute('.modal [name=expiry]', 'type') == 'date' else exp.replace('-', '/'))
    g.click('.modal [data-save]'); g.wait_for_selector('.modal', state='detached'); g.wait_for_selector('[data-rc=undo]')
    ok(sql('select qty||mv_type||unit_cost||ref_type from wh_movements') == '20.000receipt23.00purchase_order', f"receipt recorded against the order [{sql('select * from wh_movements')[:80]}]")
    ok('460' in g.inner_text('.wh-cards') and 'علف دجاج' in g.inner_text('table.rtable'), 'received value and line shown')
    g.screenshot(path=f'{OUT}/receive.png', full_page=True)
    g.goto(BASE + '#/warehouse/receive'); g.wait_for_selector('table.rtable'); ok('1 صنف' in g.inner_text('table.rtable') and 'مسودة' not in g.inner_text('table.rtable'), 'list shows approved orders and what was received')
    g.goto(BASE + '#/warehouse/stock'); g.wait_for_selector('[data-exp]')
    ok('علف دجاج (B-1)' in g.inner_text('[data-exp]') and exp.replace('-', '/') in g.inner_text('[data-exp]') and 'تحت الحد الأدنى' in g.inner_text('body'), 'stock page shows low and expiring items')
    g.goto(BASE + f'#/farms/{site}'); g.wait_for_selector('.wh-kv'); ok('690' in g.inner_text('.wh-cards.pad') and '460' in g.inner_text('.wh-cards.pad'), 'farm page: order cost without the received part, stock value with it')
    # photo from the phone
    cv2.imwrite(f'{OUT}/p.png', np.full((300, 300, 3), (40, 160, 220), np.uint8))
    c2, m = ctx(b, 390); m.goto(BASE + '#/warehouse/go/IT-000001'); login(m, start='[data-go=photo]')
    with m.expect_file_chooser() as fc: m.click('[data-go=photo]')
    fc.value.set_files(f'{OUT}/p.png'); m.wait_for_selector('.wh-photo img[src]'); m.wait_for_function("document.querySelector('.wh-photo img').naturalWidth === 300")
    ok(sql("select entity_type||category from attachments where entity_id = '%s'" % it['id']) == 'wh_itemitem_photo', 'photo saved for the item and shown')
    ok(m.evaluate('document.documentElement.scrollWidth <= window.innerWidth + 1'), 'item page with photo fits the phone'); m.wait_for_timeout(500); m.screenshot(path=f'{OUT}/item.png')
    m.goto(BASE + '#/warehouse'); m.wait_for_selector('.wh-item img[src]'); ok(True, 'photo appears in the item list'); m.locator('.wh-item').scroll_into_view_if_needed(); m.screenshot(path=f'{OUT}/list.png')
    m.goto(BASE + f'#/warehouse/receive/{po}'); m.wait_for_selector('[data-rc=add]'); ok(m.evaluate('document.documentElement.scrollWidth <= window.innerWidth + 1'), 'receive page fits the phone'); m.screenshot(path=f'{OUT}/receive_m.png'); c2.close()
    # undo
    g.goto(BASE + f'#/warehouse/receive/{po}'); g.wait_for_selector('[data-rc=undo]'); g.click('[data-rc=undo]'); g.wait_for_selector('.modal [name=reason]'); g.fill('.modal [name=reason]', 'خطأ في الكمية'); g.click('.modal [data-save]'); g.wait_for_selector('.modal', state='detached'); g.wait_for_timeout(700)
    ok(sql('select coalesce(sum(qty),0) from wh_stock') == '0.000' and 'عُكس' in g.inner_text('table.rtable'), 'undo takes the goods out and stays in the log')
    # viewer
    c3, v = ctx(b); v.goto(BASE + '#/warehouse/receive'); login(v, 'viewer@test.local', '.empty'); ok('لأمين المستودع' in v.inner_text('.empty'), 'viewer gets a clear message')
    v.goto(BASE + '#/warehouse/go/IT-000001'); v.wait_for_selector('.wh-photo img[src]'); ok(v.locator('[data-go=photo]').count() == 0, 'viewer sees the photo but cannot change it'); c3.close()
    b.close()
print(f'PASS {len(passed)} FAIL {len(problems)}')
for x in passed: print('  ok  ', x)
for x in problems: print('FAIL', x)
sys.exit(1 if problems else 0)
