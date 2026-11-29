"""Viewer and scroll regression checks against the production mobile preview server."""
import argparse
import asyncio
import json
from pathlib import Path
from urllib.parse import urlparse, parse_qs
from playwright.async_api import async_playwright

parser = argparse.ArgumentParser()
parser.add_argument('--base', default='http://127.0.0.1:3102/m')
parser.add_argument('--out', default='test-results/mobile-viewer-ux')
parser.add_argument('--album-actions-only', action='store_true')
args = parser.parse_args()
out = Path(args.out)
out.mkdir(parents=True, exist_ok=True)
report = {'checks': [], 'errors': []}

async def main():
    async with async_playwright() as p:
        browser = await p.chromium.launch(headless=True, channel='msedge')
        context = await browser.new_context(viewport={'width':390, 'height':844}, is_mobile=True, has_touch=True)
        await context.add_init_script("sessionStorage.setItem('cloudlane.accessToken','fixture');localStorage.setItem('cloudlane.pwa.dismissed','1')")
        page = await context.new_page()
        page.on('pageerror', lambda e: report['errors'].append(str(e)))
        # Produce a tiny local playable video without network or binary fixtures.
        video = bytes(await page.evaluate("""async () => {
          const canvas = document.createElement('canvas'); canvas.width = 640; canvas.height = 360;
          const ctx = canvas.getContext('2d'); ctx.fillStyle = '#17364c'; ctx.fillRect(0,0,640,360);
          ctx.fillStyle = '#e0f5ff'; ctx.font = '32px sans-serif'; ctx.fillText('Cloudlane video',180,190);
          const stream = canvas.captureStream(10), recorder = new MediaRecorder(stream,{mimeType:'video/webm'}), chunks = [];
          const done = new Promise(resolve => {recorder.ondataavailable=e=>chunks.push(e.data);recorder.onstop=resolve});
          recorder.start(); setTimeout(()=>recorder.stop(),600); await done; stream.getTracks().forEach(t=>t.stop());
          return [...new Uint8Array(await new Blob(chunks).arrayBuffer())];
        }"""))
        base = dict(spaceId='1', parentId='0', nodeType='FILE', size=2048, revision=1, currentVersionId='1', hidden=False, updatedAt='2026-11-28T08:00:00Z')
        nodes = [dict(base,id='20',name='湖边.jpg',mimeType='image/jpeg'),dict(base,id='21',name='山间.jpg',mimeType='image/jpeg'),dict(base,id='22',name='旅行.webm',mimeType='video/webm')]
        favorite_ids = {'20'}
        favorite_writes = []
        async def api(route):
            parsed = urlparse(route.request.url)
            if parsed.path == '/fixture.webm':
                await route.fulfill(status=200, content_type='video/webm', body=video)
                return
            if not parsed.path.startswith('/api/'):
                await route.continue_()
                return
            url = parsed.path[4:]
            data = []
            if url.endswith('/events'):
                await route.fulfill(content_type='text/event-stream',body=':fixture\n\n')
                return
            if url.endswith('/content') or url.endswith('/thumbnail'):
                color = '#244d4a' if '/20/' in url else '#344673'
                svg = f'<svg xmlns="http://www.w3.org/2000/svg" width="800" height="600"><rect width="800" height="600" fill="{color}"/><circle cx="590" cy="145" r="65" fill="#f1d09c"/><path d="M0 600V450L230 230 420 480 630 290 800 470V600" fill="#92b4a5"/></svg>'
                await route.fulfill(content_type='image/svg+xml',body=svg)
                return
            if url == '/v1/spaces': data=[dict(id='1',name='个人空间',kind='PERSONAL',role='OWNER',sortOrder=0)]
            elif url.endswith('/public/site-config'): data=dict(siteName='Cloudlane',allowRegister=True,siteLogoUrl='')
            elif url == '/v1/me': data=dict(id='1',displayName='林间晚风',avatarUrl=None,admin=False,usedBytes=0,quotaBytes=100000000)
            elif url == '/v1/messages': data=dict(items=[],unreadCount=0)
            elif url.endswith('/stats'): data=dict(folders=0,files=3,categories={'IMAGE':2,'VIDEO':1})
            elif url.endswith('/favorite') and route.request.method == 'PUT':
                node_id = url.split('/')[-2]
                enabled = parse_qs(parsed.query).get('enabled') == ['true']
                if enabled: favorite_ids.add(node_id)
                else: favorite_ids.discard(node_id)
                favorite_writes.append((node_id, enabled))
                data = None
            elif url.endswith('/nodes'):
                values = [n for n in nodes if n['id'] in favorite_ids] if parse_qs(parsed.query).get('favorite')==['true'] else nodes
                data=dict(items=[] if parse_qs(parsed.query).get('parentId')==['10'] else values,total=len(values),hasMore=False)
            elif 'timeline' in url:
                values = [dict(n,mediaType='VIDEO' if n['mimeType'].startswith('video/') else 'IMAGE',spaceName='个人空间',takenAt='2026-11-28T08:00:00Z',dateGroup='2026-11-28') for n in nodes] if args.album_actions_only else []
                data=dict(items=values,total=len(values),hasMore=False)
            elif url.endswith('/live-photo'): data=dict(livePhoto=False,status='NONE')
            elif url.endswith('/stream-ticket'): data=dict(streamUrl='/fixture.webm',assetType='ORIGINAL',expiresInSeconds=3600)
            elif url.endswith('/video/probe'): data=dict(status='READY',strategy='DIRECT',videoCodec='vp8',audioCodec='')
            elif url.endswith('/progress'): data=None
            await route.fulfill(content_type='application/json',body=json.dumps(dict(code=0,msg='ok',data=data)))
        await context.route('**/*', api)

        if args.album_actions_only:
            await page.goto(args.base+'/photos')
            await page.get_by_role('button',name='湖边.jpg',exact=True).click()
            dialog = page.get_by_role('dialog',name='湖边.jpg',exact=True)
            await dialog.get_by_role('button',name='已收藏',exact=True).wait_for()
            await dialog.get_by_role('button',name='已收藏',exact=True).click()
            await page.wait_for_function("document.querySelector('.media-preview [aria-label=\"文件操作\"]').textContent.includes('收藏') && !document.querySelector('.media-preview [aria-label=\"文件操作\"]').textContent.includes('已收藏')")
            assert favorite_writes == [('20',False)], favorite_writes
            await dialog.get_by_role('button',name='收藏',exact=True).click()
            await dialog.get_by_role('button',name='已收藏',exact=True).wait_for()
            assert favorite_writes == [('20',False),('20',True)], favorite_writes
            await dialog.get_by_role('button',name='详情',exact=True).click()
            detail = page.locator('.ios-sheet-open').filter(has=page.get_by_role('heading',name='文件详情',exact=True))
            await detail.wait_for()
            await detail.get_by_label('关闭',exact=True).click()
            await dialog.get_by_role('button',name='更多操作',exact=True).click()
            menu = page.locator('.ios-sheet-open')
            await menu.get_by_role('button',name='文件详情',exact=True).click()
            await detail.wait_for()
            await detail.get_by_label('关闭',exact=True).click()
            await dialog.get_by_role('button',name='分享',exact=True).click()
            await page.locator('.ios-sheet-open').wait_for()
            await page.locator('.ios-sheet-open').get_by_label('关闭',exact=True).click()
            await dialog.get_by_role('button',name='下一张',exact=True).click()
            await page.get_by_role('dialog',name='山间.jpg',exact=True).wait_for()
            report['checks'].append('album favorite persists, detail and more open, share opens, next photo switches')
            await page.screenshot(path=str(out/'album-actions.png'))
            await browser.close()
            return

        # Simulate the large 100vh utility that causes Safari short-page overflow.
        for path in ['/files/1/folders/10', '/settings/appearance', '/photos', '/messages', '/shared']:
            await page.goto(args.base+path)
            await page.locator('.mobile-app').wait_for()
            await page.add_style_tag(content='@layer utilities { .min-h-screen { min-height: 1000px; } }')
            await page.wait_for_timeout(400)
            size = await page.evaluate('({height:innerHeight,scroll:document.documentElement.scrollHeight})')
            assert size['scroll'] <= size['height']+1, (path,size)
            await page.mouse.wheel(0,400)
            await page.wait_for_timeout(100)
            assert await page.evaluate('scrollY === 0'), path
        report['checks'].append('short pages have no scroll range with a larger legacy viewport')
        await page.goto(args.base+'/me')
        await page.wait_for_timeout(400)
        await page.mouse.wheel(0,350)
        await page.wait_for_timeout(300)
        assert await page.evaluate('scrollY > 0')
        report['checks'].append('long pages retain native scrolling')

        await page.goto(args.base+'/files/1')
        switcher = page.get_by_role('button',name='切换空间',exact=True)
        box = await switcher.bounding_box()
        assert box['height'] >= 48
        await switcher.click()
        await page.locator('.ios-sheet-open').wait_for()
        await page.locator('.ios-sheet-open').get_by_label('关闭',exact=True).click()
        report['checks'].append('larger space switcher opens and closes normally')
        await page.get_by_text('湖边.jpg',exact=True).click()
        dialog = page.get_by_role('dialog',name='湖边.jpg',exact=True)
        image = dialog.locator('.viewer-image-canvas img')
        await image.wait_for()
        assert await dialog.get_by_role('button',name='下载原图',exact=True).count() == 1
        for name in ['关闭预览','更多操作','左旋 90 度','右旋 90 度','缩放','下载原图','下一张']:
            box = await dialog.get_by_role('button',name=name,exact=True).bounding_box()
            assert box and box['width'] >= 44 and box['height'] >= 44, (name,box)
        before = await image.evaluate('e=>getComputedStyle(e).transform')
        await dialog.get_by_role('button',name='右旋 90 度',exact=True).click()
        await page.wait_for_timeout(380)
        assert before != await image.evaluate('e=>getComputedStyle(e).transform')
        await dialog.get_by_role('button',name='缩放',exact=True).click()
        await page.wait_for_timeout(380)
        assert 'scale(2)' in await image.get_attribute('style')
        await dialog.get_by_role('button',name='缩放',exact=True).click()
        await dialog.get_by_role('button',name='左旋 90 度',exact=True).click()
        await page.wait_for_timeout(380)
        footer = await dialog.locator('footer').bounding_box()
        image_box = await image.bounding_box()
        assert image_box['y']+image_box['height'] <= footer['y'], (image_box,footer)
        await page.screenshot(path=str(out/'image-portrait.png'))
        canvas_box = await dialog.locator('.viewer-image-canvas').bounding_box()
        await dialog.locator('.viewer-image-canvas').click()
        await dialog.locator('footer[aria-hidden=true]').wait_for(state='attached')
        hidden_box = await dialog.locator('.viewer-image-canvas').bounding_box()
        assert canvas_box == hidden_box
        await dialog.locator('.viewer-image-canvas').click()
        await dialog.locator('footer[aria-hidden=false]').wait_for(state='attached')
        report['checks'].append('image chrome hides without resizing the image canvas')
        await dialog.get_by_role('button',name='下一张',exact=True).click()
        await page.get_by_role('dialog',name='山间.jpg',exact=True).wait_for()
        await page.locator('.media-preview .viewer-image-canvas img').last.wait_for()
        await page.wait_for_timeout(450)
        assert await page.locator('.media-preview .viewer-image-canvas img').count() == 1
        report['checks'].append('single original download, large image controls, rotate/zoom and next image')
        await page.set_viewport_size({'width':844,'height':390})
        await page.wait_for_timeout(400)
        await page.screenshot(path=str(out/'image-landscape.png'))
        assert await page.locator('.media-preview footer').evaluate('e=>e.getBoundingClientRect().bottom<=innerHeight')
        await page.get_by_role('button',name='关闭预览',exact=True).click()
        await page.set_viewport_size({'width':390,'height':844})

        await page.get_by_text('旅行.webm',exact=True).click()
        dialog = page.get_by_role('dialog',name='旅行.webm',exact=True)
        await page.wait_for_timeout(700)
        if await dialog.get_by_role('button',name='继续播放',exact=True).is_visible():
            await page.screenshot(path=str(out/'video-cellular-warning.png'))
            await dialog.get_by_role('button',name='继续播放',exact=True).click()
        await dialog.get_by_role('button',name='切换播放倍速',exact=True).wait_for()
        assert await dialog.locator('video').count() == 1
        for name in ['关闭预览','锁定手势防误触','切换播放倍速','下载']:
            box = await dialog.get_by_role('button',name=name,exact=True).bounding_box()
            assert box['width'] >= 44 and box['height'] >= 44, (name,box)
        await dialog.get_by_role('button',name='切换播放倍速',exact=True).click()
        await dialog.get_by_role('button',name='1.5x',exact=True).click()
        await page.wait_for_function('document.querySelector(".viewer-video-stage video").playbackRate === 1.5')
        await dialog.get_by_role('button',name='锁定手势防误触',exact=True).click()
        await dialog.get_by_role('button',name='解锁手势',exact=True).wait_for()
        await page.wait_for_timeout(380)
        await page.screenshot(path=str(out/'video-portrait.png'))
        await page.set_viewport_size({'width':844,'height':390})
        await dialog.get_by_role('button',name='切换播放倍速',exact=True).click()
        await page.wait_for_timeout(380)
        menu = await dialog.locator('.viewer-rate-menu').bounding_box()
        assert menu and menu['y']>=0 and menu['y']+menu['height']<=390, menu
        await page.screenshot(path=str(out/'video-landscape.png'))
        report['checks'].append('video controls are large, speed and lock work, portrait/landscape menus fit')
        await browser.close()

try:
    asyncio.run(main())
finally:
    (out/'report.json').write_text(json.dumps(report,ensure_ascii=False,indent=2),encoding='utf-8')
assert not report['errors'],report['errors']
print(f"Passed {len(report['checks'])} viewer/scroll checks; {out}")
