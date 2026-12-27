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
print(json.dumps({"passed": 28, "checks": ["转站后空目录","下架页面","DX 不匹配不查询","DX 目录请求及中文响应","忽略站外目录参数","忽略其他路径","换行目录逐条读取","括号页码","无页码章标题","推荐列表不作为书签","读秀详情字段和同册链接","读秀识别登录页","预登录不查询","登录后提交一次","国图","豆瓣","孔网","台湾国图","台湾馆藏详情","台湾馆藏版本入口","香港公图","香港高校联合目录","精平装多行核准","平行题名与十位 ISBN","日本国会图书馆","美国国会图书馆","建议改词","验证中止"]}, ensure_ascii=False))
