"""Offline integration tests for the native data source and draft corrections."""
import hashlib,io,json,sqlite3,subprocess,tempfile,threading,zipfile
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
from pathlib import Path
from PIL import Image
exe=Path(__file__).resolve().parents[1]/'UVZ Reader Lab.app/Contents/MacOS/UVZReaderLab'
checks=[]
def verify(cond,name):
    assert cond,name
    checks.append(name)
def run(*args,fail=False):
    p=subprocess.run([exe,*map(str,args)],text=True,capture_output=True,timeout=40)
    if fail:
        assert p.returncode!=0,p.stdout[:120]
        return p.stderr
    assert p.returncode==0,p.stderr
    return json.loads(p.stdout)
with tempfile.TemporaryDirectory() as tmp:
    d=Path(tmp); book=d/'test.uvz'; db=d/'书 签.db';mapping=d/'m.csv';source=d/'shift.txt'
    img=io.BytesIO();Image.new('RGB',(60,90),'white').save(img,format='PNG')
    ss='12345678';dx='000000123456'
    payload=json.dumps([dict(c='第一章',p=1),dict(c='\t同页节',p='1'),dict(c='第二章',p=2),dict(c='第三章',p=3)])
    with zipfile.ZipFile(book,'w') as z:
        for name in ['cov001','fow001','000001','000002','000003','000004','att001','bac001']:
            z.writestr(name+'.pdg',img.getvalue())
        z.writestr('BookContents.dat','第一章|01|3|0|6\n第二章|02|4|0|6\n第三章|03|1|0|7')
        z.writestr('BookInfo.dat','书名=测试书')
    initial=hashlib.sha256(book.read_bytes()).digest()
    def store(kind='SS',value=ss,path=db,cross='-',fail=False):
        return run('--verify-bookmark-store',book,kind,value,path,cross,fail=fail)
    def reset(stmt,rows):
        if db.exists():db.unlink()
        with sqlite3.connect(db) as con:
            con.execute(stmt)
            con.executemany('insert into 读秀书签 values ('+','.join('?'*len(rows[0]))+')',rows)
        con.close()
    schema='create table 读秀书签(ssid integer,marklist text)'
    reset(schema,[(ss,payload)])
    before=db.read_bytes()
    r=store()
    verify(r['pages']==[3,3,4,5] and r['levels']==[0,1,0,0] and r['offset']==0,'本机 SS 读取、同页父子证据不足，保留原稿')
    verify(db.read_bytes()==before and not list(d.glob('*.db-*')),'只读且未建日志')
    reset(schema,[(ss,json.dumps([dict(c='第一章',p=1),dict(c='第二章',p=2),dict(c='第三章',p=3)]))])
    moved=store()
    verify(moved['pages']==[5,6,7] and moved['offset']==2,'独立章节证实偏移、跨入附录、还原再应用到草稿')
    reset(schema,[(ss,payload)])
    source.write_text('第一章\t1\n\t其他节\t1\n第二章\t2\n第三章\t3')
    verify(run('--verify-bookmark-shift',book,source,'2')['suggested'] is None,'同页上级不作为第三个独立偏移证据')
    verify('SS' in store('DX',dx,fail=True),'缺 DX 来源不擅自猜号')
    mapping.write_bytes(b'\xef\xbb\xbf'+(ss+','+dx+',title\r\n').encode())
    verify(store('DX',dx,db,mapping)['ss']==ss,'DX 前导零与带 BOM 对照表')
    mapping.write_text(ss+'\t'+dx+'\n22345678\t'+dx)
    verify('多个' in store('DX',dx,db,mapping,True),'对照表一号多册')
    reset('create table 读秀书签(ssid text,dxid text,marklist text)',[(ss,dx,payload)])
    verify(store('DX',dx)['ss']==ss,'本库 DX 查询')
    verify('没有匹配' in store('SS','87654321',fail=True),'未命中不复用旧结果')
    reset(schema,[(ss,payload),(ss,payload)])
    verify('多条' in store(fail=True),'拒绝多条同号记录')
    for data,error,name in [('[]','空目录','空结果'),('bad','c、p','异常响应'),
        ('[{"c":"标题","p":1,"ssid":"22222222"}]','SS','异册'),('[{"c":"标题","p":1,"level":2}]','层级','断级')]:
        reset(schema,[(ss,data)])
        verify(error in store(fail=True),'拒绝'+name)
    source.write_text('引言\tfow1\n第一章\t1\n\t小节\t@4\n第二章\t2\n分组\n第三章\t3\n尾\tatt1')
    a=run('--verify-bookmark-shift',book,source,'2')
    verify(a['suggested']==2 and a['text']=='引言\tfow1\n第一章\t3\n\t小节\t@4\n第二章\t4\n分组\n第三章\tatt1\n尾\tatt1','保留分组、显式定位及附属页')
    verify('范围' in run('--verify-bookmark-shift',book,source,'4',fail=True),'越界整体拒绝')
    source.write_text('第一章\t1\n第二章\t2\n第三章\t4')
    verify(run('--verify-bookmark-shift',book,source,'-1')['suggested'] is None,'分段偏移不推荐统一修正')
    source.write_text('第一章\t1\n第二章\t2')
    verify(run('--verify-bookmark-shift',book,source,'1')['suggested'] is None,'两个同名项证据不足')
    class Handler(BaseHTTPRequestHandler):
        log_message=lambda *_:None
        def do_GET(self):
            self.server.paths.append(self.path)
            self.send_response(self.server.response)
            if self.server.response==302:self.send_header('Location','/elsewhere')
            self.end_headers()
            self.wfile.write(getattr(self.server,"xml",payload).encode())
    with ThreadingHTTPServer(('127.0.0.1',0),Handler) as http:
        http.paths=[];http.response=200
        threading.Thread(target=http.serve_forever,daemon=True).start()
        url='http://127.0.0.1:'+str(http.server_port)
        mapping.write_text(ss+','+dx)
        verify(store(path=url)==r and store('DX',dx,url+'/bookmark',mapping)==r,'本机 HTTP 两种输入与 SQLite 结果相同')
        for code,error in [(302,'跳转'),(403,'授权'),(404,'未找到'),(503,'暂不可用')]:
            http.response=code
            verify(error in store(path=url,fail=True),'正确处理 HTTP '+str(code))
        verify(http.paths==['/bookmark/'+ss]*6,'请求仅含 SS，未跟随重定向')
        http.paths.clear();http.response=200
        template=url+'/tree/'
        tree=(f'<Catalog SSID="{ss}" DXNumber="{dx}">'
              '<Item id="1" Caption="前言" PageNumber="1" PageType="4"/>'
              '<Item id="2" Caption="正文" PageNumber="1"/>'
              '<Item id="2-1" Caption="同页" PageNumber="1"/>'
              '<Item id="2-1-1" Caption="末页" PageNumber="3"/></Catalog>')
        http.xml=tree
        lookup=store('DX',dx,template+'{DX}')
        verify(lookup['ss']==ss and lookup['levels']==[0,0,1,2] and lookup['pages']==[2,3,3,5],'DX 直接核号、同页父子与附属页')
        verify(store(path=template+'{SS}')==lookup,'SS 与 DX 返回同一原生树')
        verify(http.paths==['/tree/'+dx,'/tree/'+ss],'每次仅提交一个所选编号，保留前导零')
        for bad,name in [(tree.replace(ss,'22222222'),'冲突 SS'),(tree.replace(dx,'000000222222'),'错误 DX'),
                         (tree.replace(' DXNumber=', ' other='),'缺 DX'),(tree.replace(' SSID=',' other='),'缺 SS'),
                         (tree.replace('2-1-1','2-2-1'),'断层'),('<!DOCTYPE doc>'+tree,'文档声明')]:
            http.xml=bad
            verify(bool(store('DX',dx,template+'{DX}',mapping,True)),'拒绝 XML '+name)
        http.xml=tree.replace('Caption="正文" PageNumber="1"/>','Caption="正文" PageNumber="1">').replace('id="2-1"','id="38"').replace('Caption="同页" PageNumber="1"/>','Caption="同页" PageNumber="1">').replace('id="2-1-1"','id="39"').replace('</Catalog>','</Item></Item></Catalog>')
        verify(store(path=template+'?ssid={SS}')==lookup,'原生嵌套节点与 SS 参数')
        verify(store('DX',dx,template+'?dxNumber={DX}')==lookup,'DX 参数保留前导零与完整嵌套')
        verify(http.paths[-2:]==['/tree/?ssid='+ss,'/tree/?dxNumber='+dx],'查询只含本次书号')
        graded=tree.replace('id="1"', 'Grade="01" InsertPage="0"').replace('id="2"', 'Grade="02" InsertPage="0"').replace('id="2-1"', 'Grade="0201" InsertPage="0"').replace('id="2-1-1"', 'Grade="020101" InsertPage="0"')
        http.xml=graded
        verify(store(path=template+'?ssid={SS}')==lookup,'Grade 层级与附属页不依赖 InsertPage')
        verify(store('DX',dx,template+'?dxNumber={DX}')==lookup,'DX 同册确认及多级 Grade 路径')
        http.xml=graded.replace('Grade="020101"','Grade="030101"')
        verify(bool(store(path=template+'{SS}',fail=True)),'拒绝缺失父项的 Grade 路径')
        http.xml=tree
        sent=len(http.paths)
        for address in ['{DX}','{SS}/{SS}','{SS}?a=1','{DX}/foo','?ssid={DX}','?token=test&ssid={SS}','?ssid={SS}&ssid={SS}']:
            verify(bool(store(path=template+address,fail=True)),'拒绝地址或编号类型 '+address)
        verify(len(http.paths)==sent,'地址异常不发请求')
        http.shutdown()
    source.write_text("第一章\t3\n第二章\t4\n第三章\t1")
    linked=run('--review-number-directory',book,source)
    verify(linked['auxiliary']==1 and linked['text'].endswith('att1') and linked['matched']==3,'附录第 1 页不与正文第 1 页混用')
    source.write_text("第一章\t3\n\t第二章\t4\n第三章\tatt1")
    linked=run('--review-number-directory',book,source)
    verify(linked['levels']==1 and linked['matched']==3,'同册目标完整时按原目录重建层级')
    source.write_text("第一章\t3\n\t第二章\t4\n第三章\t1\n第三章\t1")
    linked=run('--review-number-directory',book,source)
    verify(linked['levels']==0 and linked['auxiliary']==0,'相同标题不强行匹配')
    source.write_text("第一章\t3\n第二章\t4\n第三章\t@7")
    exact=run('--verify-bookmark-shift',book,source,'0')
    verify(exact['matched']==3 and '跳页逐项一致' in exact['summary'],'逐项比较题名、层级与物理跳页')
    source.write_text("第一章\t3\n\t第二章\t4\n第三章\t@7")
    different=run('--verify-bookmark-shift',book,source,'0')
    verify(different['matched']==2 and '第 2 行' in different['summary'],'同名同页但不同父子层级须核对')
    unmarked=d/'no-toc.uvz'
    with zipfile.ZipFile(unmarked,'w') as z:
        for name in ['cov001','fow001','000001','000002']:
            z.writestr(name+'.pdg',img.getvalue())
    source.write_text("\n书序 张三\t1\n\n第一章\t1\n\t同页子目\t1\n第二章\t2")
    fixed=run('--verify-volume-review',unmarked,source)
    verify(fixed['pages']==[2,3,3,4] and fixed['restored'] and fixed['corrected']==1,'无原目录时序与正文同号只修正序')
    for a,b,why in [('第一章\t1','第二章\t1','普通同页条目'),('前言\t1','\t子目\t1','同页父子'),('序言\t@3','正文\t1','指定物理页'),('序言\t正文1','正文\t1','指定正文类型')]:
        source.write_text(a+'\n'+b)
        verify(run('--verify-volume-review',unmarked,source)['corrected']==0,why+'不建议改动')
    other=d/'ref.uvz'
    with zipfile.ZipFile(other,'w') as z:
        for n in range(1,7):z.writestr('%06d.pdg'%n,img.getvalue())
        z.writestr('BookContents.dat','\n'.join('圖書目錄%d|%02d|%d|0|6'%(n,n,n) for n in range(1,7)).encode('gb18030'))
    for title,warning in [('其他书名',True),('图书目录',False)]:
        source.write_text('\n'.join('%s%d\t%d'%(title,n,n) for n in range(1,7)))
        verify(run('--verify-bookmark-shift',other,source,'0')['differentBook']==warning,'异书提示与繁简核对 '+title)
    verify(hashlib.sha256(book.read_bytes()).digest()==initial,'原书未改动')
    result=run('--verify-bookmark-shift',other,source,'0')
    verify(result['matched']==0 and '6 项繁简转换后同名' in result['summary'],'繁简同名不增加原文一致数')
    source.write_text(source.read_text().replace('图书目录4\t4','图书目录4\t5'))
    result=run('--verify-bookmark-shift',other,source,'0')
    verify('5 项繁简转换后同名' in result['summary'] and '第 4 行' in result['summary'],'繁简同名不能掩盖错页')
    sample=d/'review.uvz'
    with zipfile.ZipFile(sample,'w') as z:
        for n in ['cov001','bok001','fow001','att001','bac001']+['%06d'%i for i in range(1,12)]:
            z.writestr(n+'.pdg',img.getvalue())
        z.writestr('bookcontents.dat','\n'.join('章节%d|%02d|%d|0|6'%(j,j,p) for j,p in enumerate([2,3,4,8,9,10],1)))
    def reconcile(lines,volume=sample):
        source.write_text('\n'.join(lines))
        return run('--review-number-directory',volume,source)
    raw=['章节%d\t%d'%(j,p) for j,p in enumerate([1,2,3,6,7,8],1)]
    result=reconcile(raw)
    verify(result['offsets']==6 and result['sections']==2 and result['matched']==6,'连续唯一锚点的两段偏移分别应用')
    verify(reconcile(raw[:2])['offsets']==0,'两处锚点不足以推移')
    verify(reconcile([raw[0],raw[1],'未匹配\t3']+raw[3:])['offsets']==3,'不可跨越缺项外推')
    verify(reconcile([raw[0],raw[1],'章节3\t@3'])['offsets']==0,'明确物理目标不偏移')
    verify(reconcile([raw[0],raw[1],raw[2],raw[1]])['offsets']==0,'重复标题不参与分段推移')
    edges=reconcile(['封面\t1','扉页\t1','前言页\t1','普通正文\t1','附录页\t1','封底\t1'])
    verify(edges['auxiliary']==5 and '前言页\tfow1' in edges['text'] and '附录页\tatt1' in edges['text'],'首尾附属页按确切页类映射')
    verify(reconcile(['普通正文\t1','前言页\t1','普通正文\t2'])['auxiliary']==0,'正文中同名附页不猜测')
    special=d/'pipe.uvz'
    with zipfile.ZipFile(special,'w') as z:
        for i in range(1,4):z.writestr('%06d.pdg'%i,img.getvalue())
        z.writestr('bookcontents.dat','附录一|古代|01|2|0|6|\r\n附录二|校记|0101|3|0|6'.encode())
    verify(reconcile(['附录一｜古代\t2','附录二｜校记\t3'],special)['matched']==2,'标题内竖线与末尾空分隔符保留正确页号及层级')
print(json.dumps(dict(passed=len(checks),checks=checks),ensure_ascii=False))
