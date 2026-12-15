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
    source.write_text(code.split("extension CatalogPage {", 1)[0])
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", source,
                    root / "Tests/CatalogPageTests.swift", "-o", program], check=True)
    subprocess.run([program], check=True, timeout=20)
print(json.dumps({"passed": 1, "checks": ["读秀详情字段和同册链接"]}, ensure_ascii=False))
