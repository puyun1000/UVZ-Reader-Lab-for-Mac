"""Round trips on generated documents and a redistributable DjVuLibre sample."""
from pathlib import Path
from tempfile import TemporaryDirectory
import io, json, subprocess, tarfile, zipfile
from PIL import Image, ImageDraw, ImageFont
from pypdf import PdfReader, PdfWriter
from pypdf.generic import RectangleObject
from reportlab.pdfgen import canvas

root = Path(__file__).resolve().parents[1]
app = root/'UVZ Reader Lab.app/Contents'
helpers = app/'Helpers'
exe = app/'MacOS/UVZReaderLab'
checks = []

def run(*args, reject=False):
    result = subprocess.run(args, capture_output=True, timeout=90)
    assert (result.returncode != 0) == reject, (args, result.stderr)
    return result.stdout

def check(ok, message):
    assert ok, message
    checks.append(message)

def edit(path, ops):
    return json.loads(run(exe, '--page-sequence', path, json.dumps(ops)))

ops = [[3,3,1],[0,2],[2,2,0],[1,4,1],[4,1,3,1]]
with TemporaryDirectory() as tmp:
    d = Path(tmp)
    for ext in ['zip','uvz']:
        path = d/('sample.'+ext)
        with zipfile.ZipFile(path,'w',zipfile.ZIP_DEFLATED) as z:
            for i,c in enumerate(['red','blue','lime','yellow']):
                b = io.BytesIO()
                Image.new('RGB',(320+i*2,460),c).save(b,'PNG')
                z.writestr('p/%06d.pdg'%(i+1),b.getvalue())
            z.writestr('p/bookcontents.dat','Test|01|2|0|6|\r\nLast|02|4|0|6|\r\n')
            z.writestr('p/custom.dat',b'preserve')
        data = edit(path, ops)
        check(data['chapters']==[3,4] and data['pages'][0]=='前言 · 1',ext+' 书签随原图和分类更新')
        with zipfile.ZipFile(path) as z:
            def pic(name):
                return Image.open(io.BytesIO(z.read('p/'+name+'.pdg'))).convert('RGB')
            check(pic('fow001').getpixel((0,0))==(0,255,0) and z.read('p/custom.dat')==b'preserve',ext+' 移动页面并保留附加文件')
            for n, width, marked in [('000002',322,True),('000005',326,False)]:
                image=pic(n)
                check(image.size==(width,460) and (image.getextrema()[0][0]<128)==marked,ext+' 插页尺寸及墨迹 '+n)
        before=path.read_bytes()
        run(exe,'--page-sequence',path,'[[0,1],[0,1],[0,1],[0,1],[0,1]]',reject=True)
        check(before==path.read_bytes(),ext+' 拒绝删除所有页面并保留原文件')

    path=d/'document.pdf'
    pdf=canvas.Canvas(str(path),pagesize=(320,460))
    pdf.setTitle('Sequence test')
    for n in [1,2,4,5]:
        pdf.drawString(30,300,'original page '+str(n))
        pdf.drawString(170,20,str(n))
        pdf.bookmarkPage(str(n))
        pdf.addOutlineEntry(str(n),str(n),0)
        pdf.showPage()
    pdf.save()
    audit=json.loads(run(exe,'--page-audit',path,'--ocr'))
    check(any('疑似缺页 3' in r['text'] and r['page']==3 for r in audit),'PDF 检出印刷页跳号')
    data=edit(path,ops)
    reader=PdfReader(path)
    check(data['chapters']==[2,3,1,4] and [reader.get_destination_page_number(x)+1 for x in reader.outline]==[2,3,1,4],'PDF 原目标跟随移动，删除页书签改指原位缺页提示')
    check(reader.pages[0].extract_text().startswith('original page 4') and reader.metadata.title=='Sequence test','PDF 保留矢量页文字及原题录')
    check(reader.pages[1].mediabox.width==320 and b' c' in reader.pages[1].get_contents().get_data() and not reader.pages[4].extract_text(),'PDF 缺页字形和空白页')
    check(edit(path,[[1,5,1]])['pages'][0]=='前言 · 1','PDF 二次编辑保留页面分类')

    # In the draft, original page 2 now follows original page 5.
    for mode in ['combined','separate']:
        path=d/(mode+'.pdf')
        pdf=canvas.Canvas(str(path),pagesize=(320,410))
        for page_id in range(1,7):
            pdf.bookmarkPage(str(page_id))
            pdf.addOutlineEntry(str(page_id),str(page_id),0)
            pdf.drawString(20,200,str(page_id))
            pdf.showPage()
        pdf.save()
        actions=[[3,2,5],[0,4]]
        if mode=='combined':
            result=edit(path,actions)
        else:
            for action in actions:
                result=edit(path,[action])
        check(result['chapters']==[1,4,2,3,4,5],mode+' 删除按草稿顺序选邻页')
        edit(path,[[2,4,0]])
        reader=PdfReader(path)
        check([reader.get_destination_page_number(x)+1 for x in reader.outline]==[1,5,2,3,4,6],
              mode+' 原位补缺只恢复删除页书签')

        marked=edit(path,[[5,3]])
        reader=PdfReader(path)
        check(marked['chapters']==[1,5,2,3,4,6] and not reader.pages[2].extract_text() and len(reader.pages)==6,mode+' 同位置替换保留缺页书签')
        expected=[1,4,1,2,3,5] if mode=='combined' else [1,4,5,2,3,5]
        check(edit(path,[[6,2] if mode=='combined' else [7,2,6]])['chapters']==expected,mode+' 自选删除后书签落点')

    path=d/'rotated.pdf'
    writer=PdfWriter()
    page=writer.add_blank_page(width=480,height=680)
    page.cropbox=RectangleObject([20,30,470,630])
    page.rotate(90)
    writer.write(path)
    edit(path,[[2,1,1],[4,1,3,1]])
    blank=PdfReader(path).pages[1]
    check((blank.mediabox.width,blank.mediabox.height)==(600,450),'PDF 插页采用裁剪旋转后的可见尺寸')
    plan=d/'plan.json'
    plan.write_text(json.dumps(dict(stem='rotated',metadata={'书名':'Title'})))
    run(exe,'--update-information',path,plan)
    check(edit(path,[[1,2,1]])['pages'][0]=='前言 · 1','PDF 修改题录后仍保留分类和页码')

    with tarfile.open(root/'ThirdParty/DjVuLibre/djvulibre-3.5.30.tar.gz') as t:
        path=d/'manual.djvu'
        path.write_bytes(t.extractfile('djvulibre-3.5.30/doc/djvulibre-book-en.djvu').read())
    data=edit(path,ops)
    check(data['pages'][0]=='前言 · 1' and data['chapters'][:2]==[2,6],'多页 DjVu 保留共享数据和书签')
    for n in [1,2,4,5]:
        image=Image.new('RGB',(800,1100),'white')
        draw=ImageDraw.Draw(image)
        draw.text((370,990),str(n),font=ImageFont.truetype('/System/Library/Fonts/Supplemental/Arial.ttf',67),fill='black')
        image.save(d/'page.ppm')
        run(helpers/'c44',d/'page.ppm',d/f'insert-{n}.djvu')
    (d/'order.txt').write_text('1\n-2\n-4\n-5\n')
    path=d/'numbers.djvu'
    run(helpers/'lab-djvu-replace',d/'insert-1.djvu',d,path,'reorder')
    audit=json.loads(run(exe,'--page-audit',path,'--ocr'))
    check(any(r['id']=='coverage' and '已检查 4 页' in r['text'] for r in audit),'DjVu 逐页核对和报告识别覆盖')
    check(any('疑似缺页 3' in r['text'] and r['page']==3 for r in audit),'DjVu 识别孤立数字，检出印刷页跳号')
    path=d/'insert-1.djvu'
    check(len(edit(path,[[1,1,1],[2,1,0]])['pages'])==3,'单页 DjVu 插入两种页面')
    for n,marked in [(1,True),(3,False)]:
        run(helpers/'ddjvu','-format=ppm',f'-page={n}',path,d/'out.ppm')
        with Image.open(d/'out.ppm') as image:
            check(image.size==(800,1100) and (image.getextrema()[0][0]<128)==marked,'DjVu 核对尺寸及墨迹 '+str(n))
    check(len(edit(path,[[1,1,0]])['pages'])==4,'DjVu 同位置再次插入时避开已有页面标识')
print(json.dumps(dict(passed=len(checks),checks=checks),ensure_ascii=False))
