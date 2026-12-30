"""v1.45: accessibility regression (axe-core if available offline is not required): skip link, landmarks, button names,
no nested interactive map markers, glass-theme text contrast helper variables. Usage: python3 -I ui_a11y.py OUTDIR"""
import sys, os
from playwright.sync_api import sync_playwright
OUT = sys.argv[1]; os.makedirs(OUT, exist_ok=True)
BASE = 'http://localhost:8787/'
problems, passed = [], []
def ok(c, m): (passed if c else problems).append(m)
def lum(h):
    h = h.lstrip('#'); r, g, b = [int(h[i:i+2], 16) / 255 for i in (0, 2, 4)]
    f = lambda c: c / 12.92 if c <= .03928 else ((c + .055) / 1.055) ** 2.4
    return .2126 * f(r) + .7152 * f(g) + .0722 * f(b)
def cr(a, b):
    x, y = sorted([lum(a), lum(b)], reverse=True); return (x + .05) / (y + .05)
with sync_playwright() as p:
    b = p.chromium.launch()
    for w in (1280, 390):
        c = b.new_context(viewport={'width': w, 'height': 900}, locale='ar-SA'); g = c.new_page()
        g.route('**/arcgisonline.com/**', lambda r: r.abort())
        g.on('pageerror', lambda e: problems.append(f'page error: {e}'))
        g.goto(BASE); g.wait_for_selector('form.login-card'); g.fill('input[name=email]', 'admin@test.local'); g.fill('input[name=password]', 'test1234'); g.click('button[type=submit]'); g.wait_for_selector('.panels')
        t = 'desktop' if w > 600 else 'mobile'
        ok(g.locator('a.skip-link').count() == 1, f'{t}: skip link exists')
        g.focus('.skip-link'); ok(g.evaluate("document.activeElement.classList.contains('skip-link')"), f'{t}: skip link is focusable')
        g.keyboard.press('Enter'); g.wait_for_timeout(200)
        ok(g.evaluate("document.activeElement.id") == 'page' and g.evaluate("location.hash") in ('', '#/', '#/dashboard'), f'{t}: skip link focuses main without changing the route')
        ok(g.locator('main#page').count() == 1, f'{t}: one main landmark')
        ok(g.get_attribute('.btn-add', 'aria-label') == 'إضافة جديد', f'{t}: add button has an accessible name')
        ok(g.locator('.cc-farm[tabindex]').count() == 0 or g.locator('.cc-farm button').count() == 0, f'{t}: map markers have no nested interactive')
        g.goto(BASE + '#/vehicles'); g.wait_for_selector('#page .panel, #page table, #page .empty'); g.evaluate("document.activeElement.blur()")
        g.keyboard.press('/'); ok(g.evaluate("document.activeElement.name") == 'q', f'{t}: «/» focuses the search box')
        g.keyboard.type('x'); ok(g.input_value('form.search input') == 'x', f'{t}: typing after the shortcut works (no stray «/»)')
        ok(g.locator('.sidebar [data-nav=vehicles][aria-current=page], .tabbar [data-nav=vehicles][aria-current=page]').count() >= 1, f'{t}: current page marked aria-current')
        g.goto(BASE + '#/documents'); g.wait_for_selector('table'); ok(g.locator('th:empty').count() == 0, f'{t}: no empty table headers')
        c.close()
    b.close()
css = open('../web/css/glass.css', encoding='utf-8').read()
import re
v = dict(re.findall(r'--(muted|bad|ok|warn): (#[0-9A-Fa-f]{6});', css))
for k in ('muted', 'bad', 'ok', 'warn'):
    ok(cr(v[k], '#E8DED3') >= 4.5, f'glass --{k} {v[k]} contrast {cr(v[k], "#E8DED3"):.2f} on panel >= 4.5')
ok(cr(v['muted'], '#C9B6A4') >= 4.5, f'glass --muted contrast on page background {cr(v["muted"], "#C9B6A4"):.2f} >= 4.5')
print(f'PASS {len(passed)}')
for x in passed: print('  ok  ', x)
print(f'FAIL {len(problems)}')
for x in problems: print('  BAD ', x)
