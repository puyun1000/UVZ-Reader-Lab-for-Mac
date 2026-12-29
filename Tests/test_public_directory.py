"""Offline public-directory tests. Fixtures never leave this process group."""
import hashlib,io,json,subprocess,tempfile,zipfile
from pathlib import Path
from PIL import Image
exe=Path(__file__).resolve().parents[1]/'UVZ Reader Lab.app/Contents/MacOS/UVZReaderLab'
checks=[]
def verify(ok,name):
    assert ok,name
    checks.append(name)
with tempfile.TemporaryDirectory() as tmp:
    root=Path(tmp);book=root/'test.uvz';raw=root/'page.html'
    ss='12345678';dx='000000123456';isbn='9780306406157'
    image=io.BytesIO();Image.new('RGB',(64,90),'white').save(image,format='PNG')
    with zipfile.ZipFile(book,'w') as z:
        for p in ['cov001','fow001','!00001','000001','000002','000003','000004']:
            z.writestr(p+'.pdg',image.getvalue())
        z.writestr('BookInfo.dat',f'书名=样书\nSS号={ss}\nDX号={dx}\nISBN={isbn}')
    digest=hashlib.sha256(book.read_bytes()).digest()
    def page(body,ident=isbn,subject='123456',block='full'):
        info={'@type':'Book','name':'样书','url':f'https://book.douban.com/subject/{subject}/','isbn':ident}
        return f'<script type="application/ld+json">{json.dumps(info)}</script><div id="dir_123456_{block}">{body}</div>'
    def run(html,kind='ISBN',number=isbn,fail=False):
        raw.write_text(html)
        result=subprocess.run([exe,'--verify-public-directory',book,kind,number,'--fixture',raw],capture_output=True,text=True,timeout=25)
        if fail:return result.returncode==1 and bool(result.stderr)
        assert result.returncode==0,result.stderr
        return json.loads(result.stdout)
    src=page('序 /001<br/>目录 /001<br />第一章 起点 /001<br>第一节 本文 /001<br>小标题……002<br>后记 /004<br/> · · · <a href="#">收起</a>')
    a=run(src)
    verify(a['draft'] and a['count']==6,'预览加入编辑草稿')
    verify(a['levels']==[0,0,0,1,2,0],'章、节、子标题、后记')
    verify(a['pages']==[2,3,4,4,5,7],'前言目录正文分别从一开始')
    verify(run(src,'SS',ss)['text']==a['text'],'同册 SS')
    verify(run(src,'DX',dx)['text']==a['text'],'同册 DX 保留前导零')
    verify(run(src,'SS','87654321',True),'异册 SS 拒绝')
    verify(run(src,'DX','000000123457',True),'异册 DX 拒绝')
    verify(run(page('章 /001',ident='9780140328721'),fail=True),'异版 ISBN 拒绝')
    verify(run(page('章 /001',subject='999'),fail=True),'网页标识不一致拒绝')
    verify(run(page('章 /001<a href="#">更多</a>',block='short'),fail=True),'拒绝截断的目录')
    verify(run(page('<br/>'),fail=True),'空白目录拒绝')
    verify(run('<html>登录</html>',fail=True),'无身份网页拒绝')
    b=run(page('第一章 1949<br/>第二章 /900<br/>第三章 /003'))
    verify(b['text']=='第一章 1949\n第二章\n第三章\t3','标题年份和越界页不误作目标')
    verify(hashlib.sha256(book.read_bytes()).digest()==digest,'原书不变')
print(json.dumps(dict(passed=len(checks),checks=checks),ensure_ascii=False))
