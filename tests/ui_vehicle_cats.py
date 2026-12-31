"""1.54: vehicle categories (make/type/site/company/state cards, models as second level) filter the list by click; counts match the list.
Usage: python3 -I ui_vehicle_cats.py OUTDIR (fleet_ui reset)"""
import sys, os, re
from playwright.sync_api import sync_playwright
OUT = sys.argv[1]; os.makedirs(OUT, exist_ok=True)
BASE = 'http://localhost:8787/'
problems, passed = [], []
def ok(c, m): (passed if c else problems).append(m)
def n(s): return int(re.sub(r'\D', '', s))
with sync_playwright() as p:
    b = p.chromium.launch(executable_path=os.environ.get('CHROME_BIN') or None)
    c = b.new_context(viewport={'width': 1280, 'height': 900}, device_scale_factor=2, locale='ar-SA', timezone_id='Asia/Riyadh')
    g = c.new_page(); g.on('pageerror', lambda e: problems.append(f'page error: {e}'))
    g.goto(BASE); g.wait_for_selector('form.login-card')
    g.fill('input[name=email]', 'admin@test.local'); g.fill('input[name=password]', 'test1234'); g.click('button[type=submit]'); g.wait_for_selector('.panels')
    g.goto(BASE + '#/vehicles'); g.wait_for_selector('.vcat')
    rows = lambda: g.locator('#vt tbody tr').count()
    total = rows(); ok(total > 1, 'vehicles listed')
    for i in range(g.locator('.vcat-tab[data-cat]').count()):
        t = g.locator('.vcat-tab[data-cat]').nth(i); name = t.inner_text(); t.click()
        ok(sum(n(x) for x in g.locator('.vcat-n').all_inner_texts()) == total, f'{name}: cards add up to all vehicles')
        want = n(g.locator('.vcat-n').first.inner_text()); g.locator('.vcat').first.click()
        ok(rows() == want and g.locator('[data-cat-chip]').count() == 1, f'{name}: click shows {want} vehicles with the path')
        g.locator('.vcat').first.click(); ok(rows() == total, f'{name}: second click shows all')
    g.click('.vcat-tab[data-cat=make]'); g.locator('.vcat').first.click()
    if g.locator('[data-sub]').count():
        s = g.locator('[data-sub]').first; want = n(s.locator('.num').inner_text()); s.click(); ok(rows() == want, 'model level filters')
    g.screenshot(path=os.path.join(OUT, 'cats-desktop.png'))
    g.click('[data-act=clear-cat]'); ok(rows() == total, 'clear button')
    g.goto(BASE + '#/dashboard'); g.wait_for_selector('.panels'); g.goto(BASE + '#/vehicles?place=stopped'); g.wait_for_selector('.vcat'); ok(g.locator('[data-cat-chip]').count() == 0, 'dashboard link not mixed with a category')
    g.set_viewport_size({'width': 390, 'height': 844}); g.wait_for_timeout(200)
    ok(g.evaluate("document.documentElement.scrollWidth <= innerWidth"), 'no sideways scroll on mobile')
    g.screenshot(path=os.path.join(OUT, 'cats-mobile.png')); b.close()
print(f'PASS {len(passed)} FAIL {len(problems)}')
for x in problems: print('  FAIL', x)
sys.exit(1 if problems else 0)
