"""Exercise the built web/admin/mobile identity with an isolated mocked API."""
import json
import threading
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import unquote, urlsplit

from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'artifacts' / 'brand-verification'
OUT.mkdir(parents=True, exist_ok=True)


class BuiltApps(SimpleHTTPRequestHandler):
    def translate_path(self, path):
        path = unquote(urlsplit(path).path)
        if path.startswith('/admin/'):
            base, relative = ROOT / 'frontend/apps/admin/dist', path[len('/admin/'):]
        elif path.startswith('/m/'):
            base, relative = ROOT / 'release-dist/mobile', path[len('/m/'):]
        else:
            base, relative = ROOT / 'frontend/apps/web/dist', path.lstrip('/')
        target = (base / relative).resolve()
        if not target.is_relative_to(base.resolve()):
            return str(base / '404')
        return str(target if target.is_file() else base / 'index.html')

    def log_message(self, *_):
        pass


def mock_api(route):
    path = urlsplit(route.request.url).path
    if path.endswith('/public/site-config'):
        # An older database must not restore the previous default name or empty icon.
        data = dict(siteName='Cloudlane', siteLogoUrl='', allowRegister=True,
                    allowPasswordLogin=True, requireEmailVerify=False, oauthProviders=[])
    elif path.endswith('/settings/site'):
        data = dict(siteName='挽月云盘', siteLogoUrl='', siteDescription='个人云端工作台', siteAnnouncement='')
    elif path.endswith('/me'):
        data = dict(id='1', username='brand-check', admin=True, roles=['SUPER_ADMIN'])
    else:
        data = {}
    route.fulfill(status=200, content_type='application/json',
                  body=json.dumps(dict(code=0, msg='ok', data=data)))


server = ThreadingHTTPServer(('127.0.0.1', 8867), BuiltApps)
threading.Thread(target=server.serve_forever, daemon=True).start()
results = []
try:
    with sync_playwright() as p:
        browser = p.chromium.launch(channel='msedge', headless=True)
        for app, path, width, height in [
            ('web', '/auth/login', 1440, 1000),
            ('mobile', '/m/auth/login', 390, 844),
            ('admin', '/admin/settings/site', 1440, 1000),
        ]:
            context = browser.new_context(viewport=dict(width=width, height=height))
            if app == 'admin':
                context.add_init_script("sessionStorage.setItem('cloudlane.accessToken','brand-check')")
            page = context.new_page()
            errors = []
            page.on('pageerror', lambda error: errors.append(str(error)))
            page.route('**/api/**', mock_api)
            page.goto(f'http://127.0.0.1:8867{path}', wait_until='networkidle')
            page.get_by_text('挽月云盘', exact=True).first.wait_for()
            logo = page.locator('img[src*="wanyue-logo"]').first
            logo.wait_for()
            assert logo.evaluate('(img) => img.complete && img.naturalWidth === 256'), app
            assert '挽月云盘' in page.title(), (app, page.title())
            assert 'Cloudlane' not in page.locator('body').inner_text(), app
            icon_url = page.locator('link[rel="icon"][type="image/png"]').get_attribute('href')
            response = context.request.get(f'http://127.0.0.1:8867{icon_url}')
            assert response.ok and response.headers['content-type'].startswith('image/png'), app
            if app == 'mobile':
                manifest = context.request.get('http://127.0.0.1:8867/m/manifest.webmanifest').json()
                assert manifest['name'] == '挽月云盘'
                for icon in manifest['icons']:
                    assert context.request.get('http://127.0.0.1:8867/m/' + icon['src']).ok
            assert not errors, errors
            page.screenshot(path=str(OUT / f'{app}.png'), full_page=True)
            results.append(dict(app=app, title=page.title(), logo=logo.get_attribute('src'), passed=True))
            context.close()
        browser.close()
finally:
    server.shutdown()

(OUT / 'browser-results.json').write_text(json.dumps(results, ensure_ascii=False, indent=2), encoding='utf-8')
print(json.dumps(results, ensure_ascii=False, indent=2))
