"""Exercise the shipped page extractor in WebKit against a local HTML fixture."""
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
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", source,
                    root / "Tests/CatalogPageTests.swift", "-o", program], check=True)
    subprocess.run([program], check=True, timeout=20)
print(json.dumps({"passed": 73, "checks": ["忽略站外目录参数","忽略其他路径","换行目录逐条读取","括号页码","无页码章标题","推荐列表不作为书签","读秀详情字段和同册链接","读秀识别登录页","预登录不查询","登录后提交一次","国图","豆瓣","孔网","台湾国图","台湾馆藏详情","台湾馆藏版本入口","香港公图","香港高校联合目录","精平装多行核准","平行题名与十位 ISBN","日本国会图书馆","美国国会图书馆","建议改词","验证中止","港公图出版项与同版双号","港公图多版拒绝","港公图换行异版","高校重复识别号异版","高校出版项分离年份","高校主要作者与版本边界","高校多版拒绝","京东详情","当当详情","浙图账号表单","站外拒填","多表单拒填","异源提交拒填","保留搜索框","手工内容保护","普通密码表单拒填","异源按钮拒填","短信栏拒填","隐藏栏拒填","同账号只补空密码","清空后不重填","新表单独立处理","不覆盖手动密码","拒绝超长输入","可见目录同页父子","异册目录排除","其他树排除","加载中的树排除","缺正文页号的树排除","试读末项 DX","试读 dxid","混合重复编号拒绝","站外试读拒绝","繁体试读仅点击一次","同册目次二次检索","同页目次不合并","展开更多命中","展开前后不符","章节链接异册","题名重复编号","题名异站","目次无页码","目次关键词变化","目次模式变化","重复书目拒绝","目次登录拦截","豆瓣延迟展开简介","孔网排除作者介绍","当当验证页中止"]}, ensure_ascii=False))
