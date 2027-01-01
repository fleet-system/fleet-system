"""1.57: vehicle header summary and maintenance requests board. Usage: python3 -I ui_board.py OUTDIR (fleet_ui reset)"""
import sys, os, subprocess
from playwright.sync_api import sync_playwright
OUT = sys.argv[1]; os.makedirs(OUT, exist_ok=True)
BASE = 'http://localhost:8787/'
problems, passed = [], []
def ok(c, m): (passed if c else problems).append(m)
def sql(q):
    r = subprocess.run(['psql', '-h', '/tmp', '-p', '5433', '-U', 'postgres', '-X', '-q', '-At', '-v', 'ON_ERROR_STOP=1', '-d', 'fleet_ui', '-c', q], capture_output=True, text=True)
    if r.returncode: problems.append('sql: ' + r.stderr[:300])
    return r.stdout.strip()
V = 'b0000000-0000-0000-0000-000000000001'; V5 = 'b0000000-0000-0000-0000-000000000005'
sql(f"""insert into cost_lines(category,source_sheet,source_row,vehicle_id,plate_text,line_date,description,invoice_no,amount) values ('maintenance','t156',1,'{V}','أ ب ج 1234',current_date-45,'صيانة','T156',1250)""")
def login(g, mail='admin@test.local'):
    g.goto(BASE); g.wait_for_selector('form.login-card'); g.fill('input[name=email]', mail); g.fill('input[name=password]', 'test1234'); g.click('button[type=submit]'); g.wait_for_selector('.panels')
def col(g, k): return g.locator(f'[data-col={k}] .bcard').count()
def act(g, k): g.click(f'[data-row-act={k}]'); g.wait_for_timeout(300)
with sync_playwright() as p:
    b = p.chromium.launch()
    def ctx(w):
        c = b.new_context(viewport={'width': w, 'height': 900}, device_scale_factor=2, locale='ar-SA', timezone_id='Asia/Riyadh'); g = c.new_page()
        g.on('pageerror', lambda e: problems.append(f'page error: {e}')); return c, g
    c, g = ctx(1280); login(g)
    faults = ['صوت في المكينة عند التشغيل', 'المكيف لا يبرد', 'تسريب زيت', 'الفرامل ضعيفة']
    for i, f in enumerate(faults):
        g.goto(f'{BASE}#/requests?new=1&vehicle=b0000000-0000-0000-0000-00000000000{i + 1}'); g.wait_for_selector('.modal [name=fault]'); g.fill('.modal [name=fault]', f)
        if i == 0: g.uncheck('.modal [name=send]')
        g.click('.modal [data-save]'); g.wait_for_selector('.mr-sheet'); g.wait_for_timeout(300)
    g.goto(BASE + '#/requests'); g.wait_for_selector('.board')
    ok(col(g, 'wait') == 4 and col(g, 'work') == 0, 'four requests wait for approval')
    act(g, 'send'); g.wait_for_timeout(500); ok(sql("select count(*) from maintenance_requests where status='pending_supervisor'") == '4', 'send from the board')
    for n in (3, 2, 1):
        act(g, 'decide'); g.wait_for_selector('.modal [name=decision]'); g.click('.modal [data-save]'); g.wait_for_selector('.modal', state='detached'); g.wait_for_timeout(500)
        ok(col(g, 'wait') == n, f'approved from the board, {n} left')
    for n in (1, 2): act(g, 'start'); g.wait_for_timeout(500); ok(col(g, 'work') == n, f'{n} in progress')
    act(g, 'done'); g.wait_for_timeout(300); g.click('.modal >> text=تم الإنجاز'); g.wait_for_timeout(700)
    ok([col(g, k) for k in ('wait', 'approved', 'work', 'done')] == [1, 1, 1, 1], 'one card in each column')
    ok(sql("select count(*) from maintenance_requests where status='completed' and completed_at is not null") == '1', 'completed saved with its time')
    g.evaluate('scrollTo(0,0)'); g.wait_for_timeout(3500); g.screenshot(path=f'{OUT}/board-desktop.png')
    g.fill('#page input[name=q]', 'المكيف'); g.wait_for_timeout(200); ok(g.locator('.bcard').count() == 1, 'search filters the board'); g.fill('#page input[name=q]', '')
    g.click('[data-view=table]'); ok(g.locator('.list-body tbody tr').count() == 4, 'table view'); g.reload(); g.wait_for_selector('.list-body tbody tr'); ok(g.locator('.board').count() == 0, 'chosen view remembered')
    g.click('[data-view=board]'); g.click('.bcard a >> nth=0'); g.wait_for_selector('.mr-sheet'); ok(True, 'card opens the request'); c.close()
    for w in (1280, 390):
        tag = 'desktop' if w > 600 else 'mobile'; c, g = ctx(w); login(g)
        g.goto(f'{BASE}#/vehicles/{V}'); g.wait_for_selector('.vhero'); t = g.inner_text('.vhero')
        ok(g.inner_text('.vh-odo').replace('\n', '').startswith('091300'), f'{tag}: odometer digits'); ok('700' in t and '1,425' in t, f'{tag}: oil left and last year cost ({t!r})')
        ok(g.evaluate('document.documentElement.scrollWidth <= innerWidth'), f'{tag}: vehicle no sideways scroll'); g.wait_for_timeout(700); g.screenshot(path=f'{OUT}/vehicle-{tag}.png')
        g.goto(f'{BASE}#/vehicles/{V5}'); g.wait_for_selector(f'.vhero'); g.wait_for_timeout(600); ok('لا يوجد سجل' in g.inner_text('.vhero') and 'غير متوفرة' in g.inner_text('.vhero'), f'{tag}: missing data is stated, not guessed')
        g.goto(BASE + '#/requests'); g.wait_for_selector('.board'); g.wait_for_timeout(600); ok(g.evaluate('document.documentElement.scrollWidth <= innerWidth'), f'{tag}: board no page sideways scroll')
        if w < 600: g.locator('.board').scroll_into_view_if_needed(); g.screenshot(path=f'{OUT}/board-mobile.png')
        c.close()
    c, g = ctx(1280); login(g, 'viewer@test.local'); g.goto(BASE + '#/requests'); g.wait_for_selector('.board'); ok(g.locator('.board [data-row-act]').count() == 0, 'viewer sees no action buttons'); c.close()
    b.close()
print(f'PASS {len(passed)} FAIL {len(problems)}')
for x in problems: print('FAIL', x)
