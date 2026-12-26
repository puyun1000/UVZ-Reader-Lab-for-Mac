import AppKit

/// Converts the five-field bookmark record format (title | path | page | reserved | page type)
/// into editable TAB-indented directory text with page-type prefixes.
enum OnlineReferenceClient {
    static func directoryText(_ input:String)->String {
        let lines=input.replacingOccurrences(of:"\u{feff}",with:"").components(separatedBy:.newlines)
        let converted=lines.map {line -> String in
            let parts=line.components(separatedBy:"|")
            guard parts.count>=5,let type=Int(parts[4]),(0...PageKey.prefixes.count).contains(type),let number=Int(parts[2]) else{return line}
            let path=parts[1],level=max(0,path.count/2-1)
            if type == 0,number == 0 {return String(repeating:"\t",count:min(32,level))+parts[0]}
            guard type>0 else {return line}
            let prefix=PageKey.prefixes[type-1]
            return String(repeating:"\t",count:min(32,level))+parts[0]+"\t"+prefix+parts[2]
        }.joined(separator:"\n")
        return ContentsOCRText.prepare(converted)
    }
}

/// Queries occur only on a button press. Directory entries are read inside the
/// reader's own authorized Zhejiang Library web session; there is no third-party
/// bookmark service and no in-app quota. Results remain reference material until
/// explicitly imported into a directory draft and saved.
final class OnlineReferences: NSObject,NSWindowDelegate {
    let window=ChineseWindow(contentRect:NSRect(x:0,y:0,width:820,height:620),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
    let ssid=CenteredTextField(),text=ChineseTextView(),status=CenteredTextField(wrappingLabelWithString:"")
    let bookmarkButton=NSButton(title:"查询目录",target:nil,action:nil),adopt=NSButton(title:"添加到目录编辑…",target:nil,action:nil)
    private var task:Task<Void,Never>?,directorySSID:String?,closed=false
    enum Mode {
        case directory, bookmarks
        var title: String { self == .bookmarks ? "补书签" : "在线目录" }
        var buttonTitle: String { self == .bookmarks ? "查询书签" : "查询目录" }
    }
    let mode: Mode
    private let sourceSSID:String
    private let fields: CatalogRecord.Fields
    var onDirectory:((String)->Bool)?,onClosed:(()->Void)?
    init(ssid initial:String,fields:CatalogRecord.Fields = [:],mode: Mode = .directory) {
        self.mode = mode
        self.fields = fields
        sourceSSID=initial
        super.init()
        ssid.stringValue=initial;ssid.placeholderString="8位SS号";ssid.widthAnchor.constraint(equalToConstant:140).isActive=true
        window.title=mode.title;window.identifier = .init("UVZDocumentDialog");window.minSize=NSSize(width:680,height:480);window.isReleasedWhenClosed=false;window.delegate=self
        for (button,action) in [(bookmarkButton,#selector(fetchDirectory)),(adopt,#selector(adoptDirectory))] {button.target=self;button.action=action;button.bezelStyle = .rounded}
        bookmarkButton.title = mode.buttonTitle
        let controls = NSStackView(views: [CenteredTextField(labelWithString:"SS号"), ssid, bookmarkButton, NSView(),button("打开浙图入口",#selector(openPortal))]);controls.spacing=8;controls.heightAnchor.constraint(equalToConstant:28).isActive=true
        let explanation = CenteredTextField(wrappingLabelWithString: "在浙江图书馆读者授权会话中检索并读取目录，不经过第三方书签服务，不设应用内次数限制。未登录时需要先在浙图网页完成登录。")
        explanation.font = .systemFont(ofSize:12);explanation.textColor = .secondaryLabelColor
        let scroll=ocrTextScroll(text,editable:true,font:.monospacedSystemFont(ofSize:13,weight:.regular));scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant:240).isActive=true;scroll.setContentHuggingPriority(.init(1),for:.vertical)
        status.font = .systemFont(ofSize:12)
        let bottom = NSStackView(views: [adopt,button(mode == .bookmarks ? "复制书签" : "复制目录",#selector(copyDirectory)),NSView(),button("关闭",#selector(close))]);bottom.spacing=8;bottom.heightAnchor.constraint(equalToConstant:28).isActive=true
        let credit=CenteredTextField(labelWithAttributedString:NSAttributedString(string:"浙江图书馆 · 读秀入口",attributes:[.link:CatalogBrowser.portal]));credit.allowsEditingTextAttributes=true;credit.isSelectable=true;credit.font = .systemFont(ofSize:11)
        let root=NSStackView(views:[controls,explanation,scroll,status,credit,bottom]);root.orientation = .vertical;root.distribution = .fill;root.alignment = .leading;root.spacing=12;root.translatesAutoresizingMaskIntoConstraints=false;let host=NSView();window.contentView=host;host.addSubview(root)
        for v in [controls,explanation,scroll,status,bottom] {v.widthAnchor.constraint(equalTo:root.widthAnchor).isActive=true;if v !== scroll {v.setContentHuggingPriority(.required,for:.vertical)}}
        NSLayoutConstraint.activate([root.leadingAnchor.constraint(equalTo:host.leadingAnchor,constant:20),root.trailingAnchor.constraint(equalTo:host.trailingAnchor,constant:-20),root.topAnchor.constraint(equalTo:host.topAnchor,constant:16),root.bottomAnchor.constraint(equalTo:host.bottomAnchor,constant:-16)])
        status.stringValue="查询结果可核对后导入目录草稿；只有在目录编辑器保存后才改动图书。";adopt.isEnabled=false
    }
    private func button(_ title:String,_ action:Selector)->NSButton {let b=NSButton(title:title,target:self,action:action);b.bezelStyle = .rounded;return b}
    func show(on parent:NSWindow? = nil) {adopt.isHidden=onDirectory == nil;if let parent {NativeDialog.present(window,on:parent)} else {window.center();window.makeKeyAndOrderFront(nil)};window.contentView?.layoutSubtreeIfNeeded()}
    @objc func openPortal() {NSWorkspace.shared.open(CatalogBrowser.portal)}
    @objc func fetchDirectory() {
        let value=ssid.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        do {
            let target=try ZhejiangBookmarkCodec.ssid(value)
            task?.cancel()
            bookmarkButton.isEnabled=false;adopt.isEnabled=false;ssid.isEnabled=false
            text.string="";directorySSID=nil
            status.stringValue="正在准备通过浙图获取目录…"
            let fields=self.fields
            task=Task { @MainActor [weak self] in
                guard let self else {return}
                do {
                    let result=try await CatalogBrowser.shared.fetchDirectory(ssid:target,fields:fields,on:self.window) { [weak self] message in
                        guard let self,!self.closed else {return}
                        self.status.stringValue=message
                    }
                    try Task.checkCancellation()
                    guard !self.closed else {return}
                    self.receiveDirectory(result.text,ssid:target)
                    self.finish()
                } catch {
                    guard !self.closed else {return}
                    self.status.stringValue = error is CancellationError ? "查询已取消" : error.localizedDescription
                    self.finish()
                }
            }
        } catch {status.stringValue=error.localizedDescription}
    }
    private func finish() {task=nil;if !closed {bookmarkButton.isEnabled=true;ssid.isEnabled=true}}
    func receiveDirectory(_ content:String,ssid value:String) {
        guard !closed else{return}
        text.string=OnlineReferenceClient.directoryText(content);directorySSID=value
        adopt.isEnabled=onDirectory != nil && (sourceSSID.isEmpty || sourceSSID==value)
        status.stringValue=adopt.isEnabled ? "目录已获取，点「添加到目录编辑」核对页码和层级。" : "查询号与当前图书不一致，可复制结果核对。"
    }
    @objc func adoptDirectory() {guard let directorySSID,(sourceSSID.isEmpty || directorySSID == sourceSSID),!text.string.isEmpty else{return};let imported=onDirectory?(text.string) ?? false;status.stringValue=imported ? "已追加到全部类型的目录草稿，可撤销；请核对后保存。" : "暂时无法追加，请先处理目录编辑器中的提示或重新打开查询窗口。"}
    @objc func copyDirectory() {NSPasteboard.general.clearContents();NSPasteboard.general.setString(text.string,forType:.string)}
    @objc func close() {closed=true;task?.cancel();task=nil;NativeDialog.dismiss(window);onClosed?()}
    func windowShouldClose(_ sender:NSWindow)->Bool {close();return false}
}
