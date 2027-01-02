"""Check logical labels, missing leaves, broken images and byte-exact lossless paths."""
import io,json,subprocess,tempfile,zipfile
from pathlib import Path
from PIL import Image,ImageDraw
from pypdf import PdfReader
import pypdfium2 as pdfium

app=Path(__file__).resolve().parents[1]/'UVZ Reader Lab.app/Contents/MacOS/UVZReaderLab'
checks=[]
def check(v,s):
    assert v,s
    checks.append(s)
def run(*args,reject=False):
    p=subprocess.run([app,*args],capture_output=True,timeout=100)
    assert (p.returncode!=0)==reject,p.stderr.decode(errors='replace')[-250:]
    if not reject:return json.loads(p.stdout)
def encode(img):
    b=io.BytesIO();img.save(b,format='PNG',dpi=(300,300));return b.getvalue()
def book(f,nums,extra=None,bad=None):
    entries={'cov001':encode(Image.new('L',(132,186),201))}
    for n in nums:entries['%06d'%n]=encode(Image.new('L',(330,480),n)) if n!=bad else b'broken'
    if extra:entries[extra]=encode(Image.new('L',(620,410),173))
    entries['cov002']=entries['cov001']
    with zipfile.ZipFile(f,'w') as z:
        for k,v in entries.items():z.writestr(k+'.pdg',v)
        z.writestr('BookContents.dat','甲|01|1|0|6\r\n乙|0101|1|0|6\r\n丙|02|3|0|6\r\n丁|03|4|0|6\r\n'.encode())
def targets(d):
    def walk(nodes):
        for node in nodes:
            if isinstance(node,list):yield from walk(node)
            else:yield (node.title,d.get_destination_page_number(node))
    return dict(walk(d.outline))
with tempfile.TemporaryDirectory() as work:
    root=Path(work)
    def convert(name,*args,reject=False):
        return run('--convert-pdf',root/(name+'.uvz'),root/(name+'.pdf'),*args,reject=reject)
    fill='--confirmed-missing=3'
    f=root/'gap.uvz';book(f,[1,2,4,5]);raw=f.read_bytes()
    convert('gap',fill,'--section-bookmarks')
    d=PdfReader(root/'gap.pdf')
    check(d.page_labels==['cov1','1','2','3','4','5','bac2'],'封面正文和封底标签')
    check(targets(d)=={'封面':0,'甲':1,'乙':1,'丙':3,'丁':4,'封底':6},'补页前后同页父子及缺页书签精确定位')
    check(d.pages[3].mediabox==d.pages[4].mediabox and f.read_bytes()==raw,'提示页等大且来源字节不变')
    doc=pdfium.PdfDocument(root/'gap.pdf')
    page=doc[3];bmp=page.render(scale=3)
    mark=bmp.to_pil().convert('L').point(lambda x:255 if x<128 else 0)
    x,y,a,b=mark.getbbox()
    lines=[mark.crop((x,t,a,t+1)).getbbox() is not None for t in range(y,b)]
    starts=[i for i,v in enumerate(lines) if v and (i==0 or not lines[i-1])]
    check((b-y)>4*(a-x) and (b-y)>mark.height*.6 and sum(r-l>6 for l,r in zip(starts,starts[1:]))>=3,'提示文字大字号四字竖排')
    doc.close()
    review=run('--audit-conversion',f)
    check(review['scanned'] and not review['blocked'] and [g['first'] for g in review['gaps']]==[3],'体检区分断号与坏页')
    for k,nums,flags in [('nofill',[1,2,4,5],[]),('bad',[1,2,3,4],['--skip-bad'])]:
        book(root/(k+'.uvz'),nums,bad=3 if k=='bad' else None)
        result=convert(k,*flags)
        d=PdfReader(result['output'])
        check(targets(d)['丙'] is None and targets(d)['丁']==3 and d.page_labels[3]=='4','断号或坏页不改指下一页 '+k)
    for k,nums in [('large',[1,2,54]),('wrong',[1,2,3,4]),('mixed',[1,2,4,56])]:
        book(root/(k+'.uvz'),nums);convert(k,fill,reject=True)
        check(not (root/(k+'.pdf')).exists(),'拒绝未断号或严重缺页 '+k)
    for tag in ['plt','spr','fld']:
        k=tag+'1';book(root/(k+'.uvz'),[1,2,3,4],tag+'001')
        result=convert(k)
        d=PdfReader(result['output'])
        check(len(d.pages)==7 and d.page_labels[targets(d)['丁']]=='4' and tag+'1' in d.page_labels,'不占用正文编号 '+tag)
    for absent in [False,True]:
        k='between'+str(absent)
        f=root/(k+'.uvz')
        book(f,[1,2,4,5] if absent else [1,2,3,4,5],'fld001')
        with zipfile.ZipFile(f,'a') as z:
            names=z.namelist()
            names.remove('fld001.pdg')
            names.insert(names.index('000004.pdg'),'fld001.pdg')
            z.writestr('ReaderLabPageOrder.v1.json',json.dumps({'leaves':[x for x in names if x.endswith('.pdg')]}))
        if absent:
            convert(k,fill,reject=True)
            check(not (root/(k+'.pdf')).exists(),'断号中夹有拉页时拒绝补页')
        else:
            d=PdfReader(convert(k)['output'])
            check(d.page_labels[4]=='fld1' and targets(d)['丁']==5,'夹入无编号拉页后书签仍对应原页')
    mono=Image.new('1',(1603,2300),1)
    dr=ImageDraw.Draw(mono)
    import random
    rng=random.Random(421)
    for y in range(5,2280,32):
        for x in range(12,1560,32):
            dr.line((x,y,x+rng.randrange(24),y+20),fill=0,width=3)
    gray=Image.linear_gradient('L').resize((781,1024))
    with zipfile.ZipFile(root/'exact.uvz','w') as z:
        for i,image in enumerate([mono,gray],1):z.writestr('%06d.pdg'%i,encode(image))
    result=convert('exact')
    check(any('CCITT G4' in x for x in result['notes']),'纯黑白图实际使用 G4')
    doc=pdfium.PdfDocument(root/'exact.pdf')
    for i,img in enumerate([mono,gray]):
        page=doc[i];obj=next(page.get_objects(filter=[pdfium.raw.FPDF_PAGEOBJ_IMAGE]))
        bitmap=obj.get_bitmap()
        check(bitmap.to_pil().convert('L').tobytes()==img.convert('L').tobytes(),'解码后全幅像素一致 '+str(obj.get_filters()))
    doc.close()
    palette=mono.convert('P')
    colour=mono.convert('RGB')
    colour.putpixel((1602,2299),(0,255,0))
    with zipfile.ZipFile(root/'palette.uvz','w') as z:
        for i,img in enumerate([palette,colour],1):z.writestr('%06d.pdg'%i,encode(img))
    result=convert('palette')
    d=PdfReader(result['output'])
    doc=pdfium.PdfDocument(root/'palette.pdf')
    for i,img in enumerate([palette,colour]):
        page=doc[i];obj=next(page.get_objects(filter=[pdfium.raw.FPDF_PAGEOBJ_IMAGE]))
        bitmap=obj.get_bitmap()
        check(bitmap.to_pil().convert('RGB').tobytes()==img.convert('RGB').tobytes(),'奇数宽彩色与索引图逐像素一致 '+str(i))
        image=next(iter(d.pages[i]['/Resources']['/XObject'].values())).get_object()
        check(image['/BitsPerComponent']==[1,8][i],'末像素异色保留全部通道 '+str(i))
    doc.close()
    print(json.dumps(dict(passed=len(checks),checks=checks),ensure_ascii=False))
