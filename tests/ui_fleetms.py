"""1.55: grouped menu, calendar, cost per vehicle, Arabic part names (display only). Usage: python3 -I ui_fleetms.py OUTDIR (fleet_ui reset)"""
import sys, os, subprocess
from playwright.sync_api import sync_playwright
OUT = sys.argv[1]; os.makedirs(OUT, exist_ok=True)
BASE = 'http://localhost:8787/'
problems, passed = [], []
def ok(c, m): (passed if c else problems).append(m)
def sql(q):
    r = subprocess.run(['psql', '-h', '/tmp', '-p', '5433', '-U', 'postgres', '-X', '-q', '-At', '-v', 'ON_ERROR_STOP=1', '-d', 'fleet_ui', '-c', q], capture_output=True, text=True)
    if r.returncode: problems.append('sql: ' + r.stderr[:200])
    return r.stdout.strip()
V = sql("select id from vehicles where deleted_at is null and id='b0000000-0000-0000-0000-000000000004'")
DESC = 'قطع غيار: STOP SOLENOID 12V (ES1008ZT) + FUEL FILTER 10414-1235'
sql(f"""insert into cost_lines(category,source_sheet,source_row,vehicle_id,plate_text,line_date,description,invoice_no,amount,notes) values
 ('maintenance','t155',1,'{V}','TST 1',current_date-40,'{DESC}','T155-1',1000,null),
 ('oil','t155',2,'{V}','TST 1',current_date-100,'زيت','T155-2',100,'الممشى 58000'),('oil','t155',3,'{V}','TST 1',current_date-10,'زيت','T155-3',100,'الممشى 63000'),
 ('maintenance','t155',4,null,'غير معروف',current_date-5,'صيانة','T155-4',77,null)""")
with sync_playwright() as p:
    b = p.chromium.launch()
    for w in (1280, 390):
        tag = 'desktop' if w > 600 else 'mobile'
        c = b.new_context(viewport={'width': w, 'height': 900}, device_scale_factor=2, locale='ar-SA', timezone_id='Asia/Riyadh', accept_downloads=True); g = c.new_page()
        g.on('pageerror', lambda e: problems.append(f'page error: {e}'))
        g.goto(BASE); g.wait_for_selector('form.login-card'); g.fill('input[name=email]', 'admin@test.local'); g.fill('input[name=password]', 'test1234'); g.click('button[type=submit]'); g.wait_for_selector('.panels')
        if w > 600:
            ok(g.locator('.nav-group').count() == 7, 'seven menu groups, nothing ungrouped')
            g.click('[data-group=care] summary'); ok(not g.locator('.sidebar [data-nav=oil]').is_visible(), 'group folds')
            g.reload(); g.wait_for_selector('.panels'); ok(not g.locator('.sidebar [data-nav=oil]').is_visible(), 'folded group remembered')
            g.goto(BASE + '#/oil'); g.wait_for_timeout(600); ok(g.locator('.sidebar [data-nav=oil]').is_visible(), 'group of the open page unfolds')
        else:
            g.click('[data-act=more]'); g.wait_for_selector('.sheet:not([hidden])'); ok(g.locator('.sheet-sec').count() == 7, 'mobile: sections in «المزيد»'); g.screenshot(path=f'{OUT}/menu-mobile.png'); g.click('[data-act=close-sheet]')
        g.goto(BASE + '#/costs'); g.wait_for_selector('.cost-list')
        t = g.inner_text('.cost-list')
        ok('سلونيد إيقاف المحرك 12V (ES1008ZT)' in t and 'فلتر ديزل 10414-1235' in t and 'SOLENOID' not in t, f'{tag}: part names in Arabic, part numbers kept')
        g.fill('#page input[name=q]', 'سلونيد'); g.wait_for_timeout(200); ok(g.locator('[data-cost-row]').count() == 1, f'{tag}: search by the Arabic name')
        g.fill('#page input[name=q]', 'solenoid'); g.wait_for_timeout(200); ok(g.locator('[data-cost-row]').count() == 1 and g.input_value('#page input[name=q]') == 'solenoid', f'{tag}: search by the English name, input untouched')
        g.screenshot(path=f'{OUT}/parts-{tag}.png'); g.fill('#page input[name=q]', '')
        g.goto(BASE + '#/vehicle-costs'); g.wait_for_selector('[data-vc-row]')
        row = g.locator(f'[data-vc-row]:has(a[href*="{V}"])').inner_text()
        ok('6,000' in row and '0.20' in row, f'{tag}: distance and cost per km ({row!r})')
        ok('77.00' in g.inner_text('[data-vc]'), f'{tag}: unlinked invoices stated')
        ok(g.evaluate("document.documentElement.scrollWidth <= innerWidth"), f'{tag}: costs no sideways scroll'); g.screenshot(path=f'{OUT}/vehicle-costs-{tag}.png')
        if w > 600:
            with g.expect_download() as d: g.click('[data-vc-csv]')
            ok('6000' in open(d.value.path(), encoding='utf-8-sig').read(), 'table download')
        g.goto(BASE + '#/calendar'); g.wait_for_selector('.cal-grid')
        n = int(sql("select count(*) from v_document_status where to_char(expiry_date,'YYYY-MM')=to_char((now() at time zone 'Asia/Riyadh'),'YYYY-MM')") or 0)
        g.click('[data-kind=doc]'); ok(g.locator('.cal-item').count() == n, f'{tag}: calendar shows every document of the month ({n})')
        g.click('[data-kind=""]'); h = g.inner_text('.cal-nav h2'); g.click('[data-mv="1"]'); ok(g.inner_text('.cal-nav h2') != h, f'{tag}: next month'); g.click('[data-mv="0"]'); ok(g.inner_text('.cal-nav h2') == h, f'{tag}: back to this month')
        for _ in range(12):
            if g.locator('.cal-cell.has').count(): break
            g.click('[data-mv="1"]')
        ok(g.locator('.cal-cell.has').count() > 0, f'{tag}: days with events'); g.screenshot(path=f'{OUT}/calendar-{tag}.png')
        want = g.locator('.cal-cell.has').first.get_attribute('aria-label').split(':')[1].strip().split()[0]
        g.locator('.cal-cell.has').first.click(); ok(str(g.locator('.cal-item').count()) == want, f'{tag}: pressing a day lists its events')
        ok(g.evaluate("document.documentElement.scrollWidth <= innerWidth"), f'{tag}: calendar no sideways scroll')
        g.locator('.cal-item a').first.click(); g.wait_for_timeout(700); ok(g.locator('#page .empty.error').count() == 0 and '#/calendar' not in g.url, f'{tag}: event opens its record')
        c.close()
    b.close()
ok(sql("select description from cost_lines where source_sheet='t155' and source_row=1") == DESC, 'stored text unchanged')
print(f'PASS {len(passed)} FAIL {len(problems)}')
for x in problems: print('  FAIL', x)
sys.exit(1 if problems else 0)
