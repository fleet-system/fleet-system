"""Vehicle QR codes (1.45): label sheet, single label, QR decodes to the vehicle card link (internal id only, no plate/sensitive data),
scanning while logged out -> login -> the right card opens. Usage: python3 -I ui_qr.py OUTDIR (fleet_ui reset)"""
import sys, os, re, subprocess
import cv2, numpy as np
from playwright.sync_api import sync_playwright
OUT = sys.argv[1]; os.makedirs(OUT, exist_ok=True)
BASE = 'http://localhost:8787/'
problems, passed = [], []
def ok(c, m): (passed if c else problems).append(m)
def ctx(b, w=1280):
    c = b.new_context(viewport={'width': w, 'height': 900}, device_scale_factor=2, locale='ar-SA', timezone_id='Asia/Riyadh')
    g = c.new_page(); g.route('**/fonts.googleapis.com/**', lambda r: r.abort())
    g.on('pageerror', lambda e: problems.append(f'page error: {e}')); return c, g
def login(g):
    g.wait_for_selector('form.login-card')
    g.fill('input[name=email]', 'admin@test.local'); g.fill('input[name=password]', 'test1234'); g.click('button[type=submit]')
def sql(q): return subprocess.run(['psql', '-h', '/tmp', '-p', '5433', '-U', 'postgres', '-X', '-q', '-At', '-d', 'fleet_ui', '-c', q], capture_output=True, text=True).stdout.strip()
def decode(png):
    img = cv2.imdecode(np.frombuffer(png, np.uint8), cv2.IMREAD_COLOR)
    return cv2.QRCodeDetector().detectAndDecode(img)[0]

sql("""insert into personal_custody (source_row, seq_no, entry_date, holder, project, plate_text, vehicle_id, description, movement_type, amount, doc_no) values
 (2,1,'2026-12-02','حامل أ','مشروع 1','أ ب ج 1234','b0000000-0000-0000-0000-000000000001','زيت وهمي','صرف',120.5,'F-1'),
 (3,2,'2026-12-03','حامل ب','مشروع 2','د هـ و 5678','b0000000-0000-0000-0000-000000000002','قطع وهمية','صرف',79.5,'F-2')""")
# 1.51: فاتورة موجودة في maintenance القديم وفي cost_lines (نفس الرقم) تُحسب مرة واحدة، والقديمة غير الموجودة تُضاف
sql("""insert into maintenance (vehicle_id, maint_date, maint_type, invoice_no, parts_cost) values
 ('b0000000-0000-0000-0000-000000000001','2026-12-01','إصلاح','DUP-1',95), ('b0000000-0000-0000-0000-000000000001','2026-12-02','إصلاح','OLD-2',40)""")
sql("""insert into cost_lines (category, source_sheet, source_row, vehicle_id, invoice_no, amount, line_date) values
 ('maintenance','الصيانة',900,'b0000000-0000-0000-0000-000000000001','DUP-1',95,'2026-12-01')""")
with sync_playwright() as p:
    b = p.chromium.launch(executable_path=os.environ.get('CHROME_BIN') or None)
    c, g = ctx(b); g.goto(BASE); login(g); g.wait_for_selector('.panels')
    g.goto(BASE + '#/vehicles'); g.wait_for_selector('a[href="#/qr"]')
    ok(g.locator('a[href="#/qr"]').count() == 1, 'vehicles list has «ملصقات الباركود»')
    g.click('a[href="#/qr"]'); g.wait_for_selector('.qr-label')
    n = g.locator('.qr-label').count()
    ok(n >= 3, f'sheet shows a label per vehicle ({n})')
    ids = g.eval_on_selector_all('.qr-label', 'els => els.map(e => e.dataset.qrId)')
    ok(len(set(ids)) == n, 'one unique id per label')
    # each QR decodes to its own card link, nothing else
    bad = 0
    for i in range(n):
        d = decode(g.locator('.qr-label img').nth(i).screenshot())
        if d != f'{BASE}car.html?v={ids[i]}': bad += 1; problems.append(f'QR {i} decoded as {d!r}')
    ok(bad == 0, 'every QR decodes to car.html?v=<its own id>')
    ok('1234' not in decode(g.locator('.qr-label img').first.screenshot()), 'QR holds no plate number')
    ok('أ ب ج 1234' in g.inner_text('.qr-label'), 'label shows the plate and code in text')
    g.screenshot(path=f'{OUT}/qr-sheet.png', full_page=True)
    # the standalone car page shows its own custody invoices only (linked directly by vehicle id)
    g.goto(BASE + 'car.html?v=b0000000-0000-0000-0000-000000000001'); g.wait_for_selector('.car-sec')
    t = g.inner_text('.car-wrap')
    ok(g.locator('.sidebar, .topbar, .tabbar').count() == 0, 'car page is standalone (no system menus)')
    tot = g.inner_text('.car-sum')
    ok('430.5' in tot.replace(',', '').replace('٫', '.') or '430.50' in tot.replace(',', ''), f'car total counts each invoice once = 430.5 ({tot!r})')
    ok('F-1' in t and 'زيت وهمي' in t and 'F-2' not in t, 'car page lists its own custody invoice (F-1) and not another car\'s (F-2)')
    # card button -> single label
    g.goto(BASE + f'#/vehicles/{ids[0]}'); g.wait_for_selector('[data-qr-link]'); g.click('[data-qr-link]'); g.wait_for_selector('.qr-label')
    ok(g.locator('.qr-label').count() == 1 and g.get_attribute('.qr-label', 'data-qr-id') == ids[0], 'card button opens a single label for that vehicle')
    url = decode(g.locator('.qr-label img').screenshot()); c.close()
    # scan while logged out -> login -> the card of that vehicle
    c, m = ctx(b, 390); m.goto(url); m.wait_for_selector('.car-login'); m.fill('input[name=email]', 'admin@test.local'); m.fill('input[name=password]', 'test1234'); m.click('button[type=submit]'); m.wait_for_selector('.car-top')
    ok(f'v={ids[0]}' in m.url and 'VEH-0001' in m.inner_text('.car-top') and 'أ ب ج 1234' in m.inner_text('.car-top'), 'scan -> login -> opens the right standalone car page (VEH-0001)')
    ok(m.evaluate('document.documentElement.scrollWidth <= window.innerWidth + 1'), 'no horizontal scroll on mobile')
    m.screenshot(path=f'{OUT}/qr-scan-mobile.png', full_page=True); c.close()
    c, m = ctx(b, 390); m.goto(BASE + '#/qr'); login(m); m.wait_for_selector('.qr-label')
    ok(m.evaluate('document.documentElement.scrollWidth <= window.innerWidth + 1'), 'sheet fits mobile width'); c.close(); b.close()
print(f'PASS {len(passed)}')
for x in passed: print('  ok  ', x)
print(f'FAIL {len(problems)}')
for x in problems: print('  FAIL', x)
