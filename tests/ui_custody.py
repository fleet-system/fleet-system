"""v1.43: «العهدة الشخصية» (جدول personal_custody، للقراءة فقط، لمن عنده view_sensitive).
بيانات وهمية فقط. يتحقق من: مجاميع الصفحة = قاعدة البيانات، الفلاتر، المجاميع لكل صاحب عهدة، التاريخ YYYY/MM/DD،
إخفاء الصفحة والقائمة عمن لا يملك view_sensitive، ومنع الكتابة المباشرة.
Usage: python3 -I ui_custody.py OUTDIR   (fresh fleet_ui + mock server)"""
import sys, os, subprocess
from playwright.sync_api import sync_playwright
OUT = sys.argv[1]; os.makedirs(OUT, exist_ok=True)
BASE = 'http://localhost:8787/'
problems, passed = [], []
def ok(c, m): (passed if c else problems).append(m)
def sql(q): return subprocess.run(['psql', '-h', '/tmp', '-p', '5433', '-U', 'postgres', '-X', '-q', '-At', '-d', 'fleet_ui', '-c', q], capture_output=True, text=True).stdout.strip()
sql("""insert into personal_custody (source_row, seq_no, entry_date, holder, project, plate_text, description, movement_type, amount, doc_no) values
 (2,1,'2026-12-01','حامل أ','مشروع 1',null,'استلام عهدة وهمي','استلام عهدة',1000,'R-1'),
 (3,2,'2026-12-02','حامل أ','مشروع 1','أ ب ج 1234','زيت وهمي','صرف',120.5,'F-1'),
 (4,3,'2026-12-03','حامل ب','مشروع 2','د هـ و 5678','قطع وهمية','صرف',79.5,'F-2'),
 (5,4,'2026-12-04','حامل ب','مشروع 2',null,'استلام عهدة وهمي','استلام عهدة',500,'R-2'),
 (6,5,'2026-12-05','حامل أ','مشروع 2',null,'مؤرشف','صرف',9999,'F-X')""")
sql("update personal_custody set is_active = false where source_row = 6")
sql("update personal_custody set notes = 'ملاحظة وهمية', custody_no = 7, balance_after = 879.5 where source_row = 3")
db_out = sql("select sum(amount) from personal_custody where is_active and movement_type = 'صرف'")
db_in = sql("select sum(amount) from personal_custody where is_active and movement_type like '%استلام%'")
ok(db_out == '200.00' or float(db_out) == 200.0, f'db out 200 ({db_out})')
def login(g, email):
    g.goto(BASE); g.wait_for_selector('form.login-card'); g.fill('input[name=email]', email); g.fill('input[name=password]', 'test1234'); g.click('button[type=submit]'); g.wait_for_selector('.panels')
with sync_playwright() as p:
    b = p.chromium.launch()
    for w in (1360, 390):
        c = b.new_context(viewport={'width': w, 'height': 900}, locale='ar-SA', timezone_id='Asia/Riyadh')
        g = c.new_page(); g.route('**/fonts.googleapis.com/**', lambda r: r.abort()); g.on('pageerror', lambda e: problems.append(f'page error: {e}'))
        login(g, 'admin@test.local')
        if w > 1000: ok(g.locator('.sidebar [data-nav=custody]').count() == 1, 'menu: «العهدة الشخصية» for admin')
        g.goto(f'{BASE}#/custody'); g.wait_for_selector('[data-cu-kpis]')
        ok(float(g.inner_text('[data-cu-out]').replace(',', '')) == 200.0, f'[{w}] out total = db (200)')
        ok(float(g.inner_text('[data-cu-in]').replace(',', '')) == 1500.0, f'[{w}] in total = db (1500)')
        ok(float(g.inner_text('[data-cu-bal]').replace(',', '')) == 1300.0, f'[{w}] balance 1300')
        ok(g.locator('[data-cu-row]').count() == 4, f'[{w}] 4 rows (archived hidden)')
        ok(g.locator('[data-cu-holder]').count() == 2, f'[{w}] 2 holders summary')
        ok('2026/12/02' in g.inner_text('.cost-list'), f'[{w}] dates YYYY/MM/DD')
        g.select_option('select[name=holder]', 'حامل أ'); g.wait_for_timeout(200)
        ok(g.locator('[data-cu-row]').count() == 2 and float(g.inner_text('[data-cu-out]').replace(',', '')) == 120.5, f'[{w}] filter by holder')
        g.select_option('select[name=holder]', ''); g.select_option('select[name=plate]', 'د هـ و 5678'); g.wait_for_timeout(200)
        ok(g.locator('[data-cu-row]').count() == 1 and float(g.inner_text('[data-cu-out]').replace(',', '')) == 79.5, f'[{w}] filter by plate')
        g.select_option('select[name=plate]', ''); g.select_option('select[name=project]', 'مشروع 2'); g.wait_for_timeout(200)
        ok(g.locator('[data-cu-row]').count() == 2, f'[{w}] filter by project')
        g.select_option('select[name=project]', '')
        g.locator('[data-cu-id]').filter(has_text='زيت وهمي').click(); g.wait_for_selector('[data-cu-d]')
        ok(g.inner_text('[data-cu-d="ملاحظات"]') == 'ملاحظة وهمية' and g.inner_text('[data-cu-d="رقم العهدة"]') == '7' and '879.50' in g.inner_text('[data-cu-d="الرصيد بعد الحركة"]'), f'[{w}] row click opens full details (notes, custody no, balance)')
        g.keyboard.press('Escape'); g.locator('.modal [data-no], .modal [data-yes]').first.click(); g.wait_for_timeout(200)
        ok(g.evaluate('document.documentElement.scrollWidth') <= w, f'[{w}] no horizontal overflow')
        g.screenshot(path=f'{OUT}/custody-{w}.png', full_page=True); c.close()
    c = b.new_context(); g = c.new_page(); login(g, 'viewer@test.local')
    ok(g.locator('[data-nav=custody]').count() == 0, 'viewer without view_sensitive: no menu item')
    g.goto(f'{BASE}#/custody'); g.wait_for_timeout(800)
    ok('personal_custody' not in g.content() and g.locator('[data-cu-kpis]').count() == 0, 'viewer: page not shown')
    st = g.evaluate("""async () => { const m = await import('./js/api.js'); try { await m.insert('personal_custody', [{ source_row: 99, amount: 1 }]); return 'inserted'; } catch (e) { return 'blocked'; } }""")
    ok(st == 'blocked', 'browser cannot insert into personal_custody')
    c.close(); b.close()
ok(sql("select count(*) from personal_custody") == '5', 'nothing deleted (5 rows)')
print(f'PASS {len(passed)} FAIL {len(problems)}')
for m in problems: print('FAIL', m)
