"""Offline single-edition checks using wholly synthetic pages."""
import io,hashlib,json,subprocess,tempfile,zipfile
from pathlib import Path
from PIL import Image
exe=Path(__file__).resolve().parents[1]/'UVZ Reader Lab.app/Contents/MacOS/UVZReaderLab'
checks=[]
def check(value,what):
    assert value,what
    checks.append(what)
def run(*args,fail=False):
    p=subprocess.run([exe,*args],capture_output=True,text=True,timeout=20)
    if fail:return p.returncode==1 and bool(p.stderr)
    assert p.returncode==0,p.stderr
    return json.loads(p.stdout)
with tempfile.TemporaryDirectory() as tmp:
    d=Path(tmp);raw=d/'source';fields=d/'local.json';book=d/'test.uvz'
    isbn='9780306406157'
    def google(code=isbn,title='测&#35797;样本',local='测试样本',fail=False):
        rows={'Title':title,'ISBN':code,'Author':'作者甲','Length':'120 pages','Publisher':'Test Press, 2018'}
        raw.write_text('ISBN:'+isbn+''.join(f'<tr class="metadata_row"><td class="metadata_label">{k}</td><td class="metadata_value"><span dir=ltr>{v}</span></td></tr>' for k,v in rows.items()))
        fields.write_text(json.dumps({'书名':local,'ISBN':isbn,'出版日期':'2018.03'}))
        return run('--verify-edition',isbn,raw,fields,fail=fail)
    a=google()
    check(a['record']['书名']=='测试样本' and a['matches']==1,'数字实体与同册核实')
    check('页数' not in a['values'] and a['record']['页数']=='120','单一来源页数不采用')
    check('出版社' not in a['values'],'中文书不自动采用外文社名')
    check(google(code='0306406152, '+isbn)['matches']==1,'十位十三位同版')
    check(google(code='9780140328721',fail=True),'查询词不代替真实版本号')
    check(google(code=isbn+', 9780140328721',fail=True),'同时列出不同版本拒绝')
    check(google(local='另一本书')['matches']==0,'本地题名不符不采用')
    a=google(title='测试样本<br>Volume 2')
    check(a['matches']==0 and '页数' not in a['record'],'多卷资料保留人工审核')
    def compare(pairs):
        raw.write_text(json.dumps(pairs));return run('--verify-catalogues','compare','-',raw)
    a=compare([['测试书','第一章\t1\n\t第二节\t2'],['測試書','第一章\t1\n第二节\t3']])
    check(a['text']=='第一章\t1\n\t第二节' and a['unresolved']==1,'同名目标冲突清空，层级保留')
    check(compare([['测试书','第一章\t1'],['甲书','第一章\t4']])['text']=='第一章\t1','异书不参与投票')
    check(compare([['测试书','引文\n尾声'],['测试书','尾声\t4']])['text']=='尾声\t4','优先可定位的版本目录')
    check(compare([['甲书','第一章\t1\n第一章\t2'],['甲书','第一章\t3']])['unresolved']==0,'重名不强配')
    img=io.BytesIO();Image.new('RGB',(60,90),'white').save(img,format='PNG')
    with zipfile.ZipFile(book,'w') as z:
        for name in ['cov001','000001','000002']:z.writestr(name+'.pdg',img.getvalue())
    before=hashlib.sha256(book.read_bytes()).digest()
    def sanmin(code=isbn,label='目次',fail=False):
        raw.write_text('<h1>圖書</h1>'+''.join(f'<li class="ga"><h3>{k}：{v}</h3></li>' for k,v in [('ISBN13',code),('出版社','書局')])+f'<h2 id="Intro2"><i></i>{label}</h2><div class="SectionBody"><P>第一章 /1<BR>第一節 /1</P><P>後記 /2</P></div><div>其他商品</div>')
        return run('--verify-catalogues',book,isbn,raw,fail=fail)
    check(sanmin()['text']=='第一章\t1\n\t第一節\t1\n後記\t2','只读目次，繁体层级与同页')
    check(sanmin(code='9780140328721',fail=True),'三民异版拒绝')
    check(sanmin(label='書摘',fail=True),'试读与目次分离')
    check(before==hashlib.sha256(book.read_bytes()).digest(),'原书未改动')
print(json.dumps(dict(passed=len(checks),checks=checks),ensure_ascii=False))
