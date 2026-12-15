"""UI regression with isolated API fixtures; never connects to a real account.
Start `pnpm --filter @cloud/mobile dev`, then run this file from the repo root.
"""
import json, os, re
from pathlib import Path
from urllib.parse import urlparse, parse_qs
from playwright.sync_api import sync_playwright, expect

BASE=os.environ.get('MOONLIGHT_MOBILE_URL','http://127.0.0.1:3002/m')
ROOT=Path(__file__).resolve().parents[4]
OUT=ROOT/'test-results/mobile-moonlight'
OUT.mkdir(parents=True,exist_ok=True)
NOW='2026-12-03T09:20:00Z'
SPACES=[dict(id='1',name='挽月空间',kind='PERSONAL',role='OWNER',privateEnabled=False,color='#547ee8',sortOrder=0)]
NODES=[dict(id=str(i),spaceId='1',parentId='0',name=name,nodeType=kind,size=size,mimeType=mime,currentVersionId=str(i),revision=1,updatedAt=NOW,hidden=False) for i,name,kind,size,mime in [
  (2,'旅行相册','FOLDER',0,None),(3,'初夏的湖畔.jpg','FILE',3600000,'image/jpeg'),(4,'产品设计说明.pdf','FILE',2300000,'application/pdf'),(5,'生活片段.mp4','FILE',28400000,'video/mp4'),(6,'旅行打包.zip','FILE',16800000,'application/zip'),(7,'项目配置.json','FILE',8200,'application/json')]]
requests=[]
unknown=[]
def api(route):
    req=route.request;u=urlparse(req.url);path=u.path;params=parse_qs(u.query)
    requests.append(dict(method=req.method,path=path))
    if path.endswith('/events'):return route.fulfill(content_type='text/event-stream',body=': fixture\n\n')
    if path.endswith('/thumbnail') and re.search('/nodes/(3|5)/',path):
        return route.fulfill(content_type='image/png',body=(Path(__file__).parent/'fixtures/moonlight-lake.png').read_bytes())
    if path.endswith('/thumbnail'):return route.fulfill(status=204)
    data=[]
    if path.endswith('/site-config'):data=dict(siteName='挽月云盘',allowRegister=True)
    elif path=='/api/v1/me':data=dict(id='1',displayName='挽月',avatarUrl=None,usedBytes=12600000000,quotaBytes=100000000000,admin=True)
    elif path.endswith('/preferences'):data=dict(theme='light',density='comfortable',fileView='grid',fileSort='updatedAt',defaultSpaceId='1')
    elif path.endswith('/version-policy'):data=dict(maxVersions=20,systemMaxVersions=50)
    elif path.endswith('/sessions'):data=[dict(id='1',deviceName='挽月云盘 · iPhone',clientType='IOS',current=True,lastUsedAt=NOW,createdAt=NOW,ipAddress='127.0.0.1'),dict(id='2',deviceName='Windows · Chrome',clientType='WEB',current=False,lastUsedAt=NOW,createdAt=NOW,ipAddress='127.0.0.1')]
    elif path=='/api/v1/spaces':data=SPACES
    elif path.endswith('/stats'):data=dict(folders=1,files=5,categories={'IMAGE':1,'VIDEO':1,'DOCUMENT':1,'ARCHIVE':1,'OTHER':1})
    elif path.endswith('/ancestors'):data=[NODES[0]]
    elif path.endswith('/folders') and req.method=='POST':
        payload=req.post_data_json;data={**NODES[0],'id':'20','name':payload['name'],'parentId':payload.get('parentId','0')};NODES.append(data)
    elif path.endswith('/nodes'):
        if req.method=='POST':
            payload=req.post_data_json; data={**NODES[0],'id':'20','name':payload['name'],'parentId':payload.get('parentId','0')};NODES.append(data)
        else:
            items=[n for n in NODES if n['parentId']==params.get('parentId',['0'])[0]]
            if params.get('favorites')==['true']:items=[]
            category=params.get('category',['ALL'])[0]
            if category=='IMAGE':items=[n for n in items if n['mimeType']=='image/jpeg']
            data=dict(items=items,total=len(items),hasMore=False,page=1,pageSize=100)
    elif path.endswith('/favorites'):data=dict(items=[NODES[2]],total=1,hasMore=False)
    elif path.endswith('/quick-access'):data=[]
    elif path.endswith('/recent'):data=[{**n,'spaceName':'挽月空间','accessedAt':NOW} for n in NODES[1:4]]
    elif path.endswith('/messages'):data=dict(items=[],unreadCount=0)
    elif path.endswith('/uploads'):data=[]
    elif path.endswith('/media/timeline'):data=dict(items=[{**NODES[1],'spaceName':'挽月空间','mediaType':'IMAGE','takenAt':NOW,'dateGroup':'2026-12-03','livePhoto':False} for i in range(1)],total=1,hasMore=False)
    elif path.endswith('/private/overview'):return route.fulfill(status=423,json=dict(code=423,msg='请验证身份'))
    elif path.endswith('/trash'):data=dict(items=[],total=0,hasMore=False)
    elif path.endswith('/admin/stats'):data=dict(users=1,files=1185,usedBytes=12600000000)
    elif path.endswith('/search'):data=dict(items=[{**NODES[2],'spaceName':'挽月空间'}],total=1,hasMore=False)
    elif path.endswith('/share-links') and req.method=='POST':data=dict(id='100',token='fixture-token',expiresAt='2026-12-10T09:20:00Z',allowDownload=True)
    elif path.endswith('/versions'):data=[dict(id='1',versionNo=1,size=3600000,createdAt=NOW,current=True)]
    elif path.endswith('/nodes/3') and req.method=='PUT':data=None
    elif path.endswith('/shares/invitations') or path.endswith('/shares/with-me') or path.endswith('/shares/by-me') or path.endswith('/share-links'):data=[]
    elif req.method not in ['GET','HEAD']:data=None
    else:unknown.append(path)
    route.fulfill(json=dict(code=0,data=data))

results=[]
with sync_playwright() as p:
    browser=p.chromium.launch(channel='msedge',headless=True)
    ctx=browser.new_context(viewport=dict(width=390,height=844),device_scale_factor=2,is_mobile=True,has_touch=True)
    ctx.add_init_script("if(!sessionStorage.getItem('fixture-guest'))sessionStorage.setItem('cloudlane.accessToken','fixture');localStorage.setItem('cloudlane.pwa.dismissed','1');if(!localStorage.getItem('cloudlane.theme'))localStorage.setItem('cloudlane.theme',JSON.stringify({mode:'light',accent:'blue'}))")
    ctx.route('**/api/v1/**',api)
    page=ctx.new_page();page.set_default_timeout(10000)
    errors=[];page.on('pageerror',lambda e:errors.append(str(e)))
    def goto(path):
        page.goto(BASE+path);page.wait_for_load_state('networkidle');page.wait_for_timeout(360)
    def shot(name):
        page.wait_for_timeout(360)
        page.screenshot(path=str(OUT/(name+'.png')))
    def check(name,fn):
        try:fn();results.append(dict(name=name,passed=True));print('PASS '+name,flush=True)
        except Exception as e:
            shot('failure-'+str(len(results)));results.append(dict(name=name,passed=False,error=str(e)));print('FAIL '+name+' '+str(e)[:220],flush=True)
    def home():
        goto('/home');expect(page.get_by_role('heading',name=re.compile('挽月'))).to_be_visible();expect(page.locator('.m-home-hero-art')).to_be_visible();shot('home')
        expect(page.get_by_role('heading',name='快捷访问')).to_have_count(0)
        expect(page.get_by_role('heading',name='我的收藏')).to_have_count(0)
        page.get_by_role('button',name='查看全部').click()
        expect(page.get_by_role('heading',name='历史浏览')).to_be_visible()
        expect(page.get_by_text('初夏的湖畔.jpg',exact=True)).to_be_visible()
        goto('/me')
        page.get_by_role('button',name='我的收藏').click()
        expect(page.get_by_role('heading',name='我的收藏')).to_be_visible()
        expect(page.get_by_text('产品设计说明.pdf',exact=True)).to_be_visible()
    check('home history and profile favorites',home)
    def files():
        goto('/files/1');expect(page.get_by_role('button',name='旅行相册',exact=True)).to_be_visible()
        if page.get_by_role('button',name='切换网格视图').count():page.get_by_role('button',name='切换网格视图').click()
        shot('files-grid')
        assert page.locator('.file-grid-card').count()==6
        page.get_by_role('button',name='切换列表视图').click();expect(page.locator('.ios-file-list')).to_be_visible();shot('files-list')
        page.get_by_role('button',name='旅行相册',exact=True).click();expect(page.locator('nav[aria-label="目录路径"]')).to_be_visible()
        page.get_by_role('button',name='返回上一级',exact=True).click();expect(page.get_by_role('button',name='初夏的湖畔.jpg',exact=True)).to_be_visible()
        page.get_by_role('button',name='多选',exact=True).click();expect(page.get_by_text('已选 0 项',exact=True)).to_be_visible()
        page.get_by_role('button',name='全选',exact=True).click();expect(page.get_by_text('已选 6 项',exact=True)).to_be_visible();shot('files-select')
    check('file views, breadcrumb and multiselect',files)
    def menu():
        goto('/files/1');page.get_by_role('button',name='更多操作').first.click();expect(page.get_by_role('dialog').filter(has_text='初夏')).to_be_visible();shot('file-menu')
    # Switch to list explicitly before opening its existing more-actions control.
    def menu_flow():
        goto('/files/1')
        if page.get_by_role('button',name='切换列表视图').count():page.get_by_role('button',name='切换列表视图').click()
        page.get_by_role('button',name='初夏的湖畔.jpg',exact=True).get_by_role('button',name='更多操作').click()
        expect(page.locator('.m-action-shortcuts')).to_be_visible();shot('file-menu')
        page.get_by_role('button',name='分享',exact=True).click();expect(page.get_by_role('button',name='生成分享链接与二维码')).to_be_visible();shot('share-create')
        page.get_by_role('button',name='生成分享链接与二维码').click();expect(page.get_by_alt_text('分享二维码')).to_be_visible();shot('share-success')
    check('file action sheet and real share request',menu_flow)
    def create():
        goto('/files/1');page.get_by_role('button',name='新建或上传',exact=True).click();shot('upload-menu');page.get_by_role('button',name='新建文件夹',exact=True).click()
        dialog=page.get_by_role('dialog').filter(has_text='新建文件夹');dialog.locator('input').fill('月光测试目录');dialog.get_by_role('button',name=re.compile('创建|确定')).click();expect(page.get_by_role('button',name='月光测试目录',exact=True)).to_be_visible()
    check('create folder retains existing API integration',create)
    def backup():
        goto('/settings/photo-backup');page.get_by_role('button',name=re.compile('备份策略')).click();expect(page.get_by_role('dialog',name='备份策略')).to_be_visible();shot('backup-policy')
        page.get_by_role('button',name=re.compile('跳过同名')).click();page.get_by_role('button',name='完成',exact=True).click();expect(page.get_by_role('button',name=re.compile('备份策略.*跳过同名'))).to_be_visible()
        page.get_by_role('button',name=re.compile('需要备份的相册')).click();expect(page.get_by_role('dialog',name='选择备份相册')).to_be_visible();shot('backup-albums')
    check('backup policies reuse existing persisted settings',backup)
    def security():
        goto('/settings/security');page.get_by_role('button',name=re.compile('修改登录密码.*定期更新')).click()
        dialog=page.get_by_role('dialog',name='修改登录密码');expect(dialog).to_be_visible();shot('change-password')
        dialog.get_by_label('当前密码',exact=True).fill('current-password')
        dialog.get_by_label('新密码',exact=True).fill('new-password-123')
        dialog.get_by_label('确认新密码',exact=True).fill('different-password')
        dialog.get_by_role('button',name='更新密码',exact=True).click();expect(page.get_by_text('两次输入的新密码不一致',exact=True)).to_be_visible()
        assert not any(r['path'].endswith('/me/password') for r in requests)
        dialog.get_by_role('button',name='关闭',exact=True).click();page.get_by_role('button',name=re.compile('登录设备.*台设备')).click()
        expect(page.get_by_text('Windows · Chrome',exact=True)).to_be_visible();shot('devices')
    check('security subpanels preserve validation and device management',security)
    def appearance():
        goto('/settings/appearance');page.get_by_role('button',name='静夜 · 深色').click();expect(page.locator('html')).to_have_class(re.compile('dark'));shot('appearance-dark')
        page.get_by_role('button',name=re.compile('紫罗兰')).click();assert page.locator('html').evaluate("el=>el.style.getPropertyValue('--primary')")=='#a78bfa'
        goto('/home');shot('home-dark');page.get_by_role('button',name='个人资料').click();expect(page.get_by_role('heading',name='个人资料',exact=True)).to_be_visible()
    check('dark theme, accent persistence and profile route',appearance)
    goto('/settings/appearance');page.get_by_role('button',name='月光 · 浅色').click()
    # Representative real pages, plus all existing setting routes, at narrow/wide widths.
    routes=['/recent','/favorites','/home','/files/1','/photos','/shared','/me','/settings','/settings/profile','/settings/security','/settings/appearance','/settings/files','/settings/network','/settings/cache','/settings/photo-backup','/search','/tasks','/messages','/private','/trash','/offline','/tools/doc-scan','/settings/server','/admin-overview']
    for width in [360,430]:
        page.set_viewport_size(dict(width=width,height=844))
        for path in routes:
            def visit(path=path,width=width):
                goto(path)
                expect(page.locator('.ios-page')).to_be_visible()
                assert not page.evaluate('document.documentElement.scrollWidth>innerWidth+1')
                assert not page.locator('img').evaluate_all('(els)=>els.some(i=>i.getBoundingClientRect().width && (!i.complete || !i.naturalWidth))')
                shot(str(width)+'-'+path.strip('/').replace('/','-'))
            check(str(width)+' '+path,visit)
    # Guest forms must still validate and navigation must work with no stored session.
    page.evaluate("sessionStorage.clear();sessionStorage.setItem('fixture-guest','1')")
    goto('/auth/login');shot('login')
    def login():
        page.get_by_role('button',name='登录',exact=True).click();expect(page.get_by_text('邮箱不能为空',exact=True)).to_be_visible()
    check('login form validation',login)
    for path in ['/auth/register','/auth/forgot-password']:
        check('guest '+path,lambda path=path:goto(path))
    report=dict(results=results,passed=sum(r['passed'] for r in results),failed=sum(not r['passed'] for r in results),pageErrors=errors,unmappedFixtureReads=sorted(set(unknown)),requests=requests)
    (OUT/'results.json').write_text(json.dumps(report,ensure_ascii=False,indent=2),encoding='utf8')
    browser.close()
    assert not report['failed'] and not errors,json.dumps(dict(failed=report['failed'],errors=errors),ensure_ascii=False)
