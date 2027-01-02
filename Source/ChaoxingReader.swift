import AppKit
import WebKit

/// Only the catalog offered by the public trial reader. No saved credentials,
/// synthesized reader links or requests to the reader's private services.
@MainActor final class ChaoxingReader:NSObject,WKNavigationDelegate,WKScriptMessageHandler {
    nonisolated private static let site="book.chaoxing.com", viewer="readsvr.sslibrary.com"
    private var frame:WKFrameInfo?
    private var challenge=false
    private static let session=WKWebsiteDataStore.nonPersistent()
    private var verification:NSWindow?
    private func waitForVerification(on parent:NSWindow?,progress:(String)->Void) async throws {
        guard let parent else {throw ReaderFailure("超星读书需要本人完成网页验证。")}
        let panel=NSWindow(contentRect:web.frame,styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        panel.title="请在超星读书完成验证 · 关闭窗口取消"
        panel.isReleasedWhenClosed=false
        verification=panel
        panel.contentView=web
        NativeDialog.present(panel,on:parent)
        progress("正在等待超星读书网页验证。完成后自动核对 SS 号。")
        let end=Date().addingTimeInterval(300)
        while challenge || frame==nil || web.isLoading {
            guard panel.isVisible else {throw CancellationError()}
            try await pause(until:end)
        }
        guard panel.isVisible else {throw CancellationError()}
        NativeDialog.dismiss(panel);verification=nil
    }
    private var failure:Error?
    private var loaded=false
    private var web:WKWebView!
    nonisolated private static func trusted(_ u:URL,_ host:String)->Bool {
        u.scheme=="https" && u.host==host && u.user==nil && u.password==nil && u.port==nil && u.fragment==nil
    }
    nonisolated static func matches(_ url:URL,ss:String)->Bool {
        guard trusted(url,viewer),RecordIDs.digits(ss,8...8),
              let parts=URLComponents(url:url,resolvingAgainstBaseURL:false),
              parts.percentEncodedPath.hasPrefix("/n/readsvr/book/chaoxing/"+ss+"/"),
              parts.percentEncodedPath.components(separatedBy:"/n/readsvr/book/chaoxing/").count==2,
              !url.pathComponents.contains(".."),!url.pathComponents.contains(".") else {return false}
        let ids=(parts.queryItems ?? []).filter{["ssid","ssnumber"].contains($0.name.lowercased())}
        return ids.count<=1 && ids.allSatisfy{$0.value==ss}
    }

    func webView(_ view:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void) {
        guard let url=action.request.url,let target=action.targetFrame,
              action.request.httpMethod=="GET" || (action.request.httpMethod=="POST" && !target.isMainFrame &&
                  verification?.isVisible==true && challenge && action.sourceFrame.securityOrigin.host==Self.viewer),
              Self.trusted(url,target.isMainFrame ? Self.site:Self.viewer) else {
            if action.targetFrame?.isMainFrame==true {failure=ReaderFailure("超星读书要求登录或离开公开书页，已停止。")}
            decisionHandler(.cancel);return
        }
        decisionHandler(.allow)
    }
    func webView(_ view:WKWebView,didFinish navigation:WKNavigation!) {loaded=true}
    func webView(_ view:WKWebView,didFail navigation:WKNavigation!,withError error:Error) {failure=error}
    func webView(_ view:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) {failure=error}
    func userContentController(_ controller:WKUserContentController,didReceive message:WKScriptMessage) {
        guard message.webView===web,!message.frameInfo.isMainFrame,
              let url=message.frameInfo.request.url,Self.trusted(url,Self.viewer),
              message.frameInfo.securityOrigin.host==Self.viewer else {return}
        if url.path=="/n/antispiderShowVerify.ac" {challenge=true;frame=nil;return}
        guard url.path.hasPrefix("/n/readsvr/book/chaoxing/") else {return}
        challenge=false;frame=message.frameInfo
    }
    private func pause(until end:Date) async throws {
        try Task.checkCancellation()
        if let failure {throw failure}
        if Date()>=end {throw ReaderFailure("超星读书未及时提供完整目录，请稍后重试。")}
        try await Task.sleep(nanoseconds:300_000_000)
    }
    private func open(_ url:URL) async throws {
        try Task.checkCancellation()
        guard Self.trusted(url,Self.site) else {throw ReaderFailure("书页来源无效。")}
        frame=nil;loaded=false
        let end=Date().addingTimeInterval(22)
        web.load(URLRequest(url:url,timeoutInterval:18))
        while !loaded {try await pause(until:end)}
        guard web.url==url else {throw ReaderFailure("超星读书页面已跳转，请核对访问权限。")}
    }
    private func script(_ source:String,arguments:[String:Any]=[:],in child:WKFrameInfo?=nil) async throws -> Any? {
        try Task.checkCancellation()
        let url=web.url
        let value:Any? = try await withCheckedThrowingContinuation { next in
            web.callAsyncJavaScript(source,arguments:arguments,in:child,in:child==nil ? .defaultClient:.page) { result in next.resume(with:result) }
        }
        try Task.checkCancellation()
        if let failure {throw failure}
        guard web.url==url,!web.isLoading else {throw ReaderFailure("读取期间书页已切换，请重试。")}
        return value
    }
    private static let checkPage = #"""
    const visible=e=>!!e&&e.getClientRects().length>0&&getComputedStyle(e).visibility==='visible';
    if(Array.from(document.querySelectorAll('input[type=password]')).some(visible)||
       /请输入验证码|请先登录|请完成验证|访问过于频繁|安全验证|登录后查看/.test((document.body?.innerText||'').slice(0,1800)))return 'verify';
    """#
    static let listing = checkPage + #"""
    if(search && !document.title.trim().endsWith('检索结果'))return [];
    const rows=document.querySelectorAll(search?'ul.list > li.clearfix':'.good_text');
    const links=new Set();
    for(const row of rows){
        const ids=Array.from(row.querySelectorAll('[ssid]'),e=>e.getAttribute('ssid'));
        if(!ids.includes(ss))continue;
        if(ids.some(v=>v!==ss))return 'conflict';
        const choices=new Set(Array.from(row.querySelectorAll('a[href^="/ebook/detail_"]'),e=>e.href));
        if(choices.size!==1)return 'conflict';
        links.add([...choices][0]);
    }
    return links.size>1?'conflict':[...links];
    """#
    // Follow only a next-page link published by the same results page.
    // Never generate a second URL or follow a recommendation carousel.
    static let nextResult = checkPage + #"""
    if(!document.title.trim().endsWith('检索结果')||!document.querySelector('ul.list > li.clearfix [ssid]'))return null;
    const current=new URL(location.href);
    const match=current.pathname.match(/^(\/search\/name\/[^/]+\/bookList)(\d+)(_\.html)$/);
    if(!match)return null;
    const next=String(Number(match[2])+1);
    const links=Array.from(document.links).filter(a=>visible(a)&&
      (a.relList.contains('next')||/^(?:下一页|下页|下一頁)[>›»]*$/.test(a.innerText.replace(/\s/g,''))));
    const choices=new Set();
    for(const a of links){
      const u=new URL(a.href);
      if(u.origin===current.origin&&u.protocol==='https:'&&!u.username&&!u.password&&!u.hash&&!u.search&&
        u.pathname===match[1]+next+match[3])choices.add(a.href);
    }
    return choices.size===1?[...choices][0]:null;
    """#
    static let readLink = checkPage + #"""
    const links=Array.from(document.querySelectorAll('a.shidu[href]')).filter(a=>visible(a)&&/试读/.test(a.innerText));
    return [...new Set(links.map(a=>a.href))];
    """#
    static let tree = checkPage + #"""
    if(location.hostname!=='readsvr.sslibrary.com'||!location.pathname.startsWith('/n/readsvr/book/chaoxing/'+ss+'/'))return 'mismatch';
    const trees=document.querySelectorAll('#ztree');
    if(trees.length>1)return 'invalid';
    const tree=trees[0];
    if(!tree)return null;
    if(!visible(tree)){
        const menu=Array.from(document.querySelectorAll('a.popMenuBtn')).filter(a=>visible(a)&&/目\s*录/.test(a.innerText));
        if(menu.length===1&&allowOpen){menu[0].click();return 'opened'}
        return null;
    }
    if(tree.matches('[aria-busy=true]')||tree.querySelector('[aria-busy=true]'))return null;
    for(const e of [tree,...tree.querySelectorAll('[ssid],[data-ssid]')]){
        for(const key of ['ssid','data-ssid'])if(e.hasAttribute(key)&&e.getAttribute(key)!==ss)return 'mismatch';
    }
    const model=window.jQuery?.fn?.zTree?.getZTreeObj('ztree');
    if(!model)return null;
    const nodes=model.transformToArray(model.getNodes());
    if(!nodes?.length)return null;
    if(nodes.length>10000)return 'invalid';
    const parents=[],rows=[],seen=new Set();
    let bytes=0,expected=model.getNodes().length;
    for(const node of nodes){
        if(!node||seen.has(node))return 'invalid';
        seen.add(node);
        const depth=node.level,title=node.name;
        if(!Number.isInteger(depth)||depth<0||depth>32||depth>parents.length||
          (depth>0&&node.getParentNode()!==parents[depth-1])||typeof title!=='string'||!title.trim()||title.length>1000)return 'invalid';
        if(node.isAjaxing||(node.isParent&&!node.children?.length))return null;
        if(node.children){
            if(!Array.isArray(node.children))return 'invalid';
            expected+=node.children.length;
        }
        if(node.page!=null && !['number','string'].includes(typeof node.page))return 'invalid';
        const p=String(node.page??'').trim();
        if(!/^(?:0|[1-9]\d{0,4})?$/.test(p)||(!Number(p)&&!node.children?.length))return 'invalid';
        bytes+=new TextEncoder().encode(title).length+depth+p.length+2;
        if(bytes>2097153)return 'invalid';
        rows.push({title,depth,page:Number(p)});
        parents.length=depth;parents.push(node);
    }
    if(expected!==nodes.length)return 'invalid';
    return {rows};
    """#
    private func link(_ source:String,args:[String:Any],prefix:String) async throws ->URL? {
        let raw=try await script(source,arguments:args)
        if raw as? String=="verify" {throw ReaderFailure("超星读书要求验证，未获取目录。")}
        if raw as? String=="conflict" {throw ReaderFailure("同一 SS 号对应的书页不唯一，未导入目录。")}
        if let paths=raw as? [String],paths.isEmpty {return nil}
        guard let paths=raw as? [String],paths.count==1,let u=URL(string:paths[0]),
              Self.trusted(u,Self.site),u.query==nil,u.path.hasPrefix("/ebook/"+prefix+"_"),
              u.path.hasSuffix(".html"),u.pathComponents.count==3 else {throw ReaderFailure("图书链接不唯一或来源不符。")}
        return u
    }
    func fetch(ss:String,title:String,on parent:NSWindow?=nil,progress:(String)->Void) async throws -> ZhejiangDirectoryResult {
        let number=try ZhejiangBookmarkCodec.ssid(ss)
        let term=title.trimmingCharacters(in:.whitespacesAndNewlines)
        guard term.isEmpty || CatalogHits.terms(["书名":term])==[term.precomposedStringWithCanonicalMapping] else {throw ReaderFailure("请用简短书名检索，或留空只核对 SS 号。")}
        let config=WKWebViewConfiguration()
        config.websiteDataStore = Self.session
        config.preferences.inactiveSchedulingPolicy = .none
        config.userContentController.add(self,contentWorld:.defaultClient,name:"readerReady")
        let ready="if(window!==window.top && location.hostname==='readsvr.sslibrary.com')setTimeout(()=>window.webkit.messageHandlers.readerReady.postMessage(true),1800)"
        config.userContentController.addUserScript(WKUserScript(source:ready,injectionTime:.atDocumentEnd,forMainFrameOnly:false,in:.defaultClient))
        web=WKWebView(frame:NSRect(x:0,y:0,width:1000,height:820),configuration:config)
        web.navigationDelegate=self
        defer {if let verification {NativeDialog.dismiss(verification)};web.stopLoading();web.navigationDelegate=nil;config.userContentController.removeAllScriptMessageHandlers();web=nil;frame=nil}
        progress("正在核对超星读书公开书目中的 SS 号…")
        var listingURL=URL(string:"https://book.chaoxing.com/")!
        if !term.isEmpty {listingURL.appendPathComponent("search/name/"+term+"/bookList1_.html")}
        var detailURL:URL?
        let pageLimit=term.isEmpty ? 1:3
        for page in 1...pageLimit {
            if page>1 {
                try await Task.sleep(nanoseconds:1_000_000_000)
                progress("正在核对超星读书检索结果第 \(page) 页…")
            }
            try await open(listingURL)
            detailURL=try await link(Self.listing,args:["ss":number,"search":!term.isEmpty],prefix:"detail")
            if detailURL != nil || page==pageLimit {break}
            let more=try await script(Self.nextResult) as? String
            if more=="verify" {throw ReaderFailure("超星读书检索需要验证，已停止。")}
            guard let more,let next=URL(string:more),Self.trusted(next,Self.site),next != listingURL else {break}
            listingURL=next
        }
        guard let detail=detailURL else {
            throw ReaderFailure(term.isEmpty ? "首页书目未列出此 SS 号。可补充书名后再检索。":"超星读书检索页未找到唯一匹配的 SS 号。可换用简短题名。")
        }
        progress("正在核对同册公开试读入口…")
        try await open(detail)
        guard let read=try await link(Self.readLink,args:[:],prefix:"read") else {throw ReaderFailure("本书未提供明确的公开试读入口。")}
        try await open(read)
        let frameDeadline=Date().addingTimeInterval(5)
        while frame==nil && !challenge {try await pause(until:frameDeadline)}
        if challenge {try await waitForVerification(on:parent,progress:progress)}
        guard let child=frame,let url=child.request.url,Self.matches(url,ss:number),
              try await script("const f=document.querySelectorAll('iframe#ifr');return f.length===1&&f[0].src===expected;",arguments:["expected":url.absoluteString]) as? Bool==true
        else {throw ReaderFailure("未能以 SS 号核实试读页，未导入目录。")}
        progress("正在读取超星读书原生目录并核对层级…")
        var last=[ZhejiangDirectoryRow](),allowOpen=true
        let end=Date().addingTimeInterval(10)
        while Date()<end {
            guard frame===child,web.url==read else {throw ReaderFailure(challenge ? "超星读书需要重新验证，本次未导入。":"试读页已经切换。")}
            if let verification,!verification.isVisible {throw CancellationError()}
            let raw=try await script(Self.tree,arguments:["ss":number,"allowOpen":allowOpen],in:child)
            guard frame===child else {throw ReaderFailure(challenge ? "超星读书需要重新验证，本次未导入。":"试读页已经切换。")}
            switch raw as? String {
            case "opened":allowOpen=false
            case "verify":throw ReaderFailure("试读页要求验证，已停止获取。")
            case "invalid","mismatch":throw ReaderFailure("原生目录层级、书号或页码无法可靠对应，未截取部分目录。")
            default:break
            }
            let rows=try ZhejiangBookmarkCodec.rows(from:raw)
            if !rows.isEmpty && rows==last {
                return ZhejiangDirectoryResult(ssid:number,rows:rows,text:ZhejiangBookmarkCodec.directoryText(rows),
                  note:"超星读书原生目录共 \(rows.count) 项。请核对正文起点、附属页和父子同页。")
            }
            last=rows
            try await pause(until:end)
        }
        throw ReaderFailure("本次公开试读未显示完整目录。")
    }
}
