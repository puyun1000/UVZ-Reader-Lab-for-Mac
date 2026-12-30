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
    # No publisher labels. The inner title font returns different characters.
    from reportlab.pdfbase.cidfonts import UnicodeCIDFont
    from reportlab.pdfbase import pdfmetrics
    pdfmetrics.registerFont(UnicodeCIDFont('STSong-Light'))
    for jacket in (True,False):
        book=Path(td)/'示例学术著作.pdf'
        pdf=canvas.Canvas(str(book),pagesize=(500,720))
        def leaf(title,n=None):
            pdf.setFont('STSong-Light',18)
            pdf.drawCentredString(250,420,title)
            if n:
                pdf.setFont('Helvetica',14)
                pdf.drawCentredString(250,22,str(n))
            pdf.showPage()
        if jacket:
            leaf('示例学术著作 甲乙著')
            leaf('示列学木著仵 甲乙著 北京')
            leaf('图书在版编目（CIP）数据')
        for i in range(1,25):
            leaf('出版社联系方式 www.example.org 定价：20元' if i==24 else '这是带有连续印刷页码的正文示例',i)
        if jacket:leaf('示例出版社 www.example.org 价：20.00元定')
        pdf.save()
        result=run()
        if jacket:
            check(result['groups'][:3]==[0,1,2],'矢量扉页文字层失真，封面仍与扉页分开')
            check(result['groups'][-1]==7,'矢量封底定价错序，结合联系信息判断')
            check(result['groups'][3:-1]==[5]*24 and result['numbers'][3:-1]==list(range(1,25)),'矢量正文连续编号')
            from pypdf import PdfWriter
            writer=PdfWriter(clone_from=book)
            writer.add_metadata({'/ReaderLabPageMap':'5,1,28'})
            book=Path(td)/'全书连续编号.pdf'
            writer.write(book)
            serial=run()
            check(serial['groups']==result['groups'] and serial['numbers']==result['numbers'],
                  '仅有连续物理页号的 PDF 仍能识别封面、扉页、封底及正文起页')
        else:
            check(result['groups']==[5]*24,'首尾均为连续正文，末页含联系方式和定价也不视为封底')
    book=Path(td)/'三段编号与侧边页码.pdf'
    pdf=canvas.Canvas(str(book),pagesize=(500,760))
    def outer(title,n=None,sub=None):
        pdf.setFont('STSong-Light',16)
        pdf.drawString(80,610,title)
        if sub:pdf.drawString(80,565,sub)
        if n is not None:
            pdf.setFont('Helvetica',12)
            pdf.drawString(22 if n%2==0 else 458,360,str(n))
        pdf.showPage()
    outer('学术著作示例 甲乙著 示例出版社')
    outer('图书在版编目（CIP）数据')
    outer('研究编编纂出版委员会')
    for i in range(1,21):outer('学问与历史的流转' if i==1 else '独立编号的序文示例段落',i,'——学术文库研究编序言' if i==1 else None)
    for i in range(1,5):outer('目 录' if i==1 else '学术文库篇章题名示例',i)
    for i in range(1,49):outer('正文独立编号内容示例文字',i if i>1 else None)
    pdf.save()
    d=run('--apply')
    check(d['groups'][:3]==[1,2,14],'无单独外封的扉页、版权及编委信息')
    check(d['groups'][3:23]==[3]*20 and d['groups'][23:27]==[4]*4,'文前独立编号且目录起页超过前二十二页')
    check(d['groups'][27:]==[5]*48 and d['numbers'][27:]==list(range(1,49)),'左右侧栏印刷页码回推缺号的正文首页')
    check(run()['originalGroups']==d['groups'],'应用自动建议后逐页回读类型')
print(json.dumps(dict(passed=len(checks),checks=checks),ensure_ascii=False))
