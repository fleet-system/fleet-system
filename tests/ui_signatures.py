"""Unified signatures (0029 + signature.js): draw with mouse/touch, save, persistence, name+time from server, role permissions,
lock for non-admin, admin replace keeps old row, maintenance request sheet, print has no add button.
Usage: python3 -I ui_signatures.py OUTDIR   (fleet_ui reset with ui_seed.sql)"""
import sys, os, subprocess
from playwright.sync_api import sync_playwright
OUT = sys.argv[1]; os.makedirs(OUT, exist_ok=True)
BASE = 'http://localhost:8787/'
problems, passed = [], []
def ok(c, m): (passed if c else problems).append(m)
PSQL = ['psql', '-h', '/tmp', '-p', '5433', '-U', 'postgres', '-X', '-q', '-At', '-d', 'fleet_ui']
def sql(q): return subprocess.run(PSQL + ['-c', q], capture_output=True, text=True).stdout.strip()
V1 = 'b0000000-0000-0000-0000-000000000001'
ADMIN, VIEWER = 'a0000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000002'

def ctx(b, w=1280, touch=False):
    c = b.new_context(viewport={'width': w, 'height': 900}, device_scale_factor=2, locale='ar-SA', timezone_id='Asia/Riyadh', has_touch=touch, is_mobile=touch)
    g = c.new_page(); g.route('**/fonts.googleapis.com/**', lambda r: r.abort())
    g.on('pageerror', lambda e: problems.append(f'page error: {e}'))
    return c, g
def login(g, email='admin@test.local'):
    g.goto(BASE); g.wait_for_selector('form.login-card')
    g.fill('input[name=email]', email); g.fill('input[name=password]', 'test1234'); g.click('button[type=submit]'); g.wait_for_selector('.panels')
def draw(g, mouse=True):
    box = g.locator('.sg-modal canvas').bounding_box()
    pts = [(40, 150), (90, 60), (140, 170), (190, 80), (260, 160)]
    g.mouse.move(box['x'] + pts[0][0], box['y'] + pts[0][1]); g.mouse.down()
    for x, y in pts[1:]: g.mouse.move(box['x'] + x, box['y'] + y, steps=4)
    g.mouse.up()

sql(f"set request.jwt.claim.sub = '{ADMIN}'; insert into maintenance_requests(request_no, vehicle_id, fault, status) select 'MR-SIG-1', '{V1}', 'عطل تجريبي للتوقيع', 'pending_supervisor' where not exists (select 1 from maintenance_requests where request_no='MR-SIG-1')")
rid = sql("select id from maintenance_requests where request_no='MR-SIG-1'")
ok(bool(rid), 'test request exists')
with sync_playwright() as p:
    b = p.chromium.launch(executable_path=os.environ.get('CHROME_BIN') or None)
    c, g = ctx(b); login(g)
    g.goto(BASE + f'#/requests/{rid}'); g.wait_for_selector('.mr-sheet')
    ok(g.locator('[data-sign-role]').count() == 3, 'three empty slots show «+ إضافة توقيع» (requester, supervisor, approver)')
    ok('+ إضافة توقيع' in g.locator('[data-sign-role=supervisor]').inner_text(), 'button text is «+ إضافة توقيع»')
    # empty save blocked
    g.click('[data-sign-role=approver]'); g.wait_for_selector('.sg-modal canvas')
    g.click('.sg-modal [data-ok]')
    ok('ارسم توقيعك أولاً' in g.inner_text('.sg-modal .form-error'), 'saving an empty pad is refused')
    draw(g); g.click('.sg-modal [data-clear]'); draw(g)   # clear and redraw
    g.screenshot(path=f'{OUT}/pad-desktop.png')
    g.click('.sg-modal [data-ok]'); g.wait_for_selector('.sg-pad.filled img')
    ok(g.locator('.sg-slot[data-role=approver] .sg-pad.filled img').count() == 1, 'approver signature shown inside its slot')
    who = g.inner_text('.sg-slot[data-role=approver] .sg-who')
    ok(who == 'عبدالله المسؤول', f'signer name comes from the account ({who})')
    ok(sql("select count(*) from document_signatures where entity_type='maintenance_request' and role='approver' and is_active") == '1', 'row saved in database')
    ok(sql("select signer_id from document_signatures limit 1") == ADMIN and sql("select count(*) from audit_log where table_name='document_signatures' and new_data::text not like '%data:image%'") == '1', 'signer id from server; audit row has no image')
    g.reload(); g.wait_for_selector('.mr-sheet')
    ok(g.locator('.sg-slot[data-role=approver] .sg-pad.filled img').count() == 1 and g.locator('.sg-slot[data-role=approver] .sg-when').inner_text().strip() != '', 'signature + date/time survive reload')
    ok(g.locator('[data-sign-role=approver]').count() == 0, 'no add button once signed')
    g.emulate_media(media='print'); ok(not g.locator('[data-sign-role]').first.is_visible(), 'add buttons hidden in print'); g.emulate_media(media='screen')
    # admin replaces: old kept
    sql(f"set request.jwt.claim.sub = '{ADMIN}'; select 1")
    c.close()

    # non-admin viewer: no permission -> no buttons; with approve perm -> can sign supervisor, cannot re-sign
    c, v = ctx(b); login(v, 'viewer@test.local')
    v.goto(BASE + f'#/requests/{rid}'); v.wait_for_selector('.mr-sheet')
    ok(v.locator('[data-sign-role]').count() == 0, 'view-only user sees no add-signature button')
    sql(f"insert into user_permissions(user_id, permission) values ('{VIEWER}','approve_maintenance') on conflict do nothing")
    v.reload(); v.wait_for_selector('.mr-sheet')
    ok(v.locator('[data-sign-role=supervisor]').count() == 1 and v.locator('[data-sign-role=requester]').count() == 0, 'approve_maintenance user can sign supervisor but not requester')
    v.click('[data-sign-role=supervisor]'); v.wait_for_selector('.sg-modal canvas'); draw(v); v.click('.sg-modal [data-ok]'); v.wait_for_selector('.sg-slot[data-role=supervisor] img')
    ok(sql("select signer_name from document_signatures where role='supervisor'") == 'مستخدم للعرض', 'supervisor signature carries the viewer account name')
    # DB-level: cannot re-sign a signed role, cannot sign without permission
    r = subprocess.run(PSQL + ['-c', f"set request.jwt.claim.sub='{VIEWER}'; select add_signature('maintenance_request','{rid}','supervisor','data:image/png;base64,AAAA')"], capture_output=True, text=True)
    ok('SIGNATURE_LOCKED' in r.stderr, 'non-admin cannot replace a signed role (server)')
    r = subprocess.run(PSQL + ['-c', f"set request.jwt.claim.sub='{VIEWER}'; select add_signature('maintenance_request','{rid}','requester','data:image/png;base64,AAAA')"], capture_output=True, text=True)
    ok('PERMISSION_DENIED' in r.stderr, 'requester role needs create permission (server)')
    c.close()
    sql(f"set request.jwt.claim.sub='{ADMIN}'; select add_signature('maintenance_request','{rid}','supervisor','data:image/png;base64,AAAA')")
    ok(sql("select count(*) from document_signatures where role='supervisor'") == '2' and sql("select count(*) from document_signatures where role='supervisor' and is_active") == '1', 'admin replacement keeps old signature (inactive)')


    # ---------- handover print page: three roles
    c, h = ctx(b); login(h)
    hid = sql(f"set request.jwt.claim.sub='{ADMIN}'; insert into handovers(vehicle_id, kind) values ('{V1}', 'deliver') returning id").split()[0]
    h.goto(BASE + f'#/handovers/{hid}?print=1'); h.wait_for_selector('.official')
    ok(h.locator('[data-sign-role]').count() == 3, 'handover form: three signature slots (from, to, management)')
    h.click('[data-sign-role=handover_from]'); h.wait_for_selector('.sg-modal canvas'); draw(h); h.click('.sg-modal [data-ok]'); h.wait_for_selector('.sg-slot[data-role=handover_from] img')
    ok(sql(f"select count(*) from document_signatures where entity_type='handover' and entity_id='{hid}' and role='handover_from'") == '1', 'handover signature saved')
    c.close()
    # ---------- renewal plan page
    sql(f"select set_config('request.jwt.claim.sub','{ADMIN}',false); select create_renewal_plan('{V1}')")
    pid = sql(f"select id from renewal_plans where vehicle_id='{V1}'")
    c, r = ctx(b); login(r)
    r.goto(BASE + f'#/renewal/{pid}'); r.wait_for_selector('.rn-sign')
    ok(r.locator('.rn-sign [data-sign-role]').count() == 2, 'renewal plan page: responsible + manager slots')
    r.click('[data-sign-role=renewal_manager]'); r.wait_for_selector('.sg-modal canvas'); draw(r); r.click('.sg-modal [data-ok]'); r.wait_for_selector('.rn-sign .sg-slot[data-role=renewal_manager] img')
    ok(sql(f"select signer_name from document_signatures where entity_type='renewal_plan' and role='renewal_manager'") == 'عبدالله المسؤول', 'renewal plan signature saved with the account name')
    c.close()

    # ---------- renewal report dialog (in-place slots) and PDF download
    c, d = ctx(b); login(d)
    d.goto(f'{BASE}#/vehicles/{V1}'); d.wait_for_selector('.vhead'); d.click('[data-act=renewal-pdf]'); d.wait_for_selector('.modal [name=part_vehicle]')
    ok(d.locator('.modal [data-sign-role]').count() == 2, 'report dialog shows two optional signature slots')
    d.click('.modal [data-sign-role=renewal_responsible]'); d.wait_for_selector('.sg-modal canvas'); draw(d); d.click('.sg-modal [data-ok]')
    d.wait_for_selector('.modal .sg-slot[data-role=renewal_responsible] img')
    ok(sql(f"select count(*) from document_signatures where entity_type='report' and entity_id='renewal:{V1}' and role='renewal_responsible'") == '1', 'report signature saved and slot replaced in place')
    with d.expect_download(timeout=60000) as dl: d.click('.modal [data-save]')
    ok(str(dl.value.suggested_filename).endswith('.pdf'), 'report PDF still downloads after signing')
    c.close()

    # mobile touch
    c, m = ctx(b, 390, touch=True); login(m)
    sql("delete from document_signatures where role='requester'")
    m.goto(BASE + f'#/requests/{rid}'); m.wait_for_selector('.mr-sheet')
    m.tap('[data-sign-role=requester]'); m.wait_for_selector('.sg-modal canvas')
    ok(m.evaluate("document.querySelector('.sg-modal canvas').style.touchAction || getComputedStyle(document.querySelector('.sg-modal canvas')).touchAction") == 'none', 'canvas blocks page scroll while drawing')
    box = m.locator('.sg-modal canvas').bounding_box()
    cdp = m.context.new_cdp_session(m)
    def tp(t, x, y): cdp.send('Input.dispatchTouchEvent', {'type': t, 'touchPoints': [{'x': x, 'y': y}] if t != 'touchEnd' else []})
    tp('touchStart', box['x'] + 30, box['y'] + 120)
    for i in range(1, 12): tp('touchMove', box['x'] + 30 + i * 20, box['y'] + 120 + (-1) ** i * 40)
    tp('touchEnd', 0, 0)
    m.screenshot(path=f'{OUT}/pad-mobile.png')
    m.click('.sg-modal [data-ok]'); m.wait_for_selector('.sg-slot[data-role=requester] img', timeout=8000)
    ok(True, 'finger (touch) drawing saves on mobile')
    ok(m.evaluate('document.documentElement.scrollWidth <= window.innerWidth + 1'), 'no horizontal scroll on mobile sheet')
    m.screenshot(path=f'{OUT}/sheet-mobile.png', full_page=True)
    c.close(); b.close()
print(f'PASS {len(passed)}')
for x in passed: print('  ok  ', x)
print(f'FAIL {len(problems)}')
for x in problems: print('  FAIL', x)
