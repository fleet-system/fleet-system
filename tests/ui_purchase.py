"""Purchase orders (0030 + pages/purchase.js): create from the form, totals, signatures (unified), approval needs the approver
signature, paid needs invoices permission, permissions, print. Usage: python3 -I ui_purchase.py OUTDIR (fleet_ui reset)"""
import sys, os, subprocess
from playwright.sync_api import sync_playwright
OUT = sys.argv[1]; os.makedirs(OUT, exist_ok=True)
BASE = 'http://localhost:8787/'
problems, passed = [], []
def ok(c, m): (passed if c else problems).append(m)
PSQL = ['psql', '-h', '/tmp', '-p', '5433', '-U', 'postgres', '-X', '-q', '-At', '-d', 'fleet_ui']
def sql(q): return subprocess.run(PSQL + ['-c', q], capture_output=True, text=True).stdout.strip()
def sqle(q): return subprocess.run(PSQL + ['-c', q], capture_output=True, text=True).stderr
ADMIN, VIEWER = 'a0000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000002'
def ctx(b, w=1280):
    c = b.new_context(viewport={'width': w, 'height': 900}, device_scale_factor=2, locale='ar-SA', timezone_id='Asia/Riyadh')
    g = c.new_page(); g.route('**/fonts.googleapis.com/**', lambda r: r.abort())
    g.on('pageerror', lambda e: problems.append(f'page error: {e}')); return c, g
def login(g, email='admin@test.local'):
    g.goto(BASE); g.wait_for_selector('form.login-card')
    g.fill('input[name=email]', email); g.fill('input[name=password]', 'test1234'); g.click('button[type=submit]'); g.wait_for_selector('.panels')
def draw(g):
    bx = g.locator('.sg-modal canvas').bounding_box(); g.mouse.move(bx['x'] + 40, bx['y'] + 120); g.mouse.down(); g.mouse.move(bx['x'] + 160, bx['y'] + 60, steps=5); g.mouse.move(bx['x'] + 250, bx['y'] + 150, steps=5); g.mouse.up()
def sign(g, role):
    g.click(f'[data-sign-role={role}]'); g.wait_for_selector('.sg-modal canvas'); draw(g); g.click('.sg-modal [data-ok]'); g.wait_for_selector(f'.sg-slot[data-role={role}] img')

with sync_playwright() as p:
    b = p.chromium.launch(executable_path=os.environ.get('CHROME_BIN') or None)
    c, g = ctx(b); login(g)
    ok(g.locator('.sidebar [data-nav=purchase]').count() == 1, 'sidebar has «أوامر الشراء»')
    g.goto(BASE + '#/purchase'); g.wait_for_selector('[data-po-new]')
    g.click('[data-po-new]'); g.wait_for_selector('.modal [name=lines_text]')
    g.fill('.modal [name=supplier_name]', 'مورد تجريبي'); g.fill('.modal [name=supplier_vat]', '300000000000003')
    g.fill('.modal [name=lines_text]', '3970 | 2026/11/07 | السيارة 6632 | 170\n3983 | 2026/11/10 | السيارة 6423 | 150')
    g.click('.modal [data-save]'); g.wait_for_selector('.po-sheet')
    ok(sql("select po_no||'|'||total||'|'||status||'|'||subtotal||'|'||vat_total from purchase_orders") == 'PO-000001|320.00|draft|278.26|41.74', 'order saved: PO-000001, total 320, VAT 15% split, draft')
    ok('320.00' in g.inner_text('.po-total') and g.locator('.po-lines tbody tr').count() == 3, 'sheet shows two invoice lines and the total row')
    # approval blocked without the approver signature
    g.click('[data-po=approved]'); g.wait_for_selector('.modal [data-yes]'); g.click('.modal [data-yes]'); g.wait_for_timeout(800)
    ok(sql("select status from purchase_orders") == 'draft', 'approval refused without the approver signature')
    sign(g, 'supervisor'); sign(g, 'po_approver')
    ok(sql("select string_agg(role, ',' order by role) from document_signatures where entity_type='purchase_order'") == 'po_approver,supervisor', 'both signatures saved')
    g.click('[data-po=approved]'); g.wait_for_selector('.modal [data-yes]'); g.click('.modal [data-yes]'); g.wait_for_timeout(1000)
    ok(sql("select status from purchase_orders") == 'approved', 'approved after signing')
    ok(g.locator('[data-sign-role]').count() == 0 and g.locator('.sg-pad.filled img').count() == 2, 'signatures shown, no add buttons left')
    g.click('[data-po=paid]'); g.wait_for_selector('.modal [data-yes]'); g.click('.modal [data-yes]'); g.wait_for_timeout(1000)
    ok(sql("select status from purchase_orders") == 'paid', 'paid')
    href = g.get_attribute('[data-po-wa]', 'href') or ''
    ok(href.startswith('https://wa.me/?text=') and 'PO-000001' in href and '320.00' in href and 'SAR' in href, 'WhatsApp link has order no, amount SAR')
    ok(g.locator('.po-qr img').count() == 1 and 'sg-' not in href and 'IBAN' not in href, 'QR present, no bank data in message')
    g.screenshot(path=f'{OUT}/po-desktop.png', full_page=True); c.close()
    # permissions (server)
    r = sqle(f"set request.jwt.claim.sub='{VIEWER}'; select po_create('rawa', current_date, 'x', null, null, null, '[{{\"inv\":\"1\",\"net\":1,\"vat\":0.15,\"total\":1.15}}]'::jsonb)")
    ok('PERMISSION_DENIED' in r, 'viewer cannot create an order (server)')
    sql(f"insert into user_permissions(user_id, permission) values ('{VIEWER}','approve_maintenance') on conflict do nothing")
    r = sqle(f"set request.jwt.claim.sub='{VIEWER}'; select po_create('rawa', current_date, 'x', null, null, null, '[{{\"inv\":\"1\",\"net\":1,\"vat\":0.15,\"total\":9}}]'::jsonb)")
    ok('LINE_TOTAL_MISMATCH' in r, 'inconsistent invoice totals are refused')
    pid = sql(f"set request.jwt.claim.sub='{VIEWER}'; select id from po_create('rawa', current_date, 'مورد2', null, null, null, '[{{\"inv\":\"1\",\"net\":1,\"vat\":0.15,\"total\":1.15}}]'::jsonb)").split()[0]
    ok('PO_NEEDS_SIGNATURE' in sqle(f"set request.jwt.claim.sub='{VIEWER}'; select po_set_status('{pid}','approved')"), 'approve_maintenance user still needs the signature')
    ok('PERMISSION_DENIED' in sqle(f"set request.jwt.claim.sub='{VIEWER}'; select po_set_status('{pid}','paid')"), 'paid needs the invoices permission')
    # mobile page
    c, m = ctx(b, 390); login(m); m.goto(BASE + f'#/purchase/{pid}'); m.wait_for_selector('.po-sheet')
    ok(m.evaluate('document.documentElement.scrollWidth <= window.innerWidth + 1'), 'no horizontal scroll on mobile')
    m.screenshot(path=f'{OUT}/po-mobile.png', full_page=True); c.close(); b.close()
print(f'PASS {len(passed)}')
for x in passed: print('  ok  ', x)
print(f'FAIL {len(problems)}')
for x in problems: print('  FAIL', x)
