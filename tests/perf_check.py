"""قياس خفة الموقع على جوال متوسط (ليس اختبار نجاح/فشل). Usage: python3 -I perf_check.py [WEB_DIR]
يقيس: حجم ما يُنزَّل، عدد الطلبات، وقت ظهور اللوحة، ووقت انشغال المعالج. صور الخريطة تُستبدل بصورة ثابتة."""
import sys, os, io, mimetypes, statistics
from playwright.sync_api import sync_playwright
from PIL import Image
WEB = sys.argv[1] if len(sys.argv) > 1 else None
BASE = 'http://localhost:8787/'
im = Image.effect_noise((256, 256), 30).convert('RGB'); b = io.BytesIO(); im.save(b, 'JPEG', quality=70); TILE = b.getvalue()
def run(p):
    br = p.chromium.launch(); c = br.new_context(**{**p.devices['iPhone 13'], 'locale': 'ar-SA'})
    c.add_init_script("Object.defineProperty(navigator,'webdriver',{get:()=>false});window.__lt=0;new PerformanceObserver(l=>l.getEntries().forEach(e=>{window.__lt+=Math.max(0,e.duration-50)})).observe({type:'longtask',buffered:true})")
    g = c.new_page(); st = {'bytes': 0, 'n': 0, 'tiles': 0}
    def local(r):
        u = r.request.url.split('?')[0].replace(BASE, '') or 'index.html'; f = os.path.join(WEB, u)
        if os.path.isfile(f) and not u.endswith('config.js'): r.fulfill(body=open(f, 'rb').read(), content_type=mimetypes.guess_type(f)[0] or 'application/octet-stream')
        else: r.fallback()
    if WEB: c.route(BASE + '**', local)
    def tile(r): st['tiles'] += 1; r.fulfill(body=TILE, content_type='image/jpeg', headers={'access-control-allow-origin': '*'})
    c.route('**/server.arcgisonline.com/**', tile); c.route('**/s3.amazonaws.com/**', tile)
    def done(r):
        st['n'] += 1
        try: st['bytes'] += len(r.body())
        except Exception: pass
    g.on('response', done)
    cdp = c.new_cdp_session(g); cdp.send('Performance.enable'); cdp.send('Emulation.setCPUThrottlingRate', {'rate': 2})
    def task(): return {m['name']: m['value'] for m in cdp.send('Performance.getMetrics')['metrics']}['TaskDuration']
    out = {}
    def snap(k, t0): out[k] = dict(mb=round(st['bytes'] / 1e6, 2), req=st['n'], tiles=st['tiles'], busy=round(task() - t0, 1), blocked=round(g.evaluate('window.__lt') / 1000, 1)); st.update(bytes=0, n=0, tiles=0); g.evaluate('window.__lt=0')
    t = task(); g.goto(BASE); g.wait_for_selector('form.login-card', timeout=60000); g.wait_for_timeout(5000); snap('login', t)
    g.fill('input[name=email]', 'admin@test.local'); g.fill('input[name=password]', 'test1234'); g.click('button[type=submit]'); g.wait_for_selector('.panels', timeout=60000); g.wait_for_timeout(1000); st.update(bytes=0, n=0, tiles=0)
    t = 0; g.reload(); g.wait_for_selector('.panels', timeout=60000); out['dash_ms'] = round(g.evaluate('performance.now()')); g.wait_for_timeout(4000); snap('dashboard', t)
    t = task(); g.evaluate("location.hash='#/vehicles'"); g.wait_for_selector('.vehicles, #page table, #page .vcards, #page .list-body, #page .vc-cats', timeout=60000); g.wait_for_timeout(3000); snap('vehicles', t)
    br.close(); return out
with sync_playwright() as p:
    for k, v in run(p).items(): print(k, v, flush=True)
