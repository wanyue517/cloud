"""Run from the repo root with mobile preview on port 3102 and Python Playwright.

Fixture APIs and a generated DOCX verify document previews without a converter.
"""
import asyncio,io,json,zipfile,re
from pathlib import Path
from urllib.parse import urlparse
from playwright.async_api import async_playwright

buffer=io.BytesIO()
Path('test-results').mkdir(exist_ok=True)
with zipfile.ZipFile(buffer,'w') as z:
  z.writestr('[Content_Types].xml','<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>')
  z.writestr('_rels/.rels','<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>')
  z.writestr('word/document.xml','<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>Direct Word preview works</w:t></w:r></w:p><w:p><w:r><w:t>DOCX without conversion service</w:t></w:r></w:p><w:sectPr><w:pgSz w:w="11906" w:h="16838"/></w:sectPr></w:body></w:document>')
docx=buffer.getvalue()
nodes=[dict(id=str(i),spaceId='1',parentId='0',name=name,nodeType='FILE',size=1000,mimeType=mime,currentVersionId=str(i),revision=1,updatedAt='2026-11-29T00:00:00Z') for i,name,mime in [(2,'sample.docx','application/vnd.openxmlformats-officedocument.wordprocessingml.document'),(3,'guide.md','text/markdown'),(4,'notes.txt','text/plain')]]
async def main():
  async with async_playwright() as p:
    browser=await p.chromium.launch(channel='msedge',headless=True)
    ctx=await browser.new_context(viewport={'width':390,'height':844},is_mobile=True,has_touch=True)
    await ctx.add_init_script("sessionStorage.setItem('cloudlane.accessToken','fixture');localStorage.setItem('cloudlane.pwa.dismissed','1')")
    async def api(route):
      path=urlparse(route.request.url).path
      if path.endswith('/events'): return await route.fulfill(content_type='text/event-stream',body=': fixture\n\n')
      if path.endswith('/2/content'):return await route.fulfill(content_type='application/vnd.openxmlformats-officedocument.wordprocessingml.document',body=docx)
      data=[]
      if path.endswith('/site-config'):data={'siteName':'Cloudlane'}
      elif path=='/api/v1/spaces':data=[{'id':'1','name':'个人空间','kind':'PERSONAL','role':'OWNER'}]
      elif path.endswith('/messages'):data={'items':[],'unreadCount':0}
      elif path.endswith('/nodes'):data={'items':nodes,'total':3,'hasMore':False}
      elif path.endswith('/stats'):data={'folders':0,'files':3,'categories':{}}
      elif path.endswith('/assets/OFFICE_PDF'):data={'id':'10','status':'FAILED','errorMessage':'Gotenberg 转换服务未启动或不可达','attemptCount':1}
      elif path.endswith('/text'):
        content='# Heading One\n\n## Heading Two\n\n### Heading Three\n\nReadable body\n' if '/3/' in path else 'Plain text preview\nSecond line\n'
        data={'content':content,'offset':0,'bytesRead':len(content.encode()),'totalBytes':len(content.encode()),'hasMore':False,'binaryDetected':False,'encoding':'UTF-8'}
      await route.fulfill(content_type='application/json',body=json.dumps({'code':0,'data':data}))
    await ctx.route('**/api/**',api)
    page=await ctx.new_page()
    errors=[]
    page.on('pageerror',lambda e:errors.append(str(e)))
    await page.goto('http://127.0.0.1:3102/m/files/1?preview=2')
    await page.get_by_text('Direct Word preview works',exact=True).wait_for(timeout=20000)
    await page.wait_for_timeout(400)
    await page.screenshot(path='test-results/docx-direct-preview.png')
    await page.goto('http://127.0.0.1:3102/m/files/1?preview=3')
    await page.locator('.viewer-markdown-body h3').wait_for()
    assert await page.locator('.viewer-toolbar-control').evaluate_all('(els)=>els.every(e=>e.getBoundingClientRect().height===28)')
    fonts=await page.locator('.viewer-markdown-body').evaluate('(e)=>[1,2,3].map(n=>getComputedStyle(e.querySelector("h"+n)).fontSize)')
    assert fonts==['24px','20px','17px'],fonts
    await page.get_by_role('button',name=re.compile(r'目录.*3')).click()
    await page.wait_for_timeout(400)
    indents=await page.locator('.viewer-toc-entry').evaluate_all('(els)=>els.map(e=>parseInt(getComputedStyle(e).paddingLeft))')
    assert indents==[12,32,52],indents
    await page.get_by_role('button',name='关闭',exact=True).last.click()
    await page.goto('http://127.0.0.1:3102/m/files/1?preview=4')
    await page.get_by_text('Plain text preview',exact=False).wait_for()
    await page.set_viewport_size({'width':320,'height':844})
    assert await page.locator('.viewer-toolbar-control').evaluate_all('(els)=>els.every(e=>e.getBoundingClientRect().height===28)')
    assert not await page.evaluate('document.documentElement.scrollWidth>innerWidth')
    await page.get_by_role('button',name='页内搜索',exact=True).click()
    await page.get_by_placeholder('输入页内搜索关键词…').fill('Plain')
    await page.get_by_text('1 处',exact=True).wait_for()
    assert not errors,errors
    print('PASS: real DOCX renders when conversion fails; MD toolbar and hierarchy; TXT controls and search at 320px')
    await browser.close()
asyncio.run(main())
