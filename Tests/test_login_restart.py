"""Two separate processes, one random Keychain item and a local mock portal.
No network navigation or access to the application's real service identifier."""
import json
import subprocess
import tempfile
import uuid
from pathlib import Path

root = Path(__file__).resolve().parents[1]
source = (root/'Source/CatalogBrowser.swift').read_text()
start = source.index('private enum LibraryLogin')
login = source[start:source.index('\nextension CatalogBrowser', start)]
trial = source[source.index('    static let fillLibraryLogin'):source.index('    @objc private func loginOptions')]
service = 'ReaderLab.Fixture.' + uuid.uuid4().hex
login = login.replace('UVZReaderLab.www.zjlib.cn',service).replace('Reader Lab · 浙江图书馆','Reader Lab Login Fixture')
assert service in login and 'UVZReaderLab.www.zjlib.cn' not in login
program = '''import AppKit
import WebKit
import Security
struct ReaderFailure:Error {let message:String;init(_ s:String){message=s}}
''' + login + '\nenum MockPortal {\n' + trial + '\n}\n' + r'''
@main @MainActor struct Test {
 static func main() async throws {
    let value=LibraryLogin.Item(username:"example",password:"test-only")
    switch CommandLine.arguments[1] {
    case "write":
        guard LibraryLogin.savedState()==false else {exit(1)}
        try LibraryLogin.write(value)
        guard LibraryLogin.savedState()==true else {exit(2)}
    case "read":
        guard LibraryLogin.savedState()==true,let saved=try LibraryLogin.read(),saved==value else {exit(3)}
        _=NSApplication.shared
        let cfg=WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        cfg.preferences.inactiveSchedulingPolicy = .none
        let w=WKWebView(frame:NSRect(x:0,y:0,width:900,height:540),configuration:cfg)
        let html="""
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; form-action 'none'">
        <form class="login-form"><input type="text" id="form_item_readerId" value="example">
        <input type="password" id="form_item_password"><input type="checkbox" id="form_item_agree"></form>
        """
        w.loadHTMLString(html,baseURL:URL(string:"https://www.zjlib.cn/resource/digital")!)
        func call(_ js:String,_ args:[String:Any]) async ->Bool {
            await withCheckedContinuation { c in w.callAsyncJavaScript(js,arguments:args,in:nil,in:.defaultClient) {r in
                c.resume(returning:(try? r.get()) as? Bool == true)
            }}
        }
        var found=false
        for _ in 0..<50 {
            try await Task.sleep(for:.milliseconds(100))
            if await call(MockPortal.fillLibraryLogin,["automatic":true,"probeOnly":true]) {found=true;break}
        }
        guard found,await call(MockPortal.fillLibraryLogin,["automatic":true,"username":saved.username,"secret":saved.password]) else {exit(4)}
        guard await call("return !document.querySelector('#form_item_agree').checked && document.querySelector('#form_item_password').value.length===9",[:]) else {exit(5)}
        try LibraryLogin.write(.init(username:"changed",password:"different"))
        guard try LibraryLogin.read()?.username=="changed" else {exit(6)}
    case "remove":
        try LibraryLogin.write(nil)
        guard LibraryLogin.savedState()==false,try LibraryLogin.read()==nil else {exit(7)}
    default:exit(8)
    }
 }
}
'''
with tempfile.TemporaryDirectory(prefix='reader-login-') as d:
    swift=Path(d)/'Verify.swift'
    exe=Path(d)/'login-test'
    swift.write_text(program)
    subprocess.run(['xcrun','swiftc','-parse-as-library',swift,'-o',exe],check=True)
    try:
        for action in ['write','read']:
            subprocess.run([exe,action],timeout=25,check=True)
    finally:
        subprocess.run([exe,'remove'],timeout=15,check=True)
checks=['虚构账号写入回读','无密码状态查询','重启后取回','官网模拟表单识别','保留同名账号并补入密码','协议仍由本人勾选','更新回读','删除后无记录']
print(json.dumps(dict(passed=len(checks),checks=checks),ensure_ascii=False))
