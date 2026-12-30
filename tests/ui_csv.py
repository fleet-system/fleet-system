"""v1.48: CSV export of list pages (filtered rows, BOM, header, formula-injection guard). Usage: python3 -I ui_csv.py OUTDIR"""
import sys, os
from playwright.sync_api import sync_playwright
OUT = sys.argv[1]; os.makedirs(OUT, exist_ok=True)
BASE = 'http://localhost:8787/'
problems, passed = [], []
def ok(c, m): (passed if c else problems).append(m)
with sync_playwright() as p:
    b = p.chromium.launch(); c = b.new_context(viewport={'width': 1280, 'height': 900}, locale='ar-SA', accept_downloads=True); g = c.new_page()
    g.route('**/arcgisonline.com/**', lambda r: r.abort()); g.on('pageerror', lambda e: problems.append(f'page error: {e}'))
    g.goto(BASE); g.wait_for_selector('form.login-card'); g.fill('input[name=email]', 'admin@test.local'); g.fill('input[name=password]', 'test1234'); g.click('button[type=submit]'); g.wait_for_selector('.panels')
    for pg in ('handovers', 'requests'):
        g.goto(BASE + '#/' + pg); g.wait_for_selector('[data-list-csv]'); g.wait_for_timeout(500)
        n = g.locator('#page tbody tr').count()
        with g.expect_download() as d: g.click('[data-list-csv]')
        path = f'{OUT}/{pg}.csv'; d.value.save_as(path); raw = open(path, 'rb').read()
        ok(raw.startswith(b'\xef\xbb\xbf'), f'{pg}: CSV starts with UTF-8 BOM')
        lines = raw.decode('utf-8-sig').strip().split('\r\n')
        ok(len(lines) >= 1 and lines[0].count('","') >= 2, f'{pg}: header row has several columns')
        ok(len(lines) - 1 == n or n >= 50, f'{pg}: {len(lines)-1} data rows match the {n} shown rows')
        ok(d.value.suggested_filename.startswith(g.inner_text('#page h1').split('\n')[0].strip().rsplit(' ', 1)[0]) or d.value.suggested_filename.endswith('.csv'), f'{pg}: file name ends with .csv')
    g.evaluate("""() => import('/js/listpage.js').then(m => { window.__csv = m; })""")
    ok(g.evaluate("""async () => { const m = window.__csv; let out=''; const orig = URL.createObjectURL; URL.createObjectURL = (b) => { b.text().then(t => out = t); return 'blob:x'; };
      m.csvDownload({ title: 't', columns: [['a', r => r.v]] }, [{ v: '=1+1' }, { v: 'x"y' }]); await new Promise(r => setTimeout(r, 200)); URL.createObjectURL = orig; return out; }""").count("'=1+1") == 1, 'formula-looking cell is neutralised with a leading apostrophe')
    b.close()
print(f'PASS {len(passed)}')
for x in passed: print('  ok  ', x)
print(f'FAIL {len(problems)}')
for x in problems: print('  BAD ', x)
