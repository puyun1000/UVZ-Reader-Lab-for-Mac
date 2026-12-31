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

    # One untitled outline and an otherwise ordinary, editable document.
    # A unique identifier keeps this test's local record separate from other runs.
    import uuid
    for protected in [False,True]:
        w=PdfWriter()
        for _ in range(4):w.add_blank_page(420,620)
        w.add_metadata({'/Title':str(uuid.uuid4())})
        w.add_outline_item('Chapter',1)
        if protected:
            w.encrypt(user_password='',owner_password=str(uuid.uuid4()),permissions_flag=0,algorithm='AES-128')
        else:
            w.add_outline_item('',2)
        path=d/('local'+str(protected)+'.pdf')
        w.write(path)
        original=path.read_bytes()
        before=json.loads(run(exe,'--inspect',path))
        check(before['pageCount']==4 and (protected or before['contentsNotice']), '本机模式源文件 '+str(protected))
        cmd='--local-page-map'
        try:
            run(exe,'--page-sequence',path,'[[4,1,0,1]]',reject=True)
            run(exe,cmd,path,'[[8,1,0],[10,1]]')
            check([x['group'] for x in json.loads(run(exe,'--inspect',path))['pages']]==[0,5,5,5],'单独标记封面不连带后续正文 '+str(protected))
            run(exe,cmd,path,'[[4,3,2,1]]')
            check([x['group'] for x in json.loads(run(exe,'--inspect',path))['pages']]==[0,5,2,5],'本机模式选页设号不按类型挪动中间页 '+str(protected))
            run(exe,cmd,path,'clear')
            run(exe,cmd,path,'[[4,1,0,1],[4,4,7,2]]')
            changed=json.loads(run(exe,'--inspect',path))
            check([x['group'] for x in changed['pages']]==[0,5,5,7] and changed['chapters']==before['chapters'],'跨进程重开仅恢复类型及页号 '+str(protected))
            copy=d/'same-copy.pdf'
            copy.write_bytes(original)
            check(json.loads(run(exe,'--inspect',copy))['pages'][0]['group']==0,'内容相同的副本共享本机校对 '+str(protected))
            copy.write_bytes(original+b'\n')
            check(json.loads(run(exe,'--inspect',copy))['pages'][0]['group']==5,'内容变更后不套用 '+str(protected))
            for op in ['[[0,1]]','[[3,2,3]]','[[1,2,1]]','[[4,2,5,3]]']:
                run(exe,cmd,path,op,reject=True)
            check(json.loads(run(exe,'--inspect',path))['pages']==changed['pages'],'拒绝结构操作和重号，保留上次本机记录 '+str(protected))
        finally:
            run(exe,cmd,path,'clear')
        check(path.read_bytes()==original and not Path(str(path)+'.uvzmeta').exists() and json.loads(run(exe,'--inspect',path))==before,'清除后恢复初始页号且原文件不变 '+str(protected))
    w=PdfWriter()
    for _ in range(3):w.add_blank_page(450,630)
    w.add_metadata({'/Title':str(uuid.uuid4())})
    w.add_outline_item('Valid',1)
    path=d/'read-only.pdf'
    w.write(path)
    original=path.read_bytes()
    path.chmod(0o444)
    try:
        run(exe,'--page-sequence',path,'[[4,1,0,1]]',reject=True)
        run(exe,cmd,path,'[[4,1,0,1]]')
        check(path.read_bytes()==original,'只读 PDF 只保存本机校对')
        path.chmod(0o644)
        check(json.loads(run(exe,'--inspect',path))['pages'][0]['group']==0,'恢复写入权限后仍沿用本机校对')
    finally:
        path.chmod(0o644)
        run(exe,cmd,path,'clear')
    check(json.loads(run(exe,'--inspect',path))['pages'][0]['group']==5,'恢复权限并清除后使用原始编号')
    run(exe,'--page-sequence',path,'[[4,1,0,1]]')
    check(path.read_bytes()!=original and json.loads(run(exe,'--inspect',path))['pages'][0]['group']==0,'清除后允许正常写回可编辑 PDF')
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
    # Markers use stable page identities. Both modes accumulate in input
    # order, even when a category is interrupted by another category.
    def resolve(path,token):
        return json.loads(run(exe,'--resolve-page',path,'5',str(token)))['physical']
    def marked(rows,mode,start=1):
        return [[11,1]]+[[8,i,g] for i,g in rows]+[[mode,1,start]]
    sections=[(1,0),(2,8),(4,3),(6,4),(8,5),(10,3),(11,9),(12,0)]
    custom=marked(sections,10,31)
    sorted_ops=marked(sections,9,31)
    logical=['封面 · 1','前折页 · 1','前折页 · 2','前言 · 1','前言 · 2','目录 · 1','目录 · 2','正文 · 31','正文 · 32','前言 · 3','后折页 · 1','封底 · 2']
    sorted_labels=['封面 · 1','前折页 · 1','前言 · 1','前言 · 2','目录 · 1']+['正文 · '+str(n) for n in range(31,36)]+['后折页 · 1','封底 · 2']
    moved=[1,2,6,3,7,5,8,9,10,4,11,12]
    for ext in ['zip','uvz','pdf','djvu']:
        path=d/('markers.'+ext)
        if ext in ['zip','uvz']:
            with zipfile.ZipFile(path,'w',zipfile.ZIP_DEFLATED) as z:
                for i in range(1,13):
                    b=io.BytesIO()
                    Image.new('RGB',(320,460),(i,0,0)).save(b,'PNG')
                    z.writestr('p/%06d.pdg'%i,b.getvalue())
                z.writestr('p/bookcontents.dat',''.join('Page%d|%02d|%d|0|6\r\n'%(i,i,i) for i in range(1,13)))
        elif ext=='pdf':
            pdf=canvas.Canvas(str(path),pagesize=(320,460))
            for i in range(1,13):
                pdf.drawString(40,150,'Test '+str(i))
                pdf.bookmarkPage(str(i));pdf.addOutlineEntry(str(i),str(i),0);pdf.showPage()
            pdf.save()
        else:
            with tarfile.open(root/'ThirdParty/DjVuLibre/djvulibre-3.5.30.tar.gz') as t:
                path.write_bytes(t.extractfile('djvulibre-3.5.30/doc/djvulibre-book-en.djvu').read())
            run(helpers/'djvused','-e','set-outline\n(bookmarks '+' '.join('("P%d" "#%d")'%(i,i) for i in range(1,13))+')\n.\n','-s',path)
        extra=[[8,13,5]] if ext=='djvu' else []
        def actions(ops):
            return ops[:-1]+extra+ops[-1:]
        supplementPath=d/('inserts.'+ext)
        supplementPath.write_bytes(path.read_bytes())
        result=edit(supplementPath,[[8,2,10],[8,3,11],[8,5,12],[10,1]])
        check(result['pages'][:6]==['正文 · 1','插图 · 1','拉页 · 1','正文 · 2','跨页 · 1','正文 · 3']
              and result['chapters']==list(range(1,13)),ext+' 连续无页码图像不继承、不占正文页号，目录仍指向原图')
        result=edit(supplementPath,[[3,2,7]])
        check(result['pages'][6]=='插图 · 1' and result['chapters'][1]==7 and result['pages'][7]=='正文 · 5',ext+' 移动插图带走类别与书签')
        result=edit(supplementPath,[[8,1,1],[9,1]])
        check(result['pages'][:4]==['书名 · 1','拉页 · 1','正文 · 1','跨页 · 1'],ext+' 编号并排序保留插页与前一张的相对位置')
        extendedPath=d/('extended-types.'+ext)
        extendedPath.write_bytes(path.read_bytes())
        result=edit(extendedPath,marked([(1,0),(2,8),(3,14),(4,1),(5,5),(8,16),(9,17),(10,15),(11,9),(12,7)],10))
        check(result['pages'][:12]==['封面 · 1','前折页 · 1','文前辅文 · 1','书名 · 1','正文 · 1','正文 · 2','正文 · 3','文后彩插 · 1','文后图版 · 1','文后辅文 · 1','后折页 · 1','封底 · 2'] and result['chapters']==list(range(1,13)),ext+' 新增四类独立编号及目录回读')
        check([resolve(extendedPath,x) for x in ('pre1','cpl1','tpl1','pst1')]==[3,8,9,10],ext+' 新类型前缀定位')
        # The end-matter types keep their original relative order even in sorting mode.
        result=edit(extendedPath,[[9,1]])
        positions=[next(i for i,label in enumerate(result['pages']) if label.startswith(x)) for x in ('文后彩插','文后图版','文后辅文')]
        check(positions==sorted(positions),ext+' 文后彩插、图版与辅文原顺序不变')
        result=edit(extendedPath,marked([(1,0),(2,18),(3,19),(4,5)],10))
        check(result['pages'][:5]==['封面 · 1','文前彩插 · 1','文前图版 · 1','正文 · 1','正文 · 2'] and [resolve(extendedPath,x) for x in ('fcp1','ftp1')]==[2,3],ext+' 文前彩插及图版独立编号')
        front=d/('flexible-front.'+ext)
        front.write_bytes(path.read_bytes())
        order=[0,14,1,2,14,10,18,14,3,4,5,7]
        result=edit(front,marked(list(enumerate(order,1)),9))
        check(result['pages'][:10]==['封面 · 1','文前辅文 · 1','书名 · 1','版权 · 1','文前辅文 · 2','插图 · 1','文前彩插 · 1','文前辅文 · 3','前言 · 1','目录 · 1'] and result['chapters']==list(range(1,12))+[len(result['pages'])],ext+' 书名前和版权后辅文与夹图保留实际位置')
        again=edit(front,[[9,1]])
        check(again['pages']==result['pages'] and resolve(front,'pre2')==5,ext+' 重开后再次排序位置稳定')
        dragged=d/('dragged.'+ext)
        dragged.write_bytes(path.read_bytes())
        # Drop original pages 4 and 2 (reverse click order) after original page 6.
        result=edit(dragged,[[12,4,6,2]])
        check(result['chapters']==[1,5,2,6,3,4,7,8,9,10,11,12],ext+' 分散拖动后重开核对书签顺序')
        run(exe,'--render-thumbnail',dragged,'5',d/'tile.png')
        with Image.open(d/'tile.png') as tile:
            check(max(tile.size)<=384 and min(tile.size)>0,ext+' 缩略图尺寸限制')
            if ext in ['zip','uvz']:
                check(tile.convert('RGB').getpixel((10,10))[0]==2,ext+' 缩略图对应移动后的页面')
        if ext=='pdf':
            check(PdfReader(dragged).pages[4].extract_text().strip()=='Test 2','PDF 分散拖动后矢量文字保留')
        result=edit(path,actions(custom))
        check(result['pages'][:12]==logical and result['chapters']==list(range(1,13)),ext+' 按行继承、分段累计、保留物理顺序与书签')
        check([resolve(path,k) for k in ['ffl2','前折页1','bfl1','后折页1','fow3','cov002','31']]==[3,2,11,11,10,12,8],ext+' 重开后按折页、封底及分段页号定位')
        if ext in ['zip','uvz']:
            with zipfile.ZipFile(path) as z:
                check('p/ReaderLabPageOrder.v1.json' in z.namelist() and 'p/cov002.pdg' in z.namelist() and 'p/bfl001.pdg' in z.namelist(),ext+' 自定页序写入包内，封底和折页独立命名')
                check(Image.open(io.BytesIO(z.read('p/fow003.pdg'))).getpixel((1,1))[0]==10,ext+' 分类和图像身份一致')
        if ext=='pdf':
            labels=PdfReader(path).page_labels
            check(labels[2]=='ffl2' and labels[10]=='bfl1','PDF 未移动页面也同步折页标签')
        before=path.read_bytes()
        run(exe,'--page-sequence',path,json.dumps(marked([],10,999999)),reject=True)
        check(path.read_bytes()==before,ext+' 号段溢出未替换文件')
        result=edit(path,actions(sorted_ops))
        if ext=='djvu':
            extra_count=len(result['pages'])-12
            moved_result=moved[:10]+[11+extra_count,12+extra_count]
            ordered=result['pages'][:10]+result['pages'][-2:]
        else:
            moved_result=moved;ordered=result['pages']
        check(ordered==sorted_labels and result['chapters']==moved_result,ext+' 空白归正文、稳定排序及书签跟随原图')
        if ext in ['zip','uvz']:
            with zipfile.ZipFile(path) as z:
                check('p/ReaderLabPageOrder.v1.json' not in z.namelist(),ext+' 恢复标准顺序时移除内部页序表')
        if ext=='pdf':
            pdf=PdfReader(path)
            check([pdf.get_destination_page_number(x)+1 for x in pdf.outline]==moved and pdf.pages[3].extract_text().strip()=='Test 10','独立读取 PDF 书签和重排文字')
        result=edit(path,marked([(3,3),(6,5)],10))
        check(result['pages'][:6]==['正文 · 1','正文 · 2','前言 · 1','前言 · 2','前言 · 3','正文 · 3'],ext+' 首行空白默认正文，正文再次出现时续号')
print(json.dumps(dict(passed=len(checks),checks=checks),ensure_ascii=False))
