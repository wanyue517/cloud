"""Focused private-lock regression; requires web build/preview at localhost:3103."""
import asyncio,json,time
from datetime import datetime,timezone
from urllib.parse import urlparse
from playwright.async_api import async_playwright

async def main():
  async with async_playwright() as p:
    browser=await p.chromium.launch(channel='msedge',headless=True)
    context=await browser.new_context(viewport={'width':1280,'height':900})
    await context.add_init_script("sessionStorage.setItem('cloudlane.accessToken','fixture');localStorage.setItem('cloudlane.clientMode','desktop')")
    page=await context.new_page()
    video=bytes(await page.evaluate('''async()=>{
      const c=document.createElement('canvas');c.width=320;c.height=180;const x=c.getContext('2d');
      x.fillStyle='#123456';x.fillRect(0,0,320,180);
      const s=c.captureStream(10),r=new MediaRecorder(s,{mimeType:'video/webm'}),chunks=[];
      const done=new Promise(resolve=>{r.ondataavailable=e=>chunks.push(e.data);r.onstop=resolve});
      r.start();const draw=setInterval(()=>x.fillRect(0,0,320,180),80);setTimeout(()=>r.stop(),1200);
      await done;clearInterval(draw);s.getTracks().forEach(t=>t.stop());return [...new Uint8Array(await new Blob(chunks).arrayBuffer())];
    }'''))
    token,deadline='',0
    unlocks=0
    upload_headers=[]
    ticket_headers=[]
    errors=[]
    page.on('pageerror',lambda e:errors.append(str(e)))
    nodes=[dict(id='20',spaceId='2',parentId='0',name='secret.webm',nodeType='FILE',size=len(video),mimeType='video/webm',currentVersionId='20',revision=1,hidden=False,updatedAt='2026-11-29T00:00:00Z')]
    async def reply(route,data,status=200):
      await route.fulfill(status=status,content_type='application/json',body=json.dumps({'code':0 if status==200 else status,'msg':'私密空间已锁定' if status==423 else 'ok','data':data}))
    async def api(route):
      nonlocal token,deadline,unlocks
      path=urlparse(route.request.url).path
      if path=='/fixture.webm':return await route.fulfill(content_type='video/webm',body=video)
      if not path.startswith('/api/'):return await route.continue_()
      if path.endswith('/events'):return await route.fulfill(content_type='text/event-stream',body=': fixture\n\n')
      sent=route.request.headers.get('x-private-token')
      if path=='/api/v1/spaces/2/private/unlock':
        assert route.request.post_data_json['password']=='correct'
        unlocks+=1;token=f'private-{unlocks}';deadline=time.time()+3
        return await reply(route,{'privateToken':token,'expiresAt':datetime.fromtimestamp(deadline,timezone.utc).isoformat(),'idleMinutes':.05})
      protected=path.startswith('/api/v1/spaces/2/') or path.startswith('/api/v1/uploads/') or (path=='/api/v1/uploads' and route.request.method=='POST')
      if protected:
        if sent!=token or not token or time.time()>deadline:return await reply(route,None,423)
        deadline=time.time()+3
      data=[]
      if path=='/api/v1/public/site-config':data={'siteName':'Cloudlane','allowRegister':True}
      elif path=='/api/v1/spaces':data=[{'id':'1','name':'普通空间','kind':'PERSONAL','role':'OWNER','version':1},{'id':'2','name':'私密空间','kind':'PRIVATE','role':'OWNER','version':1}]
      elif path=='/api/v1/me':data={'id':'1','displayName':'测试用户','admin':False,'usedBytes':0,'quotaBytes':10000000}
      elif path=='/api/v1/me/preferences':data={'fileView':'list','fileSort':'name','defaultSpaceId':'1'}
      elif path.endswith('/nodes'):data={'items':nodes if '/spaces/2/' in path else [],'total':1 if '/spaces/2/' in path else 0,'hasMore':False}
      elif path.endswith('/stats'):data={'folders':0,'files':1,'categories':{'VIDEO':1}}
      elif path.endswith('/thumbnail'):return await route.fulfill(content_type='image/svg+xml',body='<svg xmlns="http://www.w3.org/2000/svg" width="32" height="32"><rect width="32" height="32" fill="blue"/></svg>')
      elif path.endswith('/stream-ticket'):
        ticket_headers.append(sent)
        data={'streamUrl':'http://127.0.0.1:3103/fixture.webm','expiresInSeconds':3600,'expiresAt':int((time.time()+3600)*1000),'mode':'PROXY','proxyFallbackAllowed':False,'assetType':'ORIGINAL'}
      elif path.endswith('/video/probe'):data={'status':'READY','strategy':'DIRECT','videoCodec':'vp8','audioCodec':'','durationSeconds':1.2}
      elif '/progress' in path:data=None
      elif path.startswith('/api/v1/uploads'):
        upload_headers.append((path,sent))
        data={'id':'u1','status':'COMPLETED' if path.endswith('/finalize') else 'UPLOADING','chunkSize':4,'chunkCount':1,'received':[],'fileId':'21' if path.endswith('/finalize') else None,'uploadMode':'PROXY'}
      elif path.endswith('/messages'):data={'items':[],'unreadCount':0}
      await reply(route,data)
    await context.route('**/*',api)
    await page.goto('http://127.0.0.1:3103/app/spaces/2')
    shade=page.locator('[data-private-lock]')
    await shade.wait_for(state='visible')
    await page.wait_for_timeout(150)
    await page.keyboard.type('correct');await page.keyboard.press('Enter')
    await shade.wait_for(state='detached')
    await page.locator('.filename[title="secret.webm"]').wait_for()
    await page.locator('.filename[title="secret.webm"]').dblclick()
    await page.locator('video').wait_for()
    await page.wait_for_function('document.querySelector("video")?.videoWidth>0')
    await shade.wait_for(state='visible',timeout=10000)
    assert await page.locator('video').count()==0,'private video survived lock'
    assert await page.get_by_text('secret.webm',exact=True).count()==0,'private metadata remained visible'
    await page.evaluate('document.querySelector("[data-private-lock]").remove()')
    await shade.wait_for(state='visible')
    await page.evaluate('''()=>{const e=document.querySelector('[data-private-lock]');e.style.cssText='display:none!important;opacity:0!important';e.hidden=true;e.inert=true;const app=document.getElementById('app');app.inert=false;app.style.filter='none'}''')
    await page.wait_for_function('''()=>{const e=document.querySelector('[data-private-lock]');return e&&getComputedStyle(e).display==='flex'&&getComputedStyle(e).opacity==='1'&&document.getElementById('app').inert&&getComputedStyle(document.getElementById('app')).filter.includes('blur')}''')
    await page.wait_for_timeout(100)
    await page.keyboard.type('correct');await page.keyboard.press('Enter')
    await shade.wait_for(state='detached')
    await page.locator('.filename[title="secret.webm"]').wait_for()
    await page.locator('input[type=file]').first.set_input_files({'name':'proof.txt','mimeType':'text/plain','buffer':b'test'})
    for _ in range(100):
      if any(path.endswith('/finalize') for path,_ in upload_headers):break
      await page.wait_for_timeout(100)
    assert any(path.endswith('/finalize') for path,_ in upload_headers),upload_headers
    assert all(value=='private-2' for _,value in upload_headers),upload_headers
    await page.locator('.filename[title="secret.webm"]').dblclick()
    await page.locator('video').wait_for()
    await page.wait_for_function('document.querySelector("video")?.videoWidth>0')
    assert ticket_headers==['private-1','private-2'],ticket_headers
    await shade.wait_for(state='visible',timeout=10000)
    await page.wait_for_timeout(100)
    await page.keyboard.press('Tab');await page.keyboard.press('Tab');await page.keyboard.press('Tab');await page.keyboard.press('Enter')
    await shade.wait_for(state='detached')
    assert '/app/spaces/1' in page.url,page.url
    assert await page.evaluate('!document.getElementById("app").inert')
    assert not errors,errors
    print('PASS: expiry closes video and clears private content; deleted/hidden shield rebuilds; re-unlock restores upload and video; leaving removes guard')
    await browser.close()
asyncio.run(main())
