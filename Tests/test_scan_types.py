"""Generated unlabelled scans, with an occupied picture and an inserted picture."""
from pathlib import Path
from tempfile import TemporaryDirectory
from PIL import Image, ImageDraw, ImageFont
from reportlab.pdfgen import canvas
from reportlab.lib.utils import ImageReader
import io, json, subprocess, zipfile, os

root=Path(__file__).resolve().parents[1]
exe=os.getenv('READER_TEST_APP',str(root/'UVZ Reader Lab.app/Contents/MacOS/UVZReaderLab'))
checks=[]
def check(ok,name):
    assert ok,name
    checks.append(name)

def page(title='',number=None,width=800,picture=False):
    image=Image.new('RGB',(width,1200),'white')
    draw=ImageDraw.Draw(image)
    if picture:
        draw.rectangle((95,135,width-95,970),fill='#335577')
        draw.ellipse((150,200,width-150,900),fill='#8f4f1e')
    if title:
        draw.text((width//2,250),title,font=ImageFont.truetype('/System/Library/Fonts/STHeiti Medium.ttc',36),anchor='mm',fill='black')
    if number:
        draw.text((width//2,1145),str(number),font=ImageFont.truetype('/System/Library/Fonts/Supplemental/Times New Roman.ttf',32),anchor='mm',fill='black')
    return image

with TemporaryDirectory() as td:
    rows=[page('测试图书',picture=True),page('作者简介',width=340),page('编辑委员会'),page('测试图书'),page('图书在版编目（CIP）数据'),page('目录')]
    for i in range(1,27):
        if i==13:rows.append(page(picture=True))
        rows.append(page(number=None if i==6 else i,picture=i in (6,18)))
    rows.extend([page('新书推荐'),page('读者服务',width=350),page('ISBN 978-7-100-12345-6   定价 50元')])
    for ext in ['uvz','pdf']:
        book=Path(td)/('测试图书.'+ext)
        if ext=='uvz':
            with zipfile.ZipFile(book,'w') as z:
                for i,im in enumerate(rows,1):
                    data=io.BytesIO();im.save(data,'PNG')
                    z.writestr('%06d.pdg'%i,data.getvalue())
        else:
            pdf=canvas.Canvas(str(book))
            for im in rows:
                pdf.setPageSize(im.size);pdf.drawImage(ImageReader(im),0,0);pdf.showPage()
            pdf.save()
        def run(*extra):
            return json.loads(subprocess.check_output([exe,'--page-type-preview',book,*extra],timeout=120))
        before=book.read_bytes()
        r=run()
        g,n=r['groups'],r['numbers']
        check(before==book.read_bytes(),ext+' 预览不写回')
        check(g[:6]==[0,8,14,1,2,4],ext+' 前折页和文前辅文 '+str(g[:6]))
        check(g[-3:]==[15,9,7],ext+' 文后辅文和后折页 '+str(g[-3:]))
        check(g[11]==5 and n[11]==6,ext+' 无印刷数字但占号的图片仍属正文')
        check(g[18]==10 and n[19]==13,ext+' 不占号插图前后页号相接')
        check(g[24]==5 and n[24]==18,ext+' 印有页码的图片仍属正文')
        check([m for t,m in zip(g,n) if t==5]==list(range(1,27)),ext+' 正文页码无偏移')
        check(len(r['review'])>0,ext+' 推定结果需要复核')
        run('--apply')
        check(run()['originalGroups']==g,ext+' 应用后重开类型及顺序保持')
    # A single unnumbered picture after copyright, with no contents page.
    extra=Path(td)/'文前夹图.uvz'
    with zipfile.ZipFile(extra,'w') as z:
        leaves=[page('测试图书',picture=True), page('测试图书'),page('图书在版编目（CIP）数据'),
                page('学术委员会'),page(picture=True),page('前言')]+[page(number=i) for i in range(1,22)]
        for i,im in enumerate(leaves,1):
            data=io.BytesIO();im.save(data,'PNG');z.writestr('%06d.pdg'%i,data.getvalue())
    draft=json.loads(subprocess.check_output([exe,'--page-type-preview',extra],timeout=120))
    check(draft['groups'][2:6]==[2,14,10,3],'版权后辅文和独立插图，无目录页 '+str(draft['groups'][:7]))
print(json.dumps(dict(passed=len(checks),checks=checks),ensure_ascii=False))
