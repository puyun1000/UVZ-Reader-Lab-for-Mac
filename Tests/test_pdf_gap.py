"""Native and mixed PDF conversion checks against freshly generated page trees."""
import io,json,zipfile,subprocess,tempfile
from pathlib import Path
from reportlab.pdfgen.canvas import Canvas
from pypdf import PdfReader,PdfWriter
from pypdf.generic import Fit
from PIL import Image

exe=Path(__file__).resolve().parents[1]/'UVZ Reader Lab.app/Contents/MacOS/UVZReaderLab'
checks=[]
def check(ok,name):
    assert ok,name
    checks.append(name)
def run(*args,reject=False):
    p=subprocess.run([exe,*args],capture_output=True,timeout=180)
    assert (p.returncode!=0)==reject,(args,p.stderr.decode(errors='replace')[-220:])
    if not reject:return json.loads(p.stdout)
def content(nums):
    b=io.BytesIO()
    c=Canvas(b,pagesize=(400,600))
    for n in nums:
        c.setFont('Times-Roman',16)
        c.drawString(120,300,'Original vector page')
        if n:c.drawString(195,22,str(n))
        c.showPage()
    c.save()
    return b.getvalue()
def make(path,nums,typed=False):
    w=PdfWriter()
    for page in PdfReader(io.BytesIO(content(nums))).pages:w.add_page(page)
    if typed:w.add_metadata({'/ReaderLabPageMap':'0,1,1;5,1,2;5,4,2;7,2,1'})
    p=w.add_outline_item('chapter',3,fit=Fit.xyz(21,420,1.5))
    w.add_outline_item('nested',3,parent=p,fit=Fit.fit_horizontally(415))
    w.add_outline_item('last',len(nums)-1)
    with path.open('wb') as f:w.write(f)
def tree(d):
    def visit(items,level=0):
        for it in items:
            if isinstance(it,list):yield from visit(it,level+1)
            else:yield (it.title,level,d.get_destination_page_number(it),str(it.typ),it.left,it.top,it.zoom)
    return list(visit(d.outline))
with tempfile.TemporaryDirectory() as td:
    root=Path(td)
    for mode in ['typed','printed']:
        f=root/(mode+'.pdf');o=root/(mode+'-out.pdf')
        typed=mode=='typed'
        make(f,[None,1,2,4,5,None],typed)
        raw=f.read_bytes()
        r=run('--audit-conversion',f)
        check(not r['blocked'] and [g['first'] for g in r['gaps']]==[3],mode+' audit '+str(r.get('findings'))[:100])
        run('--convert-pdf',f,o,'--confirmed-missing=3')
        d=PdfReader(o);orig=PdfReader(f)
        check(len(d.pages)==7 and f.read_bytes()==raw,mode+' page count and source')
        check([(a,b,c+1,t,x,y,z) for a,b,c,t,x,y,z in tree(orig)]==tree(d),mode+' outline tree, XYZ, FitH and Fit destinations')
        check(all(d.pages[i+(i>=3)].get_contents().get_data()==p.get_contents().get_data() for i,p in enumerate(orig.pages)),mode+' original content streams')
        check(d.pages[3].mediabox==d.pages[4].mediabox and len(d.pages[3].get_contents().get_data())>600,mode+' same-size vector marker')
    for k,nums in [('unprinted',[1,2,None,4,5]),('reset',[1,2,4,5,1,2,3,4]),('isolated',[1,2,7,4,5])]:
        f=root/(k+'.pdf');make(f,nums)
        run('--convert-pdf',f,root/(k+'-out.pdf'),'--confirmed-missing=3',reject=True)
        check(not (root/(k+'-out.pdf')).exists(),k+' rejected')
    for label,nums,wanted in [
        ('faint neighbour',[51,52,None,None,55,57,58,59],[56]),
        ('inner insert',[51,52,53,None,54,55,56],[]),
        ('no right endpoint',[51,52,53,None,56,57,58],[]),
        ('conflicting evidence',[51,52,51,None,55,57,58,59],[]),
        ('long blank',[51,52,None,None,None,56,58,59],[])
    ]:
        f=root/(label+'.pdf')
        make(f,nums)
        audit=run('--audit-conversion',f)
        check([g['first'] for g in audit['gaps']]==wanted and (not wanted or not audit['blocked']),label)
    f=root/'mixed.uvz'
    b=io.BytesIO();Image.new('RGB',(480,720),'#faeabc').save(b,format='JPEG')
    with zipfile.ZipFile(f,'w') as z:
        z.writestr('cov001.pdg',b.getvalue())
        z.writestr('000001.pdg',content([1,2]))
        z.writestr('000004.pdg',content([4]))
        z.writestr('000005.pdg',b.getvalue())
        z.writestr('BookContents.dat','First|01|1|0|6\nGap|0101|3|0|6\nLater|02|4|0|6\n'.encode())
    o=root/'mixed.pdf'
    run('--convert-pdf',f,o,'--confirmed-missing=3')
    d=PdfReader(o)
    check(len(d.pages)==6 and 'Original' in d.pages[4].extract_text(),'mixed preserves PDF text')
    check([x[2] for x in tree(d)]==[1,3,4],'mixed gap and subsequent bookmark')
    check(d.page_labels==['cov1','1','2','3','4','5'],'mixed embedded page labels')
print(json.dumps(dict(passed=len(checks),checks=checks),ensure_ascii=False))
