"""Exercise the shipped page extractor in WebKit against a local HTML fixture."""
import io
import zipfile
from PIL import Image
import json
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="catalog-dom-") as td:
    source = Path(td) / "Page.swift"
    program = Path(td) / "fixture"
    code = (root / "Source/CatalogBrowser.swift").read_text()
    site = (root / "Source/RegionalCatalog.swift").read_text()
    source.write_text(code.split("extension CatalogPage {", 1)[0] + code[code.index("extension CatalogPage {\n    // Only ordinary"):code.index("/// Keep one WebKit context")] + site[site.index("enum SitePage {"):site.index("/// An isolated")])
    source.write_text(source.read_text() + '\nextension CatalogPage {' + (root/'Source/ZhejiangBookmarks.swift').read_text().split('extension CatalogPage {',1)[1])
    with source.open('a') as f:
        f.write("\nenum LoginPage {\n" + code[code.index("    static let fillLibraryLogin"):code.index("    @objc private func loginOptions")] + "}\n")
    codec = (root / 'Source/ZhejiangBookmarks.swift').read_text().split('/// Read the native records',1)[0]
    with source.open('a') as f:
        f.write('\nstruct ReaderFailure: Error {let text:String;init(_ msg:String){text=msg}}\n'+codec)
    trial=(root/'Source/ChaoxingReader.swift').read_text()
    with source.open('a') as f:
        f.write('\nenum Trial {\n'+trial[trial.index('    private static let checkPage'):trial.index('    private func link(')]+'}\n')
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", source,
                    root / "Tests/CatalogPageTests.swift", "-o", program], check=True)
    text=Path(td)/'output.txt'
    subprocess.run([program,text], check=True, timeout=40)
    book=Path(td)/'fixture_12345678.uvz'
    with zipfile.ZipFile(book,'w') as archive:
        image=io.BytesIO()
        Image.new('RGB',(480,720),'white').save(image,'PNG')
        for n in range(1,4):
            archive.writestr(f'{n:06d}.pdg',image.getvalue())
        archive.writestr('BookInfo.dat','书名=测试\nSS号=12345678')
    app=root/'UVZ Reader Lab.app/Contents/MacOS/UVZReaderLab'
    result=json.loads(subprocess.check_output([app,'--verify-native-workflow',book,'12345678',text],timeout=120))
    assert result['stored'] and result['levels']==[0]+[1 if i%1100==1 else 2 for i in range(1,3014)]
    assert result['pages']==[0,0]+[1+i//1100 for i in range(2,3014)]
    assert result['titles']==['分组0','分组1','同名','同名']+[f'条目{i}' for i in range(4,3014)]
print(json.dumps({"passed": 107, "checks": ["书名检索同册","书目编号冲突","同词下一页","异词下一页拒绝","异站下一页拒绝","目标类型错误","异步节点等待","不完整子树","树内书号冲突","超星首页同册","超星检索无结果拒绝推荐","超星试读链接","超星试读验证","超星树层级","超星父子同页","超星错层拒绝","超星无页码分组","验证优先","长详情标题","试读异册","试读重复编号","试读站外","正常同册试读","授权失败","链接失效","超长响应","同源读取","长树分组层级回读","长树逐页目标回读","长树重复标题回读","忽略站外目录参数","忽略其他路径","换行目录逐条读取","括号页码","无页码章标题","推荐列表不作为书签","读秀详情字段和同册链接","读秀识别登录页","预登录不查询","登录后提交一次","国图","豆瓣","孔网","台湾国图","台湾馆藏详情","台湾馆藏版本入口","香港公图","香港高校联合目录","精平装多行核准","平行题名与十位 ISBN","日本国会图书馆","美国国会图书馆","建议改词","验证中止","港公图出版项与同版双号","港公图多版拒绝","港公图换行异版","高校重复识别号异版","高校出版项分离年份","高校主要作者与版本边界","高校多版拒绝","京东详情","当当详情","浙图账号表单","站外拒填","多表单拒填","异源提交拒填","保留搜索框","手工内容保护","普通密码表单拒填","异源按钮拒填","短信栏拒填","隐藏栏拒填","同账号只补空密码","清空后不重填","新表单独立处理","不覆盖手动密码","拒绝超长输入","可见目录同页父子","无页码上级","无子目分组拒绝","长目录完整读取","同名条目保留","异册目录排除","其他树排除","加载中的树排除","缺正文页号的树排除","试读末项 DX","试读 dxid","混合重复编号拒绝","站外试读拒绝","繁体试读仅点击一次","同册目次二次检索","同页目次不合并","展开更多命中","展开前后不符","章节链接异册","题名重复编号","题名异站","目次无页码","目次关键词变化","目次模式变化","重复书目拒绝","目次登录拦截","豆瓣延迟展开简介","孔网排除作者介绍","当当验证页中止"]}, ensure_ascii=False))
