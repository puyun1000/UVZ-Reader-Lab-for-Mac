"""Synthetic volumes, public edition records, and visible draft changes only."""
import hashlib, io, json, subprocess, tempfile, zipfile
from pathlib import Path
from urllib.parse import urlsplit,parse_qs
from PIL import Image

exe=Path(__file__).resolve().parents[1]/'UVZ Reader Lab.app/Contents/MacOS/UVZReaderLab'
checks=[]
def verify(value,label):
    assert value,label
    checks.append(label)

def run(*args,fail=False):
    p=subprocess.run([exe,*args],capture_output=True,text=True,timeout=25)
    if fail:
        assert p.returncode==1,p.stdout
        return p.stderr
    assert p.returncode==0,p.stderr
    return json.loads(p.stdout)

with tempfile.TemporaryDirectory() as tmp:
    d=Path(tmp)
    img=io.BytesIO()
    Image.new('RGB',(70,100),'white').save(img,format='PNG')
    book=d/'demo.uvz'
    raw=d/'input.txt'
    isbn='9780306406157'
    with zipfile.ZipFile(book,'w') as z:
        for i in ['cov001','fow001','000010','000011','000012','000013','000015']:
            z.writestr(i+'.pdg',img.getvalue())
        z.writestr('BookInfo.dat','书名=测试\nISBN='+isbn)
        z.writestr('BookContents.dat','上一册|00|1|0|6\n前言|01|1|0|4\n第一章|02|10|0|6\n同页|0201|10|0|6\n第二章|03|11|0|6\n第三章|04|12|0|6\n第四章|05|13|0|6\n論著選序|06|1|0|4')
    start=hashlib.sha256(book.read_bytes()).digest()

    def compare(data,fail=False):
        raw.write_text(data)
        return run('--verify-volume-review',book,raw,fail=fail)
    anchor='第一章\t10\n第二章\t11\n第三章\t12'
    a=compare('前言\t1\n'+anchor+'\n第四章\t15\n同页\t10')
    verify(a['corrected']==2 and a['pages']==[2,3,4,5,6,3],'分开校正前言和章首页')
    verify(a['restored'],'恢复原始预览')
    verify(a['structural']==1 and a['levels']==[0]*6,'层级差异不改原缩进')
    verify(len(a['sites'])==16 and all(urlsplit(u).scheme=='https' for u in a['sites']),'手动网站均使用 HTTPS')
    verify(all(any('test & + #' in t for v in parse_qs(urlsplit(u).query).values() for t in v) for u in a['sites']),'检索词特殊字符')
    a=compare('上一册\t1\n上级\t5\n\t第一章\t10\n第二章\t11\n第三章\t12')
    verify(a['outside']==2 and a['content'].startswith('上级\n\t第一章\t10'),'保留跨册父标题，排除前册')
    verify(a['restored'] and '上一册' not in a['content'],'分册预览可还原')
    verify(compare(anchor+'\n缺页\t14',True),'册内断号不当作册外条目')
    verify(compare(anchor+'\n页码重启\t1',True),'中途页码重启不排除')
    verify(compare('第一章\t10\n第二章\t11\n第四章\t15')['corrected']==0,'样本不足不修正')
    verify(compare(anchor+'\n第四章\t15\n第四章\t13')['corrected']==0,'同名重复不修正')
    a=compare('论著选序\t10\n'+anchor)
    verify(a['corrected']==1 and a['content'].startswith('论著选序\tfow1'),'繁简对照保留来稿标题')
    a=compare('前言页\t1\n'+anchor)
    verify(a['corrected']==1 and a['pages']==[2,3,4,5],'独立附属页名称与正文一分开')
    def record(mode,text,fail=False):
        raw.write_text(text)
        return run('--verify-public-directory',book,'ISBN',isbn,mode,raw,fail=fail)
    def edition(items,ident=isbn,key='/books/OL123M',fail=False):
        name='ISBN:'+isbn
        obj={name:dict(bib_key=name,details=dict(isbn_13=[ident],title='测试',key=key,table_of_contents=items))}
        return record('--edition',json.dumps(obj),fail)
    entries=[dict(title='Title',pagenum='iv'),dict(title='Chapter',pagenum='10'),
             dict(title='Child',level=1,pagenum='10'),dict(title='Restart',pagenum='1'),dict(title='Later',pagenum='11')]
    a=edition(entries)
    verify(a['levels']==[0,0,1,0,0] and a['draft'],'版本目录层级与同页子项')
    verify(a['text']=='Title\nChapter\t10\n\tChild\t10\nRestart\nLater','罗马数字和回退后仅标题')
    verify(edition(entries,ident='9780140328721',fail=True),'不同 ISBN 拒绝')
    verify(edition(entries,key='/books/OL123M?url=1',fail=True),'异常来源链接拒绝')
    verify(edition([],fail=True),'只有题录无目录')
    verify(edition([dict(title='x',level=2)],fail=True),'层级越界')
    verify(edition([dict(title='x\t11')],fail=True),'嵌入目标拒绝')
    pasted=record('--pasted','目录\n第一章 /10\n第一节……10\n第二章  11')
    verify(pasted['pages']==[3,3,4] and pasted['levels']==[0,1,0],'外部目录层级跳页')
    verify(record('--pasted','505 0# $a第一章 /10 -- 第二章 /11')['pages']==[3,4],'完整简单内容附注')
    for bad in ['856 40 $uhttps://example.org','505 1# $a部分内容','加入购物车\n章节 /10','出版信息 ISBN '+isbn]:
        verify(record('--pasted',bad,True),'拒绝不完整或混杂来源 '+bad[:3])
    def form(body,ss='12345678',fail=False):
        raw.write_text(json.dumps({'result':{'ssid':ss,'text':body}}))
        return run('--verify-ssid-form','12345678',raw,fail=fail)
    a=form('前言|01|1|0|4\n章|02|10|0|6\n节|0201|10|0|6')
    verify(a['payload']=={'ssid':'12345678'} and a['method']=='POST','公开表单只提交 SS')
    verify(a['text']=='前言\tfow1\n章\t10\n\t节\t10','五段返回保留类型与层级')
    verify(form('\ufeff第一章\t10\r\n\t节\t10')['text']=='第一章\t10\n\t节\t10','带签名的 TAB 目录')
    verify(form('第一章\t10',ss='87654321',fail=True),'拒绝返回另一册的结果')
    verify(form('  ',fail=True),'空白结果')
    verify(form('标题\t10\n\t\t层级断裂\t11',fail=True),'拒绝表单层级断裂')
    verify(hashlib.sha256(book.read_bytes()).digest()==start,'不改原书')
print(json.dumps(dict(passed=len(checks),checks=checks),ensure_ascii=False))
