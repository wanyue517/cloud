"""Production UI smoke checks using fixture APIs; no real account or server writes.

Run the mobile build/preview first, then:
python frontend/apps/mobile/tests/ui-smoke.py --base http://127.0.0.1:3102/m
Requires Python Playwright and Microsoft Edge (or --channel chromium).
"""
import argparse
import asyncio
import json
from pathlib import Path
from urllib.parse import urlparse, parse_qs
from playwright.async_api import async_playwright

parser = argparse.ArgumentParser()
parser.add_argument('--base', default='http://127.0.0.1:3102/m')
parser.add_argument('--channel', default='msedge')
parser.add_argument('--out', default='test-results/mobile-konsta')
parser.add_argument('--diagnose-scroll', action='store_true')
args = parser.parse_args()
out = Path(args.out)
out.mkdir(parents=True, exist_ok=True)
node = dict(id='10', spaceId='1', parentId='0', name='项目资料', nodeType='FOLDER', size=0, mimeType='', revision=1, currentVersionId=None, updatedAt='2026-11-28T08:00:00Z', hidden=False)
report = {'pages': [], 'checks': [], 'errors': []}

async def main():
    async with async_playwright() as p:
        browser = await p.chromium.launch(headless=True, channel=args.channel)
        async def context(dark=False, guest=False, width=390):
            c = await browser.new_context(viewport={'width': width, 'height': 844}, device_scale_factor=1, is_mobile=True, has_touch=True, color_scheme='dark' if dark else 'light')
            await c.add_init_script("localStorage.setItem('cloudlane.pwa.dismissed','1');" + ('' if guest else "sessionStorage.setItem('cloudlane.accessToken','ui-fixture-token');"))
            async def api(route):
                parsed = urlparse(route.request.url)
                if not parsed.path.startswith('/api/'):
                    await route.continue_()
                    return
                url = parsed.path[4:]
                data = []
                if url.endswith('/events'):
                    await route.fulfill(status=200, content_type='text/event-stream', body=': fixture\n\n')
                    return
                if url.endswith('/public/site-config'):
                    data = dict(siteName='Cloudlane', allowRegister=True, siteLogoUrl='')
                elif url == '/v1/me':
                    data = dict(id='1', displayName='林间晚风', avatarUrl=None, admin=True, usedBytes=3221225472, quotaBytes=10737418240)
                elif url == '/v1/me/preferences':
                    await asyncio.sleep(.65)
                    data = dict(fileView='list', fileSort='name', defaultSpaceId='1')
                elif url == '/v1/me/version-policy':
                    data = dict(maxVersions=10, systemMaxVersions=20)
                elif url == '/v1/spaces':
                    data = [dict(id='1', name='个人空间', kind='PERSONAL', role='OWNER', sortOrder=0)]
                elif url.endswith('/stats'):
                    data = dict(folders=1, files=0, categories={})
                elif url.endswith('/ancestors'):
                    data = []
                elif url.endswith('/nodes'):
                    data = dict(items=[] if parse_qs(parsed.query).get('parentId') == ['10'] else [node], total=1, hasMore=False)
                elif url == '/v1/messages':
                    data = dict(items=[], unreadCount=0)
                elif 'timeline' in url:
                    data = dict(items=[], total=0, hasMore=False)
                elif url == '/v1/shares/with-me':
                    data = [dict(id='1', nodeId='10', spaceId='1', nodeName='共享项目', ownerName='团队', permission='VIEWER')]
                elif '/public/shares/' in url:
                    data = dict(unlocked=True, nodeType='FOLDER', nodeId='10', nodeName='公开资料', ownerName='团队', size=0, items=[], allowDownload=True)
                await route.fulfill(status=200, content_type='application/json', body=json.dumps(dict(code=0, msg='ok', data=data)))
            await c.route('**/api/**', api)
            return c

        c = await context()
        page = await c.new_page()
        page.on('pageerror', lambda e: report['errors'].append(str(e)))
        routes = ['/home', '/files/1', '/files/1/folders/10', '/shared', '/shared/received/1', '/me', '/search', '/tasks', '/messages', '/private', '/trash', '/photos', '/offline', '/tools/doc-scan', '/settings/profile', '/settings/security', '/settings/appearance', '/settings/files', '/settings/network', '/settings/photo-backup', '/settings/server', '/admin-overview', '/qr-confirm', '/s/fixture', '/404']
        if args.diagnose_scroll:
            routes = ['/files/1', '/files/1/folders/10', '/shared', '/settings/appearance', '/messages', '/photos']
        for path in routes:
            await page.goto(args.base + path)
            await page.locator('.mobile-app').wait_for()
            await page.wait_for_timeout(850)
            assert await page.locator('body').inner_text(), path + ' blank'
            assert not await page.evaluate('document.documentElement.scrollWidth > innerWidth'), path + ' horizontal overflow'
            await page.screenshot(path=str(out / (path.strip('/').replace('/', '-') + '.png')), full_page=True)
            report['pages'].append(path)
            if args.diagnose_scroll:
                print(path, await page.evaluate("""() => ({height:innerHeight,scroll:document.documentElement.scrollHeight, elements:[...document.querySelectorAll('.k-app,.ios-tab-layout,.ios-tab-content,.ios-page,.ios-sheet')].map(e=>({class:e.className,top:e.getBoundingClientRect().top,height:e.getBoundingClientRect().height,bottom:e.getBoundingClientRect().bottom,visibility:getComputedStyle(e).visibility}))})"""), flush=True)

        if args.diagnose_scroll:
            await browser.close()
            return

        # A closed sheet must not cast a shadow into the bottom of the viewport.
        await page.goto(args.base + '/files/1')
        await page.get_by_label('新建或上传', exact=True).wait_for()
        await page.get_by_label('新建或上传', exact=True).click()
        sheet = page.locator('.ios-sheet-open')
        await sheet.wait_for()
        await page.wait_for_timeout(350)
        assert await page.evaluate("document.body.style.overflow === 'hidden'")
        box = await sheet.bounding_box()
        assert box and box['y'] >= 0 and box['y'] + box['height'] <= 845, box
        await page.screenshot(path=str(out / 'create-sheet.png'))
        await sheet.get_by_label('关闭', exact=True).click()
        await page.wait_for_timeout(350)
        assert await page.evaluate("document.body.style.overflow !== 'hidden'")
        report['checks'].append('sheet geometry, dismissal, scroll unlock')

        # Confirmation cancel must not sign out or leave the page locked.
        await page.goto(args.base + '/me')
        await page.get_by_role('button', name='退出登录', exact=True).click()
        await page.get_by_text('确定要退出当前账号吗？').wait_for()
        await page.locator('.ios-confirm').get_by_text('取消', exact=True).click()
        assert await page.evaluate("sessionStorage.getItem('cloudlane.accessToken')")
        report['checks'].append('confirmation cancel preserves session')

        await page.evaluate("""() => {
          window.__routeAnimations = [];
          new MutationObserver(records => {
            for (const record of records) {
              if (record.target instanceof Element && /ios-(forward|back)-enter-active/.test(record.target.className)) window.__routeAnimations.push(record.target.className);
              for (const node of record.addedNodes) if (node instanceof Element && /ios-(forward|back)-enter-active/.test(node.className)) window.__routeAnimations.push(node.className);
            }
          }).observe(document.body, {subtree:true,childList:true,attributes:true,attributeFilter:['class']});
        }""")
        await page.get_by_role('navigation', name='主导航').get_by_role('button', name='首页', exact=True).click()
        await page.locator('.home-search-header').wait_for()
        assert await page.evaluate('window.__routeAnimations.length === 0')
        report['checks'].append('bottom tab switches without page slide animation')

        # One switch tap changes the saved preference exactly once.
        await page.goto(args.base + '/settings/appearance')
        switch = page.locator('input[type=checkbox]').first
        previous = await switch.is_checked()
        await switch.locator('..').click()
        assert await switch.is_checked() != previous
        await page.get_by_role('button', name='深色', exact=True).click()
        await page.wait_for_function("document.querySelector('[aria-pressed=true]')?.textContent.includes('深色')")
        await page.wait_for_timeout(350)
        assert await page.evaluate("document.documentElement.classList.contains('dark')")
        await page.screenshot(path=str(out / 'appearance-dark.png'))
        report['checks'].append('switch model update, theme persistence')

        # Slow settings APIs keep the same form footprint and button coordinate.
        await page.goto(args.base + '/settings/files', wait_until='domcontentloaded')
        await page.locator('[aria-busy=true]').first.wait_for()
        before = await page.get_by_role('button', name='保存浏览偏好').bounding_box()
        await page.wait_for_timeout(850)
        after = await page.get_by_role('button', name='保存浏览偏好').bounding_box()
        assert before and after and abs(before['y'] - after['y']) < 1, (before, after)
        report['checks'].append('slow settings API: submit position unchanged')

        # A lazy route retains the current page and supplies a delayed loading pill.
        cold = await context()
        nav = await cold.new_page()
        await nav.goto(args.base + '/home')
        await nav.locator('.home-search-header').wait_for()
        async def delay_chunk(route):
            await asyncio.sleep(.8)
            await route.continue_()
        await cold.route('**/assets/appearance-*.js', delay_chunk)
        await nav.goto(args.base + '/me')
        await nav.get_by_role('button', name='主题与外观', exact=True).click()
        await nav.get_by_text('正在打开…', exact=True).wait_for()
        assert await nav.get_by_role('button', name='退出登录', exact=True).is_visible()
        await nav.get_by_role('heading', name='主题与外观', exact=True).wait_for()
        report['checks'].append('lazy route retains screen and shows pending state')
        await cold.close()

        # Simulate native safe areas and verify one inset at each edge.
        await page.goto(args.base + '/me')
        base_header = await page.locator('header').first.bounding_box()
        await page.add_style_tag(content=':root { --safe-area-inset-top: 47px; --safe-area-inset-bottom: 34px; }')
        header = await page.locator('header').first.bounding_box()
        tabs = await page.get_by_role('navigation', name='主导航').bounding_box()
        assert header and base_header and header['height'] - base_header['height'] == 47, header
        assert tabs and abs(844 - tabs['y'] - tabs['height'] - 46) < 1, tabs
        await page.screenshot(path=str(out / 'native-safe-area.png'))
        report['checks'].append('native safe area: single top inset and bottom tab clearance')

        # Pagination remains functional after replacing the old list component.
        paged = await context()
        requests = []
        async def pages(route):
            query = parse_qs(urlparse(route.request.url).query)
            if query.get('favorite') == ['true']:
                await route.fulfill(content_type='application/json', body=json.dumps(dict(code=0, data=dict(items=[], total=0))))
                return
            number = int(query.get('page', ['1'])[0])
            requests.append(number)
            await asyncio.sleep(.2)
            items = [dict(node, id=str(i), name=f'文件夹 {i}') for i in (range(100, 140) if number == 1 else range(140, 150))]
            await route.fulfill(content_type='application/json', body=json.dumps(dict(code=0, data=dict(items=items, total=50, hasMore=number == 1))))
        await paged.route('**/api/v1/spaces/1/nodes?*', pages)
        listing = await paged.new_page()
        await listing.goto(args.base + '/files/1')
        await listing.get_by_text('文件夹 100', exact=True).wait_for()
        await listing.get_by_label('多选', exact=True).click()
        await listing.locator('.ios-file-list input[type=checkbox]').first.locator('..').click()
        await listing.get_by_text('已选 1 项', exact=True).wait_for()
        await listing.get_by_role('button', name='取消', exact=True).click()
        scroll_page = listing.locator('.ios-tab-content > .ios-page')
        assert await scroll_page.evaluate('el => el.scrollHeight > el.clientHeight')
        await scroll_page.evaluate('el => el.scrollTo(0, el.scrollHeight)')
        await listing.get_by_text('文件夹 149', exact=True).wait_for()
        assert requests == [1, 2], requests
        report['checks'].append('one-tap selection and exactly one request per pagination page')
        await scroll_page.evaluate('el => el.scrollTo(0, 0)')
        await listing.wait_for_function("document.querySelector('.ios-tab-content > .ios-page').scrollTop === 0")
        before_refresh = await listing.get_by_text('文件夹 100', exact=True).bounding_box()
        await listing.locator('.ios-file-list').evaluate("""el => {
          const touch = y => new Touch({identifier:1,target:el,clientX:100,clientY:y});
          el.dispatchEvent(new TouchEvent('touchstart',{bubbles:true,touches:[touch(200)]}));
          el.dispatchEvent(new TouchEvent('touchmove',{bubbles:true,touches:[touch(400)]}));
          el.dispatchEvent(new TouchEvent('touchend',{bubbles:true,touches:[]}));
        }""")
        await listing.get_by_role('status', name='正在刷新').wait_for()
        during_refresh = await listing.get_by_text('文件夹 100', exact=True).bounding_box()
        assert abs(before_refresh['y'] - during_refresh['y']) < 1
        await listing.get_by_role('status', name='正在刷新').wait_for(state='detached')
        # Refresh reloads all already-loaded pages to preserve the visible list.
        assert requests == [1, 2, 1, 2], requests
        assert await listing.locator('.ios-file-list .file-node-row').count() == 50
        report['checks'].append('pull refresh reloads each loaded page once and does not push list content')
        await paged.close()

        for dark in [False, True]:
            small = await context(dark=dark, guest=True, width=320)
            auth = await small.new_page()
            auth.on('pageerror', lambda e: report['errors'].append(str(e)))
            for path in ['/auth/login', '/auth/register', '/auth/forgot-password']:
                await auth.goto(args.base + path)
                await auth.locator('form').wait_for()
                assert not await auth.evaluate('document.documentElement.scrollWidth > innerWidth')
                assert await auth.locator('form').evaluate("el => [...el.querySelectorAll('input:not([type=hidden]),button')].every(x => x.getBoundingClientRect().right <= innerWidth && x.getBoundingClientRect().left >= 0)"), path + ' clipped form control'
                await auth.screenshot(path=str(out / (path.split('/')[-1] + ('-dark' if dark else '-light') + '.png')), full_page=True)
                report['pages'].append(path + (' dark' if dark else ' light'))
                if path == '/auth/login':
                    button = auth.get_by_role('button', name='登录', exact=True)
                    before = await button.bounding_box()
                    await button.click()
                    after = await button.bounding_box()
                    assert abs(before['y'] - after['y']) < 1
            await small.close()
        await c.close()
        await browser.close()

try:
    asyncio.run(main())
finally:
    (out / 'report.json').write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding='utf-8')
assert not report['errors'], report['errors']
print(f"Passed {len(report['pages'])} page checks and {len(report['checks'])} interaction checks; {out}")
