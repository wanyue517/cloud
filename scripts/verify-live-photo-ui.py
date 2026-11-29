"""Exercise real H.264 playback, persistent buffering and hold/release using the shared viewer."""
import os
from pathlib import Path
import subprocess
from playwright.sync_api import sync_playwright, expect

ROOT = Path(__file__).resolve().parents[1]
fixture = ROOT / 'test-results/live-photo-playback.mp4'
fixture.parent.mkdir(parents=True, exist_ok=True)
if not fixture.exists():
    subprocess.run(['ffmpeg', '-y', '-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=size=128x96:rate=24',
                    '-t', '3', '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-movflags', '+faststart', str(fixture)], check=True)

with sync_playwright() as p:
    browser = p.chromium.launch(headless=True, channel=os.environ.get('PLAYWRIGHT_CHANNEL', 'msedge'))
    for viewport in [dict(width=1280, height=720), dict(width=390, height=844)]:
        page = browser.new_page(viewport=viewport)
        errors = []
        page.on('pageerror', lambda error: errors.append(str(error)))
        page.route('**/qa-live.mp4', lambda route: route.fulfill(path=str(fixture), content_type='video/mp4'))
        page.goto(os.environ.get('LIVE_PHOTO_QA_URL', 'http://127.0.0.1:5173') + '/tests/live-photo-harness.html')
        page.wait_for_load_state('networkidle')
        expect(page.get_by_role('button')).to_have_count(0)
        expect(page.locator('input[type=file]')).to_have_count(0)
        video = page.locator('video')
        expect(video).to_have_count(1)
        expect(video).to_be_hidden()
        page.wait_for_function('document.querySelector("video").readyState >= 2')
        assert page.evaluate('window.liveQA.addressCalls') == 1
        page.evaluate('window.retainedVideo = document.querySelector("video")')

        for _ in range(2):
            page.mouse.move(200, 300)
            page.mouse.down()
            expect(video).to_be_visible()
            page.wait_for_function('document.querySelector("video").currentTime > 0.1 && !document.querySelector("video").paused')
            page.mouse.up()
            expect(video).to_be_hidden()
            assert page.evaluate('document.querySelector("video").paused')
            assert page.evaluate('document.querySelector("video") === window.retainedVideo')
        assert page.evaluate('window.liveQA.addressCalls') == 1

        # An expired ticket is refreshed once on the next hold.
        page.evaluate('window.originalNow = Date.now; Date.now = () => window.originalNow() + 26 * 60000')
        page.mouse.down()
        page.wait_for_function('window.liveQA.addressCalls === 2')
        expect(video).to_be_visible()
        page.mouse.up()
        expect(video).to_be_hidden()
        page.evaluate('Date.now = window.originalNow')

        # Releasing while the address is pending must not start playback later.
        page.evaluate("window.liveQA.setMode('deferred')")
        page.wait_for_function('window.liveQA.addressCalls === 3')
        page.mouse.down()
        page.wait_for_timeout(450)
        page.mouse.up()
        page.evaluate('window.liveQA.resolveAddress()')
        expect(video).to_have_count(1)
        expect(video).to_be_hidden()
        assert page.evaluate('document.querySelector("video").paused')

        # An old photo cannot insert its delayed video into the next photo.
        page.evaluate("window.liveQA.setMode('deferred')")
        page.wait_for_function('window.liveQA.addressCalls === 4')
        page.evaluate("window.liveQA.setMode('none'); window.liveQA.resolveAddress()")
        expect(video).to_have_count(0)
        expect(page.get_by_role('button')).to_have_count(0)

        page.evaluate("window.liveQA.setMode('network')")
        expect(page.get_by_role('status')).to_contain_text('Fixture network failure')
        page.mouse.down()
        page.wait_for_function('window.liveQA.addressCalls === 6')
        page.mouse.up()
        expect(video).to_have_count(0)
        assert not errors, errors
        page.close()
    browser.close()
print('PASS: real video playback, hold/release, retained player and ticket, ticket expiry, stale requests, failed loading, no action buttons')
