"""Warehouse barcode scanning and Excel item import (1.59): label QR opens the item, live camera scan (fake camera) through ZXing, supplier EAN-13 from a photo,
unknown code adds an item, scan inside the movement form, denied camera fallback, Excel import preview/save/no duplicates. Usage: python3 -I ui_warehouse_scan.py OUTDIR (fleet_ui reset)"""
import sys, os, subprocess, zipfile
import cv2, numpy as np
from playwright.sync_api import sync_playwright
OUT = sys.argv[1]; os.makedirs(OUT, exist_ok=True)
BASE = 'http://localhost:8787/'
problems, passed = [], []
def ok(c, m): (passed if c else problems).append(m)
PSQL = ['psql', '-h', '/tmp', '-p', '5433', '-U', 'postgres', '-X', '-q', '-At', '-d', 'fleet_ui']
def sql(q):
    r = subprocess.run(PSQL + ['-c', q], capture_output=True, text=True)
    if r.stderr: print('SQL', r.stderr)
    return r.stdout.strip()
def ctx(b, w=1280, **k):
    c = b.new_context(viewport={'width': w, 'height': 900}, device_scale_factor=2, locale='ar-SA', timezone_id='Asia/Riyadh', accept_downloads=True, **k)
    g = c.new_page(); g.on('pageerror', lambda e: problems.append(f'page error: {e}')); return c, g
def login(g, email='admin@test.local', start='.panels'):
    g.wait_for_selector('form.login-card')
    g.fill('input[name=email]', email); g.fill('input[name=password]', 'test1234'); g.click('button[type=submit]'); g.wait_for_selector(start)
def ean13(code):
    L = ['0001101','0011001','0010011','0111101','0100011','0110001','0101111','0111011','0110111','0001011']
    G = [''.join('1' if x == '0' else '0' for x in a)[::-1] for a in L]; R = [''.join('1' if x == '0' else '0' for x in a) for a in L]
    P = ['LLLLLL','LLGLGG','LLGGLG','LLGGGL','LGLLGG','LGGLLG','LGGGLL','LGLGLG','LGLGGL','LGGLGL'][int(code[0])]
    bits = '101' + ''.join((L if P[i] == 'L' else G)[int(code[i + 1])] for i in range(6)) + '01010' + ''.join(R[int(x)] for x in code[7:]) + '101'
    row = np.repeat(np.array([0 if x == '1' else 255 for x in '0' * 12 + bits + '0' * 12], np.uint8), 5); return np.tile(row, (260, 1))
def y4m(img, path):
    f = np.full((480, 640), 200, np.uint8); h, w = img.shape; k = min(400 / h, 560 / w); im = cv2.resize(img, (int(w * k), int(h * k)), interpolation=cv2.INTER_AREA)
    f[(480 - im.shape[0]) // 2:][:im.shape[0], (640 - im.shape[1]) // 2:][:, :im.shape[1]] = im
    with open(path, 'wb') as o:
        o.write(b'YUV4MPEG2 W640 H480 F10:1 Ip A1:1 C420jpeg\n')
        for _ in range(10): o.write(b'FRAME\n' + f.tobytes() + bytes([128]) * (640 * 480 // 2))

sql("""select set_config('request.jwt.claims', json_build_object('sub',(select user_id from profiles where is_admin limit 1))::text, false)""")
ADMIN = sql("select user_id from profiles where is_admin and is_active limit 1") or sql("select user_id from profiles limit 1")
with sync_playwright() as p:
    exe = os.environ.get('CHROME_BIN') or None
    b = p.chromium.launch(executable_path=exe)
    c, g = ctx(b); g.goto(BASE); login(g)
    def rpc(fn, a): return g.evaluate("async ([fn,a]) => { const m = await import('/js/api.js'); return m.rpc(fn,a); }", [fn, a])
    w = rpc('wh_warehouse_save', dict(p_id=None, p_name='مستودع المسح', p_company_id=sql("select company_id from sites where is_active limit 1"), p_site_id=sql("select id from sites where is_active limit 1"), p_address=None, p_lat=None, p_lng=None, p_notes=None))
    l = rpc('wh_location_save', dict(p_id=None, p_warehouse_id=w['id'], p_parent_id=None, p_code='A1', p_name='قسم أ', p_loc_type='section', p_structural=False, p_exclude=False, p_count_days=None, p_notes=None))
    it = rpc('wh_item_save', dict(p_id=None, p_name='علف دجاج', p_barcode=None, p_category_id=None, p_unit='كيس', p_min_qty=5, p_reorder_qty=0, p_track_batch=False, p_track_expiry=False, p_last_cost=None, p_notes=None))
    # the printed label: decodes to a link that opens the item after login
    g.goto(BASE + '#/warehouse/labels'); g.wait_for_selector('.wh-label img')
    src = g.get_attribute('.wh-label img', 'src'); import base64
    gif = f'{OUT}/label.gif'; open(gif, 'wb').write(base64.b64decode(src.split(',')[1]))
    g2 = g.evaluate("""async (src) => { const i = new Image(); await new Promise(r => { i.onload = r; i.src = src; }); const c = document.createElement('canvas'); c.width = i.width + 60; c.height = i.height + 60; const x = c.getContext('2d'); x.fillStyle = '#fff'; x.fillRect(0,0,c.width,c.height); x.drawImage(i, 30, 30); return c.toDataURL('image/png'); }""", src)
    qr = cv2.imdecode(np.frombuffer(base64.b64decode(g2.split(',')[1]), np.uint8), 0)
    link = cv2.QRCodeDetector().detectAndDecode(cv2.resize(qr, None, fx=2, fy=2, interpolation=cv2.INTER_NEAREST))[0]
    ok(link == BASE + '#/warehouse/go/IT-000001', f'item label is a link to the item [{link}]')
    c2, h = ctx(b, 390); h.goto(link); login(h, 'viewer@test.local', '[data-go=scan]')
    ok('علف دجاج' in h.inner_text('h1') and h.locator('[data-go=receipt]').count() == 0, 'phone camera link opens the item after login, viewer has no actions')
    ok(h.evaluate('document.documentElement.scrollWidth <= window.innerWidth + 1'), 'item page fits the phone'); c2.close()
    # movement from the item page
    g.goto(link); g.wait_for_selector('[data-go=receipt]'); g.click('[data-go=receipt]'); g.wait_for_selector('.modal [name=qty]')
    ok(g.input_value('.modal [name=itm]') == it['id'], 'receipt form opens with the scanned item')
    g.click('[data-scan-for=to]'); g.wait_for_selector('.wh-scan [name=code]')
    g.wait_for_timeout(600); ok('الرقم' in g.inner_text('.wh-scan [data-st]'), 'no camera: message points to the photo and manual entry')
    g.fill('.wh-scan [name=code]', BASE + '#/warehouse/go/WH-001-A1'); g.press('.wh-scan [name=code]', 'Enter'); g.wait_for_timeout(300)
    ok(g.locator('.wh-scan').count() == 0 and g.input_value('.modal [name=to]') == l['id'], 'scanned section fills the form')
    g.fill('.modal [name=qty]', '12'); g.click('.modal [data-save]'); g.wait_for_selector('.modal', state='detached'); g.wait_for_timeout(700)
    ok(sql("select qty from wh_stock") == '12.000' and '12' in g.inner_text('.page-head'), 'receipt recorded and shown')
    g.goto(BASE + '#/warehouse/go/wh-001-a1'); g.wait_for_selector('[data-go=issue]')
    ok('علف دجاج' in g.inner_text('main, #page, body'), 'section page lists its stock')
    g.click('[data-go=issue]'); g.wait_for_selector('.modal [name=qty]')
    ok(g.input_value('.modal [name=from]') == l['id'] and g.input_value('.modal [name=itm]') == it['id'], 'issue form opens with section and its only item'); g.click('.modal [data-close]'); g.wait_for_timeout(300)
    if g.locator('.modal [data-yes]').count(): g.click('.modal [data-yes]')
    # supplier EAN-13 photo, unknown -> add item
    png = f'{OUT}/ean.png'; cv2.imwrite(png, ean13('6281234567895'))
    g.goto(BASE + '#/warehouse/go'); g.wait_for_selector('[data-go=scan]'); g.click('[data-go=scan]'); g.wait_for_selector('.wh-scan')
    g.set_input_files('.wh-scan [data-img]', png); g.wait_for_selector('[data-go=new]')
    ok('6281234567895' in g.url, 'EAN-13 photo decoded'); g.click('[data-go=new]'); g.wait_for_selector('.modal [name=name]')
    ok(g.input_value('.modal [name=barcode]') == '6281234567895', 'new item form is prefilled with the barcode')
    g.fill('.modal [name=name]', 'لقاح'); g.click('.modal [data-save]'); g.wait_for_selector('[data-go=receipt]')
    ok(sql("select barcode from wh_items where name='لقاح'") == '6281234567895', 'item added from the scan')
    # Excel import
    g.goto(BASE + '#/warehouse/import'); g.wait_for_selector('[data-im=tpl]')
    with g.expect_download() as d: g.click('[data-im=tpl]')
    tpl = f'{OUT}/template.xlsx'; d.value.save_as(tpl)
    ok('WH-001-A1' in zipfile.ZipFile(tpl).read('xl/sharedStrings.xml').decode(), 'template lists the sections')
    import json
    rows = [dict(name='سماد', category='زراعي', unit='كيس', min_qty=4, last_cost=25, loc='WH-001-A1', qty=10), dict(name='دواء', track_batch='نعم', track_expiry='نعم', loc='WH-001-A1', qty=3, batch='L7', expiry='2027-06-30'),
            dict(name='علف دجاج', loc='WH-001-A1', qty=2), dict(name='خطأ', loc='WH-404', qty=1), dict(name='بدون كمية', barcode='0012345')]
    arr = g.evaluate("""async (rows) => { const X = await import('/js/xlsx.js'), W = await import('/js/wh-import.js'); const bl = X.writeXlsx([{ name: 'الأصناف', columns: W.COLS.map(([k, header, type]) => ({ header, type, value: (r) => r[k] })), rows }]); return [...new Uint8Array(await bl.arrayBuffer())]; }""", rows)
    xf = f'{OUT}/items.xlsx'; open(xf, 'wb').write(bytes(arr))
    g.set_input_files('[data-im-file]', xf); g.wait_for_selector('.wh-imp')
    ok(g.locator('tr[data-s=new]').count() == 3 and g.locator('tr[data-s=exists]').count() == 1 and g.locator('tr[data-s=error]').count() == 1, 'preview: 3 new, 1 existing, 1 error')
    ok(sql("select count(*) from wh_items") == '2', 'preview saves nothing'); g.screenshot(path=f'{OUT}/import.png', full_page=True)
    g.click('[data-im=save]'); g.wait_for_selector('[data-im-done]', timeout=20000)
    ok(sql("select count(*) from wh_items") == '5' and sql("select barcode from wh_items where name='بدون كمية'") == '0012345', 'valid rows saved, leading zeros kept, error row left out')
    ok(sql("select string_agg(i.name||':'||s.qty, ',' order by i.name) from wh_stock s join wh_items i on i.id=s.item_id") == 'دواء:3.000,سماد:10.000,علف دجاج:14.000', 'opening quantities posted through the ledger')
    ok(sql("select b.expiry_date from wh_batches b where batch_code='L7'") == '2027-06-30' and sql("select count(*) from wh_categories where name='زراعي'") == '1', 'batch expiry and new category')
    n = sql("select count(*) from wh_movements"); g.reload(); g.wait_for_selector('[data-im=tpl]'); g.set_input_files('[data-im-file]', xf); g.wait_for_selector('.wh-imp')
    ok(g.locator('[data-im=save]').is_disabled() and n == sql("select count(*) from wh_movements"), 'same file again: nothing to save')
    c.close()
    c, v = ctx(b); v.goto(BASE); login(v, 'viewer@test.local'); v.goto(BASE + '#/warehouse/import'); v.wait_for_timeout(1200)
    ok(v.locator('[data-im-file]').count() == 0, 'viewer cannot import'); c.close(); b.close()
    # live camera (fake device): new link label, then an old plain-text label style via EAN
    for name, img, want in (('qr', qr, 'IT-000001'), ('ean', ean13('6281234567895'), '6281234567895')):
        f = f'{OUT}/{name}.y4m'; y4m(img, f)
        b = p.chromium.launch(executable_path=exe, args=['--use-fake-device-for-media-stream', '--use-fake-ui-for-media-stream', f'--use-file-for-fake-video-capture={f}'])
        c, m = ctx(b, 390, permissions=['camera']); m.goto(BASE); login(m); m.goto(BASE + '#/warehouse/go'); m.wait_for_selector('[data-go=scan]')
        ok(not m.evaluate('!!window.ZXing'), f'{name}: scanner library not loaded before use')
        m.click('[data-go=scan]')
        try: m.wait_for_url('**/#/warehouse/go/' + want, timeout=15000); ok(True, f'{name}: live camera scan opens {want}')
        except Exception: ok(False, f'{name}: live camera scan [{m.inner_text("body")[:80]}]'); m.screenshot(path=f'{OUT}/{name}-fail.png')
        m.wait_for_selector('[data-go=receipt]'); ok(m.locator('.wh-scan').count() == 0, f'{name}: camera window closed')
        m.screenshot(path=f'{OUT}/{name}-mobile.png'); c.close(); b.close()
print(f'PASS {len(passed)} FAIL {len(problems)}')
for x in passed: print('  ok  ', x)
for x in problems: print('FAIL', x)
