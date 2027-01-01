"""1.54: KPI cards on top of the dashboard (real numbers, change vs previous month, 6-month bars, links, year field).
Usage: python3 -I ui_kpi.py OUTDIR (fleet_ui reset)"""
import sys, os, subprocess
from playwright.sync_api import sync_playwright
OUT = sys.argv[1]; os.makedirs(OUT, exist_ok=True)
BASE = 'http://localhost:8787/'
problems, passed = [], []
def ok(c, m): (passed if c else problems).append(m)
def sql(q): return subprocess.run(['psql', '-h', '/tmp', '-p', '5433', '-U', 'postgres', '-X', '-q', '-At', '-d', 'fleet_ui', '-c', q], capture_output=True, text=True).stdout.strip()
V = 'b0000000-0000-0000-0000-000000000001'
# 2033/02 = 200، 2033/03 = 150 (نفس الفاتورة في الجدولين تُحسب مرة واحدة) => نزول 25%
sql(f"""insert into maintenance (vehicle_id, maint_date, maint_type, invoice_no, parts_cost) values ('{V}','2033-03-01','x','KPI-1',150)""")
sql(f"""insert into cost_lines (category, source_sheet, source_row, vehicle_id, invoice_no, amount, line_date) values
 ('maintenance','الصيانة',951,'{V}','KPI-1',150,'2033-03-01'), ('tires','الكفرات',952,'{V}','KPI-2',200,'2033-02-10')""")
def period(g, y, m):
    g.select_option('select[name=month]', str(m)); g.fill('input[name=year]', str(y)); g.dispatch_event('input[name=year]', 'change')
    g.wait_for_function(f"document.querySelector('.kpis')?.innerText.includes('{y}/{m:02d}')", timeout=8000); return g.locator('.kpi').nth(3)
with sync_playwright() as p:
    b = p.chromium.launch(executable_path=os.environ.get('CHROME_BIN') or None)
    c = b.new_context(viewport={'width': 1280, 'height': 900}, locale='ar-SA', timezone_id='Asia/Riyadh')
    g = c.new_page(); g.on('pageerror', lambda e: problems.append(f'page error: {e}'))
    g.goto(BASE); g.wait_for_selector('form.login-card')
    g.fill('input[name=email]', 'admin@test.local'); g.fill('input[name=password]', 'test1234'); g.click('button[type=submit]'); g.wait_for_selector('.kpis')
    ok(g.locator('.kpi').count() == 4, 'four cards')
    ok(g.evaluate("document.querySelector('.kpis').getBoundingClientRect().bottom < 700"), 'cards on the first screen')
    ok(g.locator('.kpi').nth(0).get_attribute('href') == '#/vehicles', 'vehicles link')
    y = g.evaluate("(() => { const i = document.querySelector('input[name=year]'); return i.clientWidth >= 44 && i.scrollWidth <= i.clientWidth + 1 })()")
    ok(y, 'year field shows four digits')
    k = period(g, 2033, 3); t = k.inner_text()
    ok('150' in t and '300' not in t, f'month cost counted once ({t!r})')
    ok('25%' in t and k.locator('.kpi-delta.down').count() == 1, 'down 25% vs previous month')
    ok(k.locator('.kpi-spark i').count() == 6, 'six month bars')
    ok('2033/02: 200' in k.locator('.kpi-spark').get_attribute('aria-label'), 'bars labelled with real totals')
    k = period(g, 2033, 2)
    ok(k.locator('.kpi-delta').count() == 0, 'no percentage without previous data')
    for w in (390, 360):
        g.set_viewport_size({'width': w, 'height': 844}); g.wait_for_timeout(200)
        ok(g.evaluate("document.documentElement.scrollWidth <= innerWidth"), f'no sideways scroll at {w}')
    g.screenshot(path=os.path.join(OUT, 'kpi-mobile.png'))
    b.close()
print(f'PASS {len(passed)} FAIL {len(problems)}')
for x in problems: print('  FAIL', x)
sys.exit(1 if problems else 0)
