"""1.53: cost totals on the dashboard (month) and reports count each invoice once: cost_lines is the base, legacy oil/maintenance rows
whose invoice_no is in cost_lines are not counted twice. Usage: python3 -I ui_cost_merge.py OUTDIR (fleet_ui reset)"""
import sys, os, re, subprocess
from playwright.sync_api import sync_playwright
OUT = sys.argv[1]; os.makedirs(OUT, exist_ok=True)
BASE = 'http://localhost:8787/'
problems, passed = [], []
def ok(c, m): (passed if c else problems).append(m)
def sql(q): return subprocess.run(['psql', '-h', '/tmp', '-p', '5433', '-U', 'postgres', '-X', '-q', '-At', '-d', 'fleet_ui', '-c', q], capture_output=True, text=True).stdout.strip()
V = 'b0000000-0000-0000-0000-000000000001'
# شهر بعيد (2031/03) حتى لا يتأثر بباقي بيانات الاختبار: DUP-1 في الجدولين (95)، OLD-2 قديم فقط (40)، كفرات من Excel (10)، زيت قديم (175) وزيت Excel بنفس فاتورته
sql(f"""insert into maintenance (vehicle_id, maint_date, maint_type, invoice_no, parts_cost) values
 ('{V}','2031-03-01','x','DUP-1',95), ('{V}','2031-03-02','x','OLD-2',40)""")
sql(f"""insert into cost_lines (category, source_sheet, source_row, vehicle_id, invoice_no, amount, line_date) values
 ('maintenance','الصيانة',901,'{V}','DUP-1',95,'2031-03-01'), ('tires','الكفرات',902,'{V}','T-1',10,'2031-03-05')""")
with sync_playwright() as p:
    b = p.chromium.launch(executable_path=os.environ.get('CHROME_BIN') or None)
    c = b.new_context(viewport={'width': 1280, 'height': 900}, locale='ar-SA', timezone_id='Asia/Riyadh')
    g = c.new_page(); g.route('**/fonts.googleapis.com/**', lambda r: r.abort()); g.on('pageerror', lambda e: problems.append(f'page error: {e}'))
    g.goto(BASE); g.wait_for_selector('form.login-card')
    g.fill('input[name=email]', 'admin@test.local'); g.fill('input[name=password]', 'test1234'); g.click('button[type=submit]'); g.wait_for_selector('.panels')
    g.select_option('select[name=month]', '3'); g.fill('input[name=year]', '2031'); g.dispatch_event('input[name=year]', 'change'); g.wait_for_timeout(1500)
    g.wait_for_selector('#dash-body .panels')
    txt = g.inner_text('#dash-body')
    m = re.search(r'الصيانة والكفرات والبطاريات\s*([\d,\.]+)', txt)
    ok(m is not None and m.group(1) in ('145.00', '145'), f'dashboard maintenance for 2031/03 = 145 (95 once + 40 + 10) got {m.group(1) if m else None}')
    g.goto(BASE + '#/reports'); g.wait_for_selector('.rep-filters')
    g.select_option('select[name=report]', 'expenses'); g.fill('input[name=from]', '2031/03/01'); g.fill('input[name=to]', '2031/03/31'); g.dispatch_event('input[name=to]', 'change'); g.wait_for_timeout(1500)
    g.wait_for_selector('.rep-stats'); st = g.inner_text('.rep-stats')
    ok('145.00' in st, f'expenses report 2031/03 total 145.00 ({st[:80]!r})')
    b.close()
print(f'PASS {len(passed)} FAIL {len(problems)}')
for x in problems: print('  FAIL', x)
sys.exit(1 if problems else 0)
