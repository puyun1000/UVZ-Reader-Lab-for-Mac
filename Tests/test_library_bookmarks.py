"""Offline number lookup through the preview and directory editor, on generated archives."""
import io, json, os, subprocess, tempfile, zipfile
from pathlib import Path
from PIL import Image

root=Path(__file__).resolve().parents[1]
exe=os.getenv('READER_TEST_APP',str(root/'UVZ Reader Lab.app/Contents/MacOS/UVZReaderLab'))
checks=[]
def check(ok,name):
    assert ok,name
    checks.append(name)

with tempfile.TemporaryDirectory() as tmp:
    folder=Path(tmp)
    nested=folder/'子文件夹'
    nested.mkdir()
    target=folder/'本册.uvz'
    source=nested/'来源.ZIP'
    image=io.BytesIO()
    Image.new('RGB',(40,60),'white').save(image,format='PNG')
    info='书名=测试图书\nSS号=12345678\nDX号=000012345678'
    contents='第一章|01|1|0|6\n第一节|0101|1|0|6\n第二节|0102|2|0|6'
    with zipfile.ZipFile(target,'w') as z:
        z.writestr('BookInfo.dat',info)
        for name in ('cov001','000001','000002'):
            z.writestr(name+'.pdg',image.getvalue())
    before=target.read_bytes()
    def query(kind='SS',number='12345678'):
        return subprocess.run([exe,'--verify-library-bookmarks',target,kind,number,folder],
                              timeout=30,capture_output=True,text=True)
    def write(metadata=info,path='同册/'):
        with zipfile.ZipFile(source,'w',zipfile.ZIP_DEFLATED) as z:
            z.writestr('同册/BookInfo.dat',metadata)
            z.writestr(path+'BOOKCONTENTS.DAT',contents)
    write()
    for kind,number in [('SS','12345678'),('DX','000012345678')]:
        response=query(kind,number)
        check(response.returncode==0,kind+' 查找子目录的压缩目录 '+response.stderr[:60])
        rows=json.loads(response.stdout)['chapters']
        check([(r['level'],r['page']) for r in rows]==[(0,2),(1,2),(1,3)],kind+' 同页父子书签和正文页码映射')
    write(info.replace('000012345678','000012345679'))
    check('1 个书号冲突' in query().stderr,'拒绝同 SS 但不同 DX 的目录')
    write(path='另册/')
    check('未找到同册目录' in query().stderr,'不跨文件夹拼接信息与目录')
    write()
    source.unlink()
    with zipfile.ZipFile(target,'a') as z:
        check(target.read_bytes()==before,'查询不写回原书')
        z.writestr('BookContents.dat',contents)
    check('未找到同册目录' in query().stderr,'跳过当前图书自身')
print(json.dumps(dict(passed=len(checks),checks=checks),ensure_ascii=False))
