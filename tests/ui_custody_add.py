"""v1.45: إضافة فاتورة عهدة من الموقع = طلب ينتظر الاعتماد (custody_invoice_requests) ثم يدخل personal_custody بعد اعتماد المدير.
بيانات وهمية فقط. Usage: python3 -I ui_custody_add.py OUTDIR   (fresh fleet_ui + mock server)"""
import sys, os, subprocess
from playwright.sync_api import sync_playwright
OUT = sys.argv[1]; os.makedirs(OUT, exist_ok=True)
BASE = 'http://localhost:8787/'
problems, passed = [], []
def ok(c, m): (passed if c else problems).append(m)
def sql(q): return subprocess.run(['psql', '-h', '/tmp', '-p', '5433', '-U', 'postgres', '-X', '-q', '-At', '-d', 'fleet_ui', '-c', q], capture_output=True, text=True).stdout.strip()
sql("insert into user_permissions(user_id, permission) values ('a0000000-0000-0000-0000-000000000003','view_sensitive'),('a0000000-0000-0000-0000-000000000003','create') on conflict do nothing")
sql("""insert into personal_custody (source_row, seq_no, entry_date, holder, project, description, movement_type, amount, doc_no) values
 (2,1,'2026-12-01','حامل أ','مشروع 1','استلام وهمي','استلام عهدة',1000,'R-1'),(3,2,'2026-12-02','حامل أ','مشروع 1','زيت وهمي','صرف',120.5,'F-1')""")
def login(g, email):
    g.goto(BASE); g.wait_for_selector('form.login-card'); g.fill('input[name=email]', email); g.fill('input[name=password]', 'test1234'); g.click('button[type=submit]'); g.wait_for_selector('.panels')
def add(g, d, inv, holder, proj, plate, amount, desc):
    g.click('[data-cu-add]'); g.wait_for_selector('.modal [name=entry_date]')
    g.fill('input[name=entry_date]', d)
    for n, v in (('invoice_no', inv), ('holder', holder), ('project', proj), ('plate_text', plate), ('amount', amount), ('description', desc)): g.fill(f'input[name={n}]', v)
    g.click('[data-save]'); g.wait_for_timeout(900)
with sync_playwright() as p:
    b = p.chromium.launch()
    for w in (1360, 390):
        c = b.new_context(viewport={'width': w, 'height': 900}, locale='ar-SA', timezone_id='Asia/Riyadh')
        g = c.new_page(); g.route('**/fonts.googleapis.com/**', lambda r: r.abort()); g.on('pageerror', lambda e: problems.append(f'page error: {e}'))
        login(g, 'admin@test.local'); g.goto(f'{BASE}#/custody'); g.wait_for_selector('[data-cu-kpis]')
        before = sql("select count(*) from personal_custody")
        add(g, '2026/12/29', f'T-{w}', 'حامل أ', 'مشروع 1', 'أ ب ج 1234', '250.75', 'قطع وهمية')
        ok(sql(f"select status||'|'||holder||'|'||amount||'|'||plate_text from custody_invoice_requests where invoice_no='T-{w}'") == 'pending|حامل أ|250.75|أ ب ج 1234', f'[{w}] request saved as pending with all fields')
        ok(sql("select count(*) from personal_custody") == before, f'[{w}] pending request does NOT touch personal_custody')
        g.wait_for_selector('[data-cu-req=pending]')
        ok(g.locator('[data-cu-req=pending]').count() == 1, f'[{w}] pending request listed')
        ok(g.evaluate('document.documentElement.scrollWidth') <= w, f'[{w}] no horizontal overflow')
        g.screenshot(path=f'{OUT}/custody-add-{w}.png', full_page=True)
        g.click('[data-cu-ok]'); g.wait_for_selector('.modal [data-ok], .modal .btn-primary, [data-confirm-ok]', timeout=3000)
        g.locator('.modal .btn-primary, [data-confirm-ok], [data-ok]').last.click(); g.wait_for_timeout(1000)
        ok(sql(f"select status from custody_invoice_requests where invoice_no='T-{w}'") == 'approved', f'[{w}] approved by admin')
        ok(sql(f"select movement_type||'|'||amount||'|'||holder||'|'||plate_text||'|'||entry_date from personal_custody where doc_no='T-{w}'") == 'صرف|250.75|حامل أ|أ ب ج 1234|2026-12-29', f'[{w}] approved row entered personal_custody')
        ok(g.locator('[data-cu-row]', has_text=f'T-{w}').count() == 1, f'[{w}] new row visible in table')
        c.close()
    ok(sql("select count(distinct source_row) = count(*) from personal_custody where source_sheet = U&'\\0627\\0644\\0645\\0648\\0642\\0639'") == 't', 'site rows have unique row numbers')
    # blank fields become «غير محدد»
    c = b.new_context(viewport={'width': 1360, 'height': 900}, locale='ar-SA'); g = c.new_page(); login(g, 'admin@test.local'); g.goto(f'{BASE}#/custody'); g.wait_for_selector('[data-cu-kpis]')
    add(g, '2026/12/30', '', '', '', '', '10', '')
    ok(sql("select invoice_no||'|'||holder||'|'||project||'|'||coalesce(plate_text,'-') from custody_invoice_requests where amount=10") == 'غير محدد|غير محدد|غير محدد|-', 'blank fields saved as «غير محدد» (plate stays empty)')
    g.wait_for_selector('[data-cu-req=pending]'); g.click('[data-cu-no]'); g.locator('.modal .btn-primary, .modal .btn-danger').last.click(); g.wait_for_timeout(900)
    ok(sql("select status from custody_invoice_requests where amount=10") == 'rejected', 'reject keeps the request as rejected')
    ok(sql("select count(*) from personal_custody where doc_no='غير محدد'") == '0', 'rejected request never entered personal_custody')
    c.close()
    # non-admin with create: can add, cannot decide
    c = b.new_context(viewport={'width': 1360, 'height': 900}, locale='ar-SA'); g = c.new_page(); login(g, 'acct@test.local'); g.goto(f'{BASE}#/custody'); g.wait_for_selector('[data-cu-kpis]')
    ok(g.locator('[data-cu-add]').count() == 1, 'user with create sees the add button')
    add(g, '2026/12/30', 'U-1', 'حامل ب', 'مشروع 2', '', '5', 'x')
    ok(sql("select status from custody_invoice_requests where invoice_no='U-1'") == 'pending', 'non-admin request saved as pending')
    g.reload(); g.wait_for_selector('[data-cu-kpis]')
    ok(g.locator('[data-cu-ok]').count() == 0 and g.locator('[data-cu-no]').count() == 0, 'non-admin has no approve/reject buttons')
    r = g.evaluate("""async () => { const m = await import('./js/api.js'); const id = (await m.get('custody_invoice_requests', { select: 'id', invoice_no: 'eq.U-1' }))[0].id; try { await m.rpc('custody_request_decide', { p_id: id, p_approve: true }); return 'allowed'; } catch (e) { return 'blocked'; } }""")
    ok(r == 'blocked' and sql("select status from custody_invoice_requests where invoice_no='U-1'") == 'pending', 'non-admin cannot approve (server refuses)')
    r = g.evaluate("""async () => { const m = await import('./js/api.js'); try { await m.insert('custody_invoice_requests', [{ entry_date: '2026-12-30', invoice_no: 'H', holder: 'h', project: 'p', amount: 1, status: 'approved' }]); return 'inserted'; } catch (e) { return 'blocked'; } }""")
    ok(r == 'blocked', 'browser cannot write the requests table directly')
    c.close()
    c = b.new_context(); g = c.new_page(); login(g, 'viewer@test.local'); g.goto(f'{BASE}#/custody'); g.wait_for_timeout(800)
    ok(g.locator('[data-cu-add]').count() == 0, 'viewer: no add button')
    c.close(); b.close()
ok(sql("select count(*) from personal_custody where source_sheet <> U&'\\0627\\0644\\0645\\0648\\0642\\0639'") == '2', 'Excel rows untouched (2)')
print(f'PASS {len(passed)} FAIL {len(problems)}')
for m in problems: print('FAIL', m)
