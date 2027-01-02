"""Exercise the same AppKit preview, correction, editor and save as 补书签."""
import hashlib
import sqlite3
import threading
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
import io
import json
import subprocess
import tempfile
import zipfile
from pathlib import Path

from PIL import Image
from reportlab.pdfgen.canvas import Canvas

app=Path(__file__).resolve().parents[1]/'UVZ Reader Lab.app/Contents/MacOS/UVZReaderLab'
checks=json.loads(subprocess.check_output([app,'--verify-reader-tree'],timeout=30))['checks']
assert len(checks)==5
def check(value,name):
    assert value,name
    checks.append(name)

with tempfile.TemporaryDirectory() as td:
    root=Path(td)
    book=root/'test.pdf'
    c=Canvas(str(book),pagesize=(440,640))
    for i in range(12):
        if i==1:
            c.setFont('Helvetica-Bold',30)
            c.drawString(38,355,'History of Printing')
        else:
            c.drawString(32,512,f'Page {i+1}')
        c.showPage()
    c.save()
    zbook=root/'test_12345678.uvz'
    with zipfile.ZipFile(zbook,'w') as z:
        im=io.BytesIO()
        Image.new('RGB',(480,720),'ivory').save(im,'PNG')
        for name in ['cov001','fow001','!00001','000001','000002','000003','bac001']:
            z.writestr(name+'.pdg',im.getvalue())
        z.writestr('BookInfo.dat','书名=目录校验\nSS号=12345678\nDX号=000000123456')
        z.writestr('BookContents.dat','旧章|01|1|0|6')
    def verify(source,content,identifier='12345678',failure=False,options=()):
        text=root/'entry.txt'
        if content.startswith(('--database=','--endpoint=')):
            text=content
        else:
            text.write_text(content)
        digest=hashlib.sha256(source.read_bytes()).digest()
        p=subprocess.run([app,'--verify-native-workflow',source,identifier,text,*options],capture_output=True,timeout=60)
        check(digest==hashlib.sha256(source.read_bytes()).digest(),'原件保持不变 '+source.suffix)
        if failure:
            check(p.returncode!=0 and '不一致' in p.stderr.decode(),'不同书号不得写入草稿')
            return
        check(p.returncode==0,p.stderr.decode()[-120:] if p.returncode else '保存回读通过 '+source.suffix)
        v=json.loads(p.stdout)
        check(v['stored'] and v['width']>320 and v['height']>250,'预览与书签并列')
        return v
    pdf=verify(book,'第一章 绪论……１\n第一节 源流\t1\n第二节 资料\t\t３\n第二章 图例\t6\n第一节 图片\t888',options=['--check-indent'])
    check(pdf['fixed'] and pdf['pages']==[1,1,3,6,12],'定位越界后只修改所选目标，保留同页父子')
    check(pdf['levels']==[0,1,1,0,1] and pdf['titles'][0]=='第一章 绪论','平级稿识别章节与页码分隔符')
    shifted=verify(book,'正文偏移演练\t1\n\t同页标题\t1\n附页\t@2\n末章\t7',options=['--base=4'])
    check(shifted['pages']==[4,4,2,10],'设正文首页，固定物理目标保持原位')
    uvz=verify(zbook,'序\tfow1\n第一章 2020\t1\n\t第一节 1.1\t1\n\t\t注释\t@5\n封底\tbac1')
    check(uvz['levels']==[0,0,1,2,0] and uvz['pages']==[2,4,4,5,7],'原生三层、附页及物理定位')
    check(len(uvz['titles'])==5 and uvz['titles'][1]=='第一章 2020' and uvz['titles'][2]=='第一节 1.1','替换旧目录且不误拆标题中的数字')
    check(pdf['shared']==[0] and uvz['shared']==[1],'合法父子同页提示核对，保留两条独立跳转')
    levels=[0,1,2,2,0,1,2]
    grouped=verify(book,'上编 2020\n\t第一章\n\t\t第一节\t1\n\t\t第二节\t3\n下编\t4\n\t第三章\t4\n\t\t末节\t5',options=['--base=4'])
    check(grouped['pages']==[0,0,4,6,7,7,8] and grouped['levels']==levels and grouped['shared']==[4],'两级无目标父项不借子目页码，不跟随正文偏移')
    bridge=verify(book,'History of Printing\t4\n\tPart A\n\t\tMovable Type\t4\nNext chapter\t7',options=['--check-parent'])
    check(bridge['shared']==[0] and bridge['pages']==[2,0,4,7],'跨过无目标分组核对首个子目，仅调上级落点')
    sibling=verify(zbook,'上编\t1\n\t分组\n\t\t原页\t2\n下编\t1')
    check(not sibling['shared'],'无目标分组不能跨到下一编寻找同页项')
    cleared=verify(zbook,'无页码上编\t1\n\t章首\t1\n下编\t2',options=['--clear-parent'])
    check(cleared['pages']==[0,4,5] and cleared['levels']==[0,1,0],'可单独清除误填的上级跳转')
    suggested=verify(book,'History of Printing\t4\n\tMovable Type\t4\nNext chapter\t7',options=['--check-parent'])
    check(suggested['shared']==[0] and suggested['pages']==[2,4,7],'原书上级标题在子目前两页，确认后仅修正上级')
    db=root/'catalog.sqlite'
    with sqlite3.connect(db) as con:
        con.execute('CREATE TABLE 读秀书签(ssid integer,marklist text)')
        con.execute('INSERT INTO 读秀书签 VALUES (?,?)',(12345678,json.dumps([dict(c='上编 2020'),dict(c='卷一',p=None,level=1),dict(c='开篇',p=1,level=2),dict(c='下编',p=2),dict(c='末章',p=2,level=1)])))
    con.close()
    native=verify(zbook,'--database='+str(db))
    check(native['pages']==[0,0,4,5,5] and native['levels']==[0,1,2,0,1] and native['shared']==[3],'本机库 SS 直取、分组与同页提示、UVZ 回读')
    with sqlite3.connect(db) as flat:
        flat.execute('UPDATE 读秀书签 SET marklist=?',(json.dumps([dict(c='第一章',p=1),dict(c='第一节',p=2)]),))
    sameLevel=verify(zbook,'--database='+str(db))
    check(sameLevel['levels']==[0,0] and sameLevel['pages']==[4,5],'明确的原生单层目录不被整理排版擅自降级')
    paths=[]
    class Handler(BaseHTTPRequestHandler):
        def log_message(self,*args):pass
        def do_GET(self):
            paths.append(self.path)
            self.send_response(200)
            self.send_header('Content-Type','application/xml')
            self.end_headers()
            self.wfile.write(('<Catalog SSID="12345678" DXNumber="000000123456">'
                              '<Item id="1" Caption="上编 2020"/><Item id="1-1" Caption="第一章" PageNumber=""/>'
                              '<Item id="1-1-1" Caption="第一节" PageNumber="1"/><Item id="2" Caption="下编" PageNumber="2"/>'
                              '<Item id="2-1" Caption="末章" PageNumber="3"/></Catalog>').encode())
    with ThreadingHTTPServer(('127.0.0.1',0),Handler) as server:
        threading.Thread(target=server.serve_forever,daemon=True).start()
        try:
            for kind in ['SS','DX']:
                v=verify(zbook,'--endpoint=http://127.0.0.1:'+str(server.server_port)+'/tree/{'+kind+'}')
                check(v['pages']==[0,0,4,5,6] and v['levels']==[0,1,2,0,1] and v['shared']==[],kind+' 授权 XML 回环，保留分组与不同页父子')
            check(paths==['/tree/12345678','/tree/000000123456'],'仅按选定编号各请求一次')
        finally:server.shutdown()
    verify(zbook,'错误目录\t1','87654321',True)
print(json.dumps(dict(passed=len(checks),checks=checks),ensure_ascii=False))
