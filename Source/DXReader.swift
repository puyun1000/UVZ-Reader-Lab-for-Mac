import AppKit
import WebKit

/// Open the ordinary mobile-library reading link in its own temporary context.
/// Accept only a redirect from the exact request or an independently paired URL.
/// Do not read the page, exchange cookies or load the book's image.
@MainActor final class DXReader:NSObject,WKNavigationDelegate,NSWindowDelegate {
    static func entry(_ dx:String)throws->URL {
        try NumberDirectory.validate("DX",dx)
        guard RecordIDs.digits(dx,6...20) else {throw ReaderFailure("DX 号无效。")}
        return URL(string:"https://book.m.5read.com/readDetail.jsp?dxNumber="+dx)!
    }
    static func trusted(_ url:URL)->Bool {
        url.scheme=="https" && url.port==nil && url.user==nil && url.password==nil &&
        ["book.m.5read.com","m.5read.com","passport2.chaoxing.com","passport2.5read.com"].contains(url.host?.lowercased() ?? "")
    }
    static func target(_ url:URL,dx:String,direct:Bool)throws->String? {
        guard let parts=URLComponents(url:url,resolvingAgainstBaseURL:false),
              ["img.duxiu.com","img1.duxiu.com"].contains(parts.host?.lowercased() ?? ""),
              parts.scheme=="https",parts.port==nil,parts.user==nil,parts.password==nil,
              parts.fragment==nil,parts.percentEncodedPath.hasPrefix("/jpgfs/book/base/") else {return nil}
        let invalid=ReaderFailure("试读链接与所查 DX 号不能唯一对应，已停止。")
        let ids=BookMetadata.captures(#"/jpgfs/book/base/([0-9]{8})/"#,parts.percentEncodedPath)
        guard ids.count==1,let id=ids.first?.first,RecordIDs.digits(id,8...8),
              parts.percentEncodedPath.hasPrefix("/jpgfs/book/base/"+id+"/") else {throw invalid}
        let qs=parts.queryItems ?? []
        let echoes=qs.filter{["dxnumber","dxid"].contains($0.name.lowercased())}
        guard echoes.count<=1,echoes.allSatisfy({$0.value==dx}),
              qs.filter({["ssid","ssnumber"].contains($0.name.lowercased())}).allSatisfy({$0.value==id}) else {throw invalid}
        if qs.contains(where:{$0.name.lowercased()=="url"}) {
            guard let pair=RecordIDs.readerPath(url),pair.dx==dx,pair.ss==id else {throw invalid}
        } else if !direct {throw invalid}
        return id
    }
    static func matchedSS(_ dx:String,records:[CatalogRecord],fields:CatalogRecord.Fields)throws->String {
        let matches=records.filter{$0.values["DX号"]==dx}
        guard matches.count==1,let row=matches.first,row.warning.isEmpty,!row.inferredSS,
              let ss=row.values["SS号"],RecordIDs.digits(ss,8...8),
              !row.conflicts(fields).contains(where:{["ISBN","SS号","数字版次","版本说明"].contains($0)}),
              CatalogPart(fields).compatible(with:CatalogPart(row.values)) else {
            throw ReaderFailure("没有从同一 DX 号的读秀题录或试读链接核实唯一 SS 号。可改用移动图书馆核号。")
        }
        return ss
    }
    static func resolve(_ dx:String,fields:CatalogRecord.Fields,on parent:NSWindow,progress:@escaping(String)->Void) async throws ->String {
        try NumberDirectory.validate("DX",dx)
        guard RecordIDs.digits(dx,6...20),fields["DX号",default:""].isEmpty || fields["DX号"]==dx else {
            throw ReaderFailure("请核实本册 DX 号。")
        }
        var local=fields
        local["DX号"]=dx
        let hits=try await CatalogBrowser.shared.search(local,on:parent,source:.zhejiang,exactDX:dx,progress:progress)
        try Task.checkCancellation()
        return try matchedSS(dx,records:hits.records,fields:local)
    }
    private let dx:String,entryURL:URL
    private let panel=ChineseWindow(contentRect:NSRect(x:0,y:0,width:760,height:640),styleMask:[.titled,.resizable,.closable],backing:.buffered,defer:false)
    private let browser:WKWebView
    private let message=NSTextField(wrappingLabelWithString:"正在核对 DX 号。若官网要求登录，请本人操作，完成后可点“重新核号”。")
    private var awaitingRedirect=false
    private var candidate:String?
    private var error:Error?
    private var stopped=false
    init(_ number:String)throws {
        dx=number;entryURL=try Self.entry(number)
        let config=WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        browser=WKWebView(frame:.zero,configuration:config)
        super.init()
        browser.navigationDelegate=self
        panel.title="移动图书馆 · DX "+number
        panel.minSize=NSSize(width:660,height:470);panel.delegate=self;panel.isReleasedWhenClosed=false
        let buttons=NamingFormLayout.row([NSButton(title:"重新核号",target:self,action:#selector(load)),
            NSView(),NSButton(title:"取消",target:self,action:#selector(cancel))])
        CatalogWindow.embed(NamingFormLayout.column([message,browser,buttons],spacing:10),in:panel)
    }
    @objc private func load(){
        awaitingRedirect=false
        browser.load(URLRequest(url:entryURL,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:20))
    }
    @objc private func cancel(){stopped=true}
    func windowShouldClose(_ sender:NSWindow)->Bool {cancel();return false}
    func lookup(on parent:NSWindow) async throws ->String {
        try Task.checkCancellation()
        NativeDialog.present(panel,on:parent)
        defer {browser.navigationDelegate=nil;browser.stopLoading();NativeDialog.dismiss(panel)}
        load()
        while !stopped {
            try Task.checkCancellation()
            if let error {throw error}
            if let candidate {return candidate}
            try await Task.sleep(nanoseconds:150_000_000)
        }
        throw CancellationError()
    }
    func webView(_ view:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void) {
        guard action.targetFrame?.isMainFrame != false else {decisionHandler(.allow);return}
        guard let url=action.request.url else {decisionHandler(.cancel);return}
        let direct=awaitingRedirect && action.navigationType == .other
        awaitingRedirect=false
        do {
            if let ss=try Self.target(url,dx:dx,direct:direct) {
                candidate=ss;decisionHandler(.cancel);return
            }
        } catch {self.error=error;decisionHandler(.cancel);return}
        guard Self.trusted(url),action.targetFrame != nil else {
            error=ReaderFailure("移动图书馆未返回受支持的安全试读链接，未发送 SS 号。")
            decisionHandler(.cancel);return
        }
        awaitingRedirect=url==entryURL && action.request.httpMethod=="GET"
        decisionHandler(.allow)
    }
    func webView(_ webView:WKWebView,didCommit navigation:WKNavigation!) {awaitingRedirect=false}
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError e:Error) {
        if candidate==nil,error==nil,(e as NSError).code != NSURLErrorCancelled {
            error=ReaderFailure("移动图书馆连接未完成，未查询书签。")
        }
    }
    func webView(_ webView:WKWebView,didFail navigation:WKNavigation!,withError e:Error) {
        self.webView(webView,didFailProvisionalNavigation:navigation,withError:e)
    }
}
