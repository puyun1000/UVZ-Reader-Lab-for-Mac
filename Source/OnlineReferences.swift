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

/// Library and optional local-tool requests are separate, explicit actions.
/// Results remain editable drafts until imported and saved.
final class OnlineReferences: NSObject,NSWindowDelegate {
    let window=ChineseWindow(contentRect:NSRect(x:0,y:0,width:820,height:620),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
    let ssid=CenteredTextField(),text=ChineseTextView(),status=CenteredTextField(wrappingLabelWithString:"")
    let bookmarkButton=NSButton(title:"查询目录",target:nil,action:nil),adopt=NSButton(title:"添加到目录编辑…",target:nil,action:nil)
    private var task:Task<Void,Never>? { didSet { numberButton.isEnabled = task == nil } }
    private var directorySSID:String?,closed=false
    private lazy var numberButton=button("按号取书签…",#selector(lookupNumber))
    private let numberField=CenteredTextField()
    private var knownDX:String { (fields["DX号"] ?? "").trimmingCharacters(in:.whitespacesAndNewlines) }
    enum Mode {
        case directory, bookmarks
        var title: String { self == .bookmarks ? "补书签" : "在线目录" }
        var buttonTitle: String { self == .bookmarks ? "查询书签" : "查询目录" }
    }
    let mode: Mode
    private let sourceSSID:String
    private let fields: CatalogRecord.Fields
    var sourceBook:BookArchive? {
        didSet {
            guard let book=sourceBook,query.stringValue.isEmpty else{return}
            let values=BatchNaming.filenameValues(book.url)
            query.stringValue=CatalogRecord.isbn(values["ISBN"]) ?? values["书名"] ?? ""
        }
    }
    let query=CenteredTextField()
    let base=CenteredTextField()
    var firstBodyPage:Int? {
        guard sourceBook?.usesPDGNumbering == false else{return nil}
        return Int(base.stringValue.trimmingCharacters(in:.whitespaces))
    }
    private lazy var localButton=button("识别本书目录页…",#selector(localContents))
    private lazy var portalButton=button("连接浙图",#selector(openPortal))
    var onDirectory:((String)->Bool)?,onClosed:(()->Void)?
    init(ssid initial:String,fields:CatalogRecord.Fields = [:],mode: Mode = .directory) {
        self.mode = mode
        self.fields = fields.merging(["SS号":initial]) { old,new in new.isEmpty ? old:new }
        sourceSSID=initial
        super.init()
        ssid.stringValue=initial;ssid.placeholderString="8位SS号";ssid.widthAnchor.constraint(equalToConstant:140).isActive=true
        window.title=mode.title;window.identifier = .init("UVZDocumentDialog");window.minSize=NSSize(width:680,height:480);window.isReleasedWhenClosed=false;window.delegate=self
        for (button,action) in [(bookmarkButton,#selector(fetchDirectory)),(adopt,#selector(adoptDirectory))] {button.target=self;button.action=action;button.bezelStyle = .rounded}
        bookmarkButton.title = mode.buttonTitle
        query.placeholderString="书名或 ISBN"
        query.stringValue=CatalogHits.terms(fields).first ?? ""
        query.widthAnchor.constraint(greaterThanOrEqualToConstant:140).isActive=true
        query.setContentHuggingPriority(.init(1),for:.horizontal)
        base.placeholderString="可选"
        base.widthAnchor.constraint(equalToConstant:65).isActive=true
        let baseRow=NSStackView(views:[CenteredTextField(labelWithString:"正文第 1 页所在物理页"),base,NSView()])
        baseRow.isHidden=true
        let controls = NSStackView(views: [numberButton,CenteredTextField(labelWithString:"SS号"), ssid, query, bookmarkButton, portalButton]);controls.spacing=8;controls.heightAnchor.constraint(equalToConstant:28).isActive=true
        let explanation = CenteredTextField(wrappingLabelWithString: "按 SS 或 DX 号查本机书库，或选择原工具联网。书名或 ISBN 用于浙图查询。本机识别无需联网。")
        explanation.font = .systemFont(ofSize:12);explanation.textColor = .secondaryLabelColor
        let scroll=ocrTextScroll(text,editable:true,font:.monospacedSystemFont(ofSize:13,weight:.regular));scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant:240).isActive=true;scroll.setContentHuggingPriority(.init(1),for:.vertical)
        status.font = .systemFont(ofSize:12)
        let bottom = NSStackView(views: [adopt,button("导入原生目录…",#selector(importFile)),localButton,button(mode == .bookmarks ? "复制书签" : "复制目录",#selector(copyDirectory)),NSView(),button("关闭",#selector(close))]);bottom.spacing=8;bottom.heightAnchor.constraint(equalToConstant:28).isActive=true
        let credit=CenteredTextField(labelWithAttributedString:NSAttributedString(string:"浙江图书馆 · 读秀入口",attributes:[.link:CatalogBrowser.portal]));credit.allowsEditingTextAttributes=true;credit.isSelectable=true;credit.font = .systemFont(ofSize:11)
        let root=NSStackView(views:[controls,explanation,scroll,baseRow,status,credit,bottom]);root.orientation = .vertical;root.distribution = .fill;root.alignment = .leading;root.spacing=12;root.translatesAutoresizingMaskIntoConstraints=false;let host=NSView();window.contentView=host;host.addSubview(root)
        for v in [controls,explanation,scroll,baseRow,status,bottom] {v.widthAnchor.constraint(equalTo:root.widthAnchor).isActive=true;if v !== scroll {v.setContentHuggingPriority(.required,for:.vertical)}}
        NSLayoutConstraint.activate([root.leadingAnchor.constraint(equalTo:host.leadingAnchor,constant:20),root.trailingAnchor.constraint(equalTo:host.trailingAnchor,constant:-20),root.topAnchor.constraint(equalTo:host.topAnchor,constant:16),root.bottomAnchor.constraint(equalTo:host.bottomAnchor,constant:-16)])
        status.stringValue="查询结果可核对后导入目录草稿；只有在目录编辑器保存后才改动图书。";adopt.isEnabled=false
    }
    private func button(_ title:String,_ action:Selector)->NSButton {let b=NSButton(title:title,target:self,action:action);b.bezelStyle = .rounded;return b}
    func show(on parent:NSWindow? = nil) {base.superview?.isHidden=sourceBook?.usesPDGNumbering != false;localButton.isHidden=sourceBook==nil;adopt.isHidden=onDirectory == nil;if let parent {NativeDialog.present(window,on:parent)} else {window.center();window.makeKeyAndOrderFront(nil)};window.contentView?.layoutSubtreeIfNeeded()}
    @objc private func selectKind(_ choice:NSSegmentedControl) {
        numberField.placeholderString=choice.selectedSegment==0 ? "8 位 SS 号":"DX 号，保留前导零"
        numberField.stringValue=choice.selectedSegment==0 ? ssid.stringValue:knownDX
    }
    @objc private func lookupNumber() {
        guard task==nil else{return}
        let key="BookmarkLibraryFolder"
        let saved=UserDefaults.standard.url(forKey:key)
        let alert=NSAlert()
        alert.messageText="按号取书签"
        alert.informativeText="本机查找同册其他 UVZ、ZIP 内的原生目录，包含子文件夹。查不到时不会自动联网。\n书库："+(saved?.path ?? "首次查询时选择文件夹")
            + (text.string.isEmpty ? "" : "\n成功后将替换当前预览文字，请先复制需要保留的内容。")
        let choice=NSSegmentedControl(labels:["SS 号","DX 号"],trackingMode:.selectOne,target:self,action:#selector(selectKind(_:)))
        choice.selectedSegment=ssid.stringValue.isEmpty && !knownDX.isEmpty ? 1:0
        selectKind(choice)
        let row=NSStackView(views:[choice,numberField])
        row.frame=NSRect(x:0,y:0,width:330,height:30)
        alert.accessoryView=row
        alert.addButton(withTitle:saved==nil ? "选择书库并查找…":"查本机书库")
        alert.addButton(withTitle:"取消")
        alert.addButton(withTitle:"原工具联网…")
        if saved != nil {alert.addButton(withTitle:"更换书库…")}
        let response=alert.runModal()
        guard response != .alertSecondButtonReturn,response.rawValue>=1000 else{return}
        let kind=choice.selectedSegment==0 ? "SS":"DX"
        let value=numberField.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        do {try NumberDirectory.validate(kind,value)} catch {status.stringValue=error.localizedDescription;return}
        if response == .alertThirdButtonReturn {
            guard NumberDirectory.installed else {status.stringValue=NumberDirectory.missing;return}
            let consent=NSAlert()
            consent.messageText="用《自动解压合成PDF》5.3.2 查询书签"
            consent.informativeText="将启动本机 Windows 工具。Reader Lab 仅传入所选书号，不发送图书或账号。原工具会访问第三方服务，部分通信使用明文 HTTP。请确认有权使用并核对册次。"
            consent.addButton(withTitle:"启动并查询");consent.addButton(withTitle:"取消")
            if consent.runModal() == .alertFirstButtonReturn {requestNumber(kind,value)}
        } else if let saved,response == .alertFirstButtonReturn {
            requestNumber(kind,value,library:saved)
        } else {
            let panel=NSOpenPanel()
            panel.canChooseDirectories=true;panel.canChooseFiles=false;panel.directoryURL=saved
            panel.prompt="选择并查找"
            guard panel.runModal() == .OK,let folder=panel.url else{return}
            UserDefaults.standard.set(folder,forKey:key)
            requestNumber(kind,value,library:folder)
        }
    }
    @MainActor private func fromLibrary(_ folder:URL,kind:String,value:String) async throws {
        let ss=sourceSSID,dx=knownDX,exclude=sourceBook?.url
        let work=Task.detached(priority:.userInitiated) {
            try LibraryDirectory.find(folder,kind:kind,number:value,ss:ss,dx:dx,excluding:exclude)
        }
        let result=try await withTaskCancellationHandler(operation:{try await work.value},onCancel:{work.cancel()})
        guard !closed,!Task.isCancelled else{return}
        guard var match=result.candidates.first else {
            throw ReaderFailure("未找到同册目录。查过 \(result.scanned) 个其他压缩包，\(result.conflicts) 个书号冲突，\(result.skipped) 个读取失败。可更换书库。")
        }
        if result.candidates.count>1 {
            let alert=NSAlert(),list=NSPopUpButton(frame:NSRect(x:0,y:0,width:440,height:28))
            alert.messageText="选择同册目录来源"
            for (i,item) in result.candidates.enumerated() {
                let name=item.url.path.hasPrefix(folder.path) ? String(item.url.path.dropFirst(folder.path.count)):item.url.path
                list.addItem(withTitle:"\(i+1) · "+name)
            }
            alert.accessoryView=list;alert.addButton(withTitle:"预览");alert.addButton(withTitle:"取消")
            guard alert.runModal() == .alertFirstButtonReturn else {status.stringValue="已取消选择。";return}
            match=result.candidates[list.indexOfSelectedItem]
        }
        let chosen=match,pages=sourceBook?.pages ?? []
        let content=try await Task.detached(priority:.userInitiated){try LibraryDirectory.load(chosen,pages:pages)}.value
        guard !closed,!Task.isCancelled else{return}
        receiveDirectory(content,ssid:kind=="SS" ? value:ss)
        status.stringValue="本机书库 · \(content.split(separator:"\n").count) 条，请核对册次、层级和跳页。来源："+chosen.url.lastPathComponent
    }
    func requestNumber(_ kind:String,_ value:String,library:URL?=nil) {
        guard !closed,task==nil else{return}
        let expected=kind=="SS" ? sourceSSID:knownDX
        guard expected.isEmpty || expected==value else {
            status.stringValue="输入的 \(kind) 号与本书不符，请先核对本书图书信息。";return
        }
        directorySSID=nil;adopt.isEnabled=false
        bookmarkButton.isEnabled=false;portalButton.isEnabled=false;localButton.isEnabled=false
        text.isEditable=false;ssid.isEnabled=false;query.isEnabled=false
        status.stringValue=library != nil ? "正在查找本机同册目录… 关闭本窗口可取消。":"正在联动原工具查询 \(kind) \(value)… 关闭本窗口可取消。"
        task=Task { @MainActor [weak self] in
            guard let self,!closed else{return}
            defer {finish()}
            do {
                if let library {try await fromLibrary(library,kind:kind,value:value);return}
                let work=Task.detached(priority:.userInitiated) { try NumberDirectory.fetch(kind,value) }
                let result=try await withTaskCancellationHandler(operation:{try await work.value},onCancel:{work.cancel()})
                guard !closed,!Task.isCancelled else{return}
                receiveDirectory(result,ssid:kind=="SS" ? value:sourceSSID)
                status.stringValue="\(kind) \(value) · 原工具返回 \(result.split(separator:"\n").count) 条。请核对同册、层级和实际跳页，再添加到草稿。"
            } catch {
                if !closed {status.stringValue=error.localizedDescription+(text.string.isEmpty ? "":" 原有文字仅保留供复制。")}
            }
        }
    }
    @objc func openPortal() {
        guard task==nil else{return}
        bookmarkButton.isEnabled=false;localButton.isEnabled=false;portalButton.isEnabled=false
        task=Task { @MainActor [weak self] in
            guard let self else{return}
            do {try await CatalogBrowser.shared.connect(on:window,source:.zhejiang){ [weak self] in self?.status.stringValue=$0 }}
            catch {if !closed {status.stringValue=error.localizedDescription}}
            finish()
        }
    }
    @objc private func importFile() {
        guard task==nil else{return}
        let panel=NSOpenPanel()
        panel.title="导入同册原生目录"
        panel.message="选择 BookContents.dat、原工具 TAB 文本、五段式 TXT 或超星 XML、JSON，导入后请核对书名和页码。"
        panel.allowsMultipleSelection=false
        guard panel.runModal() == .OK,let url=panel.url else{return}
        do {
            let ext=url.pathExtension.lowercased()
            guard ["xml","dat","txt","json"].contains(ext),let size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize,
                  size<=2_097_152 else {throw ReaderFailure("请选择不超过 2 MB 的 DAT、TXT、XML 或 JSON 目录文件。")}
            let bytes=try Data(contentsOf:url)
            let stem=url.deletingPathExtension().lastPathComponent
            if ext=="txt",stem.hasSuffix("_bookmark"),!sourceSSID.isEmpty,
               String(stem.dropLast(9)) != sourceSSID {throw ReaderFailure("书签文件名中的 SS 号与本书不符。")}
            let value:String
            if ext=="json" {
                value=try NativeDirectory.jsonDirectory(bytes,expectedDX:knownDX,expectedSS:sourceSSID)
            } else if ext=="txt",let raw=String(data:bytes,encoding:.utf8),raw.contains("\t"),!raw.contains("|") {
                value=try NumberDirectory.parseText(raw.replacingOccurrences(of:"\u{feff}",with:""))
            } else {value=try NativeDirectory.parse(bytes,xml:ext=="xml",pages:sourceBook?.pages ?? [],expectedSS:sourceSSID,expectedDX:knownDX)}
            text.string=value
            directorySSID=sourceSSID
            adopt.isEnabled=onDirectory != nil
            status.stringValue="已导入 "+url.lastPathComponent+"。外部目录需人工核实是否与本书同册。"
        } catch {status.stringValue=error.localizedDescription}
    }
    @objc private func localContents() {
        guard task==nil,let book=sourceBook else{return}
        let pages=book.pages.indices.filter{book.pages[$0].key.group==4}
        let prompt=NSAlert();prompt.messageText="识别本书的目录页"
        prompt.informativeText="填写阅读器中的物理页码范围，例如 3–6。结果可在窗口中核对后添加到目录。"
        let field=CenteredTextField(frame:NSRect(x:0,y:0,width:240,height:26))
        if let a=pages.first,let b=pages.last,b-a+1==pages.count {field.stringValue="\(a+1)–\(b+1)"}
        prompt.accessoryView=field;prompt.addButton(withTitle:"识别");prompt.addButton(withTitle:"取消")
        guard prompt.runModal() == .alertFirstButtonReturn else{return}
        let parts=field.stringValue.components(separatedBy:CharacterSet(charactersIn:"-–—至"))
        guard parts.count<=2,let a=Int(parts[0].trimmingCharacters(in:.whitespaces)),let b=Int(parts.last!.trimmingCharacters(in:.whitespaces)),a>=1,b>=a,b<=book.pages.count else {
            status.stringValue="页码范围无效，请填写 1 至 \(book.pages.count) 以内的物理页码。";return
        }
        recognizePages(a...b,in:book)
    }
    func recognizePages(_ pages:ClosedRange<Int>,in book:BookArchive) {
        guard task==nil,sourceBook === book,pages.lowerBound>=1,pages.upperBound<=book.pages.count else{return}
        bookmarkButton.isEnabled=false;localButton.isEnabled=false;portalButton.isEnabled=false;adopt.isEnabled=false
        text.isEditable=false;ssid.isEnabled=false
        task=Task { @MainActor [weak self] in
            guard let self else{return}
            var result=[String](),missed=[Int]()
            for page in pages {
                if Task.isCancelled || closed {return}
                status.stringValue="正在识别目录，物理第 \(page) 页…"
                let value=await Task.detached(priority:.userInitiated) {
                    autoreleasepool { () -> String in
                        guard let image=try? book.pageImage(at:page-1,thumbnailLimit:2600) else{return ""}
                        return (try? ContentsRegionRecognizer.recognize(image)) ?? ""
                    }
                }.value
                if value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {missed.append(page)} else {result.append(value)}
            }
            guard !closed,!Task.isCancelled else{return}
            if result.isEmpty {status.stringValue="所选页面未识别出目录文字。";adopt.isEnabled=directorySSID != nil && onDirectory != nil && directorySSID==sourceSSID}
            else {
                receiveDirectory(ContentsOCRText.prepare(result.joined(separator:"\n")),ssid:sourceSSID)
                status.stringValue="已识别本书目录页，请核对标题、层级和页码。"+(missed.isEmpty ? "" : "未读出物理页 "+missed.map(String.init).joined(separator:"、"))
            }
            finish()
        }
    }
    @objc func fetchDirectory() {
        let value=ssid.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        do {
            let target=try ZhejiangBookmarkCodec.ssid(value)
            guard task==nil else{return}
            bookmarkButton.isEnabled=false;localButton.isEnabled=false;portalButton.isEnabled=false;adopt.isEnabled=false;ssid.isEnabled=false
            text.isEditable=false;query.isEnabled=false
            directorySSID=nil
            status.stringValue="正在准备通过浙图获取目录…"
            var fields=self.fields
            let term=query.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
            if term != CatalogHits.terms(fields).first {
                fields["ISBN"]=CatalogRecord.isbn(term)
                fields["书名"]=fields["ISBN"]==nil ? term:nil
            }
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
                    if !result.note.isEmpty {self.status.stringValue=result.note}
                    self.finish()
                } catch {
                    guard !self.closed else {return}
                    self.status.stringValue = (error is CancellationError ? "查询已取消" : error.localizedDescription) + (self.text.string.isEmpty ? "" : " 原有内容仅保留供复制。")
                    self.finish()
                }
            }
        } catch {status.stringValue=error.localizedDescription}
    }
    private func finish() {task=nil;if !closed {
        text.isEditable=true;query.isEnabled=true
        adopt.isEnabled=onDirectory != nil && directorySSID != nil && (sourceSSID.isEmpty || directorySSID==sourceSSID)
        bookmarkButton.isEnabled=true;ssid.isEnabled=true;portalButton.isEnabled=true;localButton.isEnabled=true}}
    func receiveDirectory(_ content:String,ssid value:String) {
        guard !closed else{return}
        text.string=content;directorySSID=value
        adopt.isEnabled=onDirectory != nil && (sourceSSID.isEmpty || sourceSSID==value)
        status.stringValue=adopt.isEnabled ? "目录已获取，点「添加到目录编辑」核对页码和层级。" : "查询号与当前图书不一致，可复制结果核对。"
    }
    @objc func adoptDirectory() {
        guard task==nil,let directorySSID,(sourceSSID.isEmpty || directorySSID == sourceSSID),!text.string.isEmpty else{return}
        if let book=sourceBook,!book.usesPDGNumbering,!base.stringValue.isEmpty,
           !(1...book.pages.count).contains(firstBodyPage ?? 0) {
            status.stringValue="请填写正文第 1 页对应的有效物理页码。"
            return
        }
        if onDirectory?(text.string) != true {status.stringValue="请先处理编辑器中的提示，再添加目录。"}
    }
    @objc func copyDirectory() {NSPasteboard.general.clearContents();NSPasteboard.general.setString(text.string,forType:.string)}
    @objc func close() {closed=true;CatalogBrowser.shared.cancel(window);task?.cancel();task=nil;NativeDialog.dismiss(window);onClosed?()}
    func windowShouldClose(_ sender:NSWindow)->Bool {close();return false}
}
