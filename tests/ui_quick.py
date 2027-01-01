"""1.60: quick access strip and the one search box. Usage: python3 -I ui_quick.py OUTDIR (fleet_ui reset)"""
import sys, os
from playwright.sync_api import sync_playwright
OUT = sys.argv[1]; os.makedirs(OUT, exist_ok=True)
BASE = 'http://localhost:8787/'
problems, passed = [], []
def ok(c, m): (passed if c else problems).append(m)
V = 'b0000000-0000-0000-0000-00000000000'
Q = 'form.search input'
with sync_playwright() as p:
    b = p.chromium.launch()
    def ctx(w, mail='admin@test.local'):
        c = b.new_context(viewport={'width': w, 'height': 844 if w < 500 else 900}, device_scale_factor=2, has_touch=w < 500, is_mobile=w < 500, locale='ar-SA', timezone_id='Asia/Riyadh'); g = c.new_page()
        g.on('pageerror', lambda e: problems.append(f'page error: {e}'))
        g.goto(BASE); g.wait_for_selector('form.login-card'); g.fill('input[name=email]', mail); g.fill('input[name=password]', 'test1234'); g.click('button[type=submit]'); g.wait_for_selector('.panels'); return c, g
    def hash_is(g, h, m):
        try: g.wait_for_function('h => location.hash === h', arg=h, timeout=5000); ok(True, m)
        except Exception: ok(False, f"{m} ({g.evaluate('location.hash')})")
    c, g = ctx(1280)
    ok(g.locator('.qk [data-pin]').count() == 4 and g.locator('[data-recent]').count() == 0, 'four default pages, no cars yet')
    for n in (1, 2, 1): g.goto(f'{BASE}#/vehicles/{V}{n}'); g.wait_for_selector('.vhero')
    g.goto(BASE + '#/dashboard'); g.wait_for_selector('.qk [data-recent]')
    ok(g.eval_on_selector_all('[data-recent]', 'e => e.map(x => x.dataset.recent.slice(-1))') == ['1', '2'], 'recent cars, latest first, no repeats')
    store = g.evaluate('JSON.stringify(localStorage)'); ok('أ ب ج' not in g.evaluate("Object.entries(localStorage).filter(([k]) => /recent|pins/.test(k)).join()"), 'no plate saved on the device')
    g.click('[data-quick-edit]'); g.check('.qk-pick input[value=purchase]'); g.uncheck('.qk-pick input[value=costs]')
    for x in ('oil', 'requests', 'sites', 'vehicles'): g.check(f'.qk-pick input[value={x}]')
    ok(g.locator('.qk-pick input:not(:checked):not([disabled])').count() == 0, 'eight pages at most')
    g.screenshot(path=f'{OUT}/edit-desktop.png')
    for x in ('oil', 'requests', 'sites', 'vehicles'): g.uncheck(f'.qk-pick input[value={x}]')
    g.click('[data-quick-edit]'); g.wait_for_selector('.qk [data-pin=purchase]'); ok(g.locator('[data-pin=costs]').count() == 0, 'page pinned and page removed')
    g.reload(); g.wait_for_selector('.qk [data-pin=purchase]'); ok(True, 'pins kept after reload')
    g.wait_for_selector('.panels'); g.wait_for_timeout(1500); g.screenshot(path=f'{OUT}/quick-desktop.png')
    # search box
    g.keyboard.press('/'); g.wait_for_selector('.qs .qs-car'); ok(g.locator('.qs .qs-car').count() == 2 and g.locator('.qs [role=group]').count() == 3, 'empty box: recent cars, pinned pages, actions')
    g.fill(Q, 'تامين'); ok(g.locator('.qs a[href="#/documents"]').count() == 1, 'page found by a related word without hamza')
    g.fill(Q, '1234 ج'); g.wait_for_timeout(150); ok(g.locator('.qs .qs-car').count() == 1, 'car found with words in any order'); g.screenshot(path=f'{OUT}/search-desktop.png')
    g.keyboard.press('ArrowDown'); ok(g.get_attribute(Q, 'aria-activedescendant') == 'qs-0', 'arrow selects'); g.keyboard.press('Enter'); hash_is(g, f'#/vehicles/{V}1', 'Enter opens the selected car')
    ok(g.locator('.qs').is_hidden(), 'list closes')
    g.click(Q); g.fill(Q, 'تقويم'); g.click('.qs a[href="#/calendar"]'); hash_is(g, '#/calendar', 'page opens by click')
    g.click(Q); g.fill(Q, 'تغيير زيت'); g.click('.qs a[href="#/oil?new=1"]'); g.wait_for_selector('.modal'); ok(True, 'action opens its form'); g.reload(); g.wait_for_selector('.nav')
    g.click(Q); g.fill(Q, '1234'); g.keyboard.press('Enter'); hash_is(g, '#/search?q=1234', 'plain Enter opens full results')
    g.click(Q); g.fill(Q, 'zzzz'); ok(g.locator('.qs a').count() == 1, 'nothing found: only the full search'); g.keyboard.press('Escape'); ok(g.locator('.qs').is_hidden(), 'Escape closes')
    g.fill(Q, '<img src=x onerror=alert(1)>'); ok(g.locator('.qs img').count() == 0, 'typed text is escaped'); c.close()
    # phone
    c, g = ctx(390)
    g.goto(f'{BASE}#/vehicles/{V}3'); g.wait_for_selector('.vhero'); g.goto(BASE + '#/dashboard'); g.wait_for_selector('.qk [data-recent]'); g.wait_for_selector('.panels'); g.wait_for_timeout(1500)
    ok(g.evaluate('document.documentElement.scrollWidth') <= 390, 'phone: no sideways scroll'); g.screenshot(path=f'{OUT}/quick-mobile.png')
    ok(g.evaluate("Math.min(...[...document.querySelectorAll('.qk a, .qk button')].map(x => x.getBoundingClientRect().height))") >= 44, 'phone: targets at least 44px')
    g.tap(Q); g.fill(Q, 'زيت'); g.wait_for_selector('.qs a[href="#/oil"]'); g.screenshot(path=f'{OUT}/search-mobile.png')
    r = g.evaluate("(() => { const r = document.querySelector('.qs').getBoundingClientRect(); return [r.left, r.right]; })()"); ok(r[0] >= 0 and r[1] <= 390, 'phone: list fits')
    g.tap('.qs a[href="#/oil"]'); hash_is(g, '#/oil', 'phone: tap opens the page'); c.close(); b.close()
for m in problems: print('  FAIL', m)
print(f'PASS {len(passed)} FAIL {len(problems)}')
