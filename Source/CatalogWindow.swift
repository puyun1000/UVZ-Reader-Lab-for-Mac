import AppKit

/// One review window per draft. The parent checks the original target again on adoption.
final class CatalogWindow:NSObject,NSWindowDelegate {
    private final class TopClipView:NSClipView {override var isFlipped:Bool {true}}
    typealias Fields = CatalogRecord.Fields
    let window=ChineseWindow(contentRect:NSRect(x:0,y:0,width:880,height:600),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
    private let original:Fields
    let picker=SourcePicker()
    private let recommendation=NSTextField(labelWithString:"")
    private let query=CenteredTextField()
    private let results=NSPopUpButton()
    let list=NSScrollView()
    var visibleFields:Int { choices.values.filter{ !$0.visibleRect.isEmpty }.count }
    private let status=NSTextField(wrappingLabelWithString:"")
    private let message=NSTextField(wrappingLabelWithString:"")
    private let apply=NSButton(title:"填入草稿",target:nil,action:nil)
    private let batch=NSButton(title:"匹配书单…",target:nil,action:nil)
    private var choices=[String:NSButton]()
    private var usedBrowser=false
    private var lookup:Task<Void,Never>?
    private let search=NSButton(title:"检索",target:nil,action:nil)
    private(set) var records=[CatalogRecord]()
    var onApply:((Fields)->Bool)?
    var onBatch:(([CatalogRecord])->String)?
    var onClose:(()->Void)?
    static func embed(_ view:NSView,in window:NSWindow) {
        let box=NSView();window.contentView=box;box.addSubview(view);view.translatesAutoresizingMaskIntoConstraints=false
        NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo:box.leadingAnchor,constant:18),
            view.trailingAnchor.constraint(equalTo:box.trailingAnchor,constant:-18),
            view.topAnchor.constraint(equalTo:box.topAnchor,constant:16),view.bottomAnchor.constraint(equalTo:box.bottomAnchor,constant:-16)])
    }
    init(fields:Fields,title:String,isBatch:Bool=false,source:CatalogSource = .automatic) {
        original=fields
        super.init()
        window.title="检索与导入题录 — "+title;window.isReleasedWhenClosed=false;window.delegate=self
        window.minSize=NSSize(width:760,height:480)
        query.stringValue=CatalogRecord.isbn(fields["ISBN"]) ?? fields["书名"] ?? ""
        query.placeholderString="ISBN 或书名";query.setAccessibilityLabel("检索词")
        query.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        search.target=self;search.action = #selector(online)
        query.target=self;query.action = #selector(online)
        picker.source=source
        picker.target=self;picker.action = #selector(changeSite)
        recommendation.stringValue=CatalogSource.recommendation(fields).1
        if let region=PublicationRegion.infer(fields).0 {
            recommendation.stringValue=region.rawValue+" · "+CatalogSource.automatic.priority(fields).map(\.rawValue).joined(separator:" → ")
        }
        recommendation.toolTip=recommendation.stringValue
        recommendation.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        recommendation.textColor = .secondaryLabelColor
        recommendation.lineBreakMode = .byTruncatingTail
        let routing=NamingFormLayout.row([NSTextField(labelWithString:"检索来源"),picker,recommendation,NSView(),
            NSButton(title:"登录并查读秀…",target:self,action:#selector(loginDuxiu))])
        let top=NamingFormLayout.row([query,search,ReferenceSite.menu("更多网站",action:#selector(external(_:)),target:self),NSButton(title:"检索网页…",target:self,action:#selector(browse)),
            NSButton(title:"粘贴题录",target:self,action:#selector(pasteRecord)),
            NSButton(title:"导入文件…",target:self,action:#selector(openFile))])
        results.target=self;results.action = #selector(render)
        results.cell?.lineBreakMode = .byTruncatingTail
        results.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        results.addItem(withTitle:"等待题录");results.isEnabled=false
        message.stringValue="可粘贴单条题录或带表头的表格，支持 UTF-8、GBK 文本和 BookInfo.dat。"
        message.textColor = .secondaryLabelColor
        list.contentView=TopClipView()
        list.hasVerticalScroller=true;list.borderType = .bezelBorder;list.autohidesScrollers=true
        list.heightAnchor.constraint(greaterThanOrEqualToConstant:130).isActive=true
        let a=NamingFormLayout.heading("采用字段"),b=NamingFormLayout.heading("当前图书信息"),c=NamingFormLayout.heading("来源值")
        let header=NamingFormLayout.row([a,b,c])
        a.widthAnchor.constraint(equalToConstant:136).isActive=true;b.widthAnchor.constraint(equalTo:c.widthAnchor).isActive=true
        status.stringValue="核实书名、版次与卷册后再采用。仅填入当前草稿，不会立即改写文件。"
        status.textColor = .secondaryLabelColor
        apply.target=self;apply.action = #selector(adopt);apply.isEnabled=false
        batch.target=self;batch.action = #selector(matchBatch);batch.isHidden = !isBatch;batch.isEnabled=false
        let cancel=NSButton(title:"取消",target:self,action:#selector(close));cancel.keyEquivalent="\u{1b}"
        let footer=NamingFormLayout.row([batch,NSView(),cancel,apply])
        let stack=NamingFormLayout.column([routing,top,message,results,header,list,status,footer],spacing:12)
        Self.embed(stack,in:window)
    }
    func show(on parent:NSWindow){NativeDialog.present(window,on:parent)}
    @objc private func changeSite(){
        cancelSearch()
        _=beginImport()
        message.stringValue="点击检索读取候选，或打开检索网页选定版本。"
    }
    @objc private func online(){
        if lookup != nil {cancelSearch();message.stringValue="已停止检索";return}
        let term=query.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !term.isEmpty else {status.stringValue="请填写 ISBN 或书名";return}
        let source=picker.source
        guard source.resolve(original) != nil else {message.stringValue="请先在上方指定检索来源。";return}
        let id=beginImport()
        usedBrowser=true;search.title="停止"
        lookup=Task { @MainActor [weak self] in
            guard let self else {return}
            defer {if self.importID==id {self.lookup=nil;self.search.title="检索"}}
            do {
                let hits=try await CatalogRun().search(source,fields:self.original,on:self.window,query:term){ self.message.stringValue=$0 }
                guard self.importID==id,!Task.isCancelled else {return}
                self.load(hits.records)
            } catch {
                if self.importID==id {self.message.stringValue=error is CancellationError ? "已停止检索":error.localizedDescription}
            }
        }
    }
    private func cancelSearch(){
        lookup?.cancel();lookup=nil;search.title="检索"
        if usedBrowser {CatalogSource.cancel(window)}
    }
    @objc private func loginDuxiu(){
        if lookup != nil {cancelSearch()}
        let source:CatalogSource=picker.source.duxiu ? picker.source:.zhejiang
        let term=query.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        let token=term.isEmpty ? UUID():beginImport()
        importID=token;usedBrowser=true;search.title="停止"
        lookup=Task { @MainActor [weak self] in
            guard let self else {return}
            defer {if self.importID==token {self.lookup=nil;self.search.title="检索"}}
            let report:(String)->Void={ [weak self] text in
                if let self,self.importID==token {self.message.stringValue=text}
            }
            do {
                try await CatalogBrowser.shared.connect(on:self.window,source:source,progress:report)
                guard self.importID==token,!term.isEmpty,!Task.isCancelled else {return}
                let hits=try await CatalogBrowser.shared.search(self.original,on:self.window,query:term,source:source,progress:report)
                guard self.importID==token,!Task.isCancelled else {return}
                self.load(hits.records)
            } catch {report(error is CancellationError ? "已取消登录或检索":error.localizedDescription)}
        }
    }
    @objc private func external(_ item:NSMenuItem) {
        let term=query.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        let site=ReferenceSite.allCases[item.tag]
        guard let url=site.url(term) else {message.stringValue="请填写单本书的 ISBN 或书名。";return}
        let alert=NSAlert()
        alert.messageText="在浏览器中检索"+site.rawValue
        alert.informativeText="仅使用以下检索词打开网页，请核对后继续。\n"+term
        alert.addButton(withTitle:"打开");alert.addButton(withTitle:"取消")
        guard alert.runModal() == .alertFirstButtonReturn else {return}
        cancelSearch()
        message.stringValue=NSWorkspace.shared.open(url) ? "核对版本后，复制“书名：…”等逐行字段，用“粘贴题录”比对。":"未能打开浏览器。"
    }
    @objc private func browse(){openWebsite(picker.source.resolve(original))}
    private func openWebsite(_ selection:CatalogSource?){
        cancelSearch()
        usedBrowser=true
        let term=query.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        guard let source=selection else {message.stringValue="请先指定检索来源。";return}
        guard source.duxiu || !term.isEmpty else {message.stringValue="请填写 ISBN 或书名。";return}
        let token=UUID();importID=token
        let consume:([CatalogRecord])->Void={ [weak self] rows in
            guard let self,self.importID==token else {return}
            self.load(rows)
        }
        do {
            if source.duxiu {try CatalogBrowser.shared.browse(on:window,source:source,receive:consume)}
            else {try SiteBrowser.shared.browse(source,term:term,parent:window,receive:consume)}
        }
        catch {status.stringValue=error.localizedDescription}
    }
    @objc private func pasteRecord(){
        let text=NSPasteboard.general.string(forType:.string) ?? ""
        let job=beginImport()
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let result=Result { try CatalogRecord.parse(text) }
            DispatchQueue.main.async { self?.finishImport(result,job:job) }
        }
    }
    private func beginImport()->UUID {
        if lookup != nil {cancelSearch()}
        importID=UUID();records=[];choices=[:];results.removeAllItems();results.isEnabled=false
        list.documentView=nil;status.stringValue=""
        message.stringValue="正在读取题录…";apply.isEnabled=false;batch.isEnabled=false
        return importID
    }
    private func finishImport(_ parsed:Result<[CatalogRecord],Error>,job:UUID){
        guard importID==job,window.isVisible else {return}
        do {load(try parsed.get())} catch {fail(error)}
    }
    private func fail(_ error:Error){
        if lookup != nil {cancelSearch()}
        importID=UUID();records=[];results.removeAllItems();results.isEnabled=false;list.documentView=nil
        choices=[:];apply.isEnabled=false;batch.isEnabled=false;message.stringValue=error.localizedDescription;status.stringValue=""
    }
    @objc private func openFile(){
        let panel=NSOpenPanel();panel.title="导入 BookInfo.dat 或制表符题录";panel.allowsMultipleSelection=true
        guard panel.runModal() == .OK else {return}
        let urls=panel.urls
        guard urls.count<=200 else {fail(ReaderFailure("每次最多选择 200 个文件。"));return}
        let job=beginImport()
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let parsed=Result { () throws -> [CatalogRecord] in
                var all=[CatalogRecord]()
                for url in urls {
                    let limits=try url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
                    guard limits.isRegularFile==true,let size=limits.fileSize,size<=2097152,
                          let text=BookArchive.legacyText(try Data(contentsOf:url)) else {throw ReaderFailure("请选择不超过 2 MB 的 UTF-8 或 GBK 题录文件。")}
                    all += try CatalogRecord.parse(text)
                    guard all.count<=2000 else {throw ReaderFailure("一次最多导入 2000 条题录。")}
                }
                return all
            }
            DispatchQueue.main.async { self?.finishImport(parsed,job:job) }
        }
    }
    private var importID=UUID()
    func load(_ input:[CatalogRecord]) {
        lookup=nil;search.title="检索"
        importID=UUID();records=input;results.removeAllItems()
        var hits=[Int]()
        for (i,record) in input.enumerated() {
            let desc=["书名","版本说明","作者","出版社","出版日期","数字版次","页数","ISBN"].compactMap{record.values[$0]}.joined(separator:" · ")
            results.addItem(withTitle:"\(i+1)　"+record.source+" · "+(desc.isEmpty ? "编号信息":desc))
            if record.matches(original) {hits.append(i)}
        }
        results.isEnabled = !input.isEmpty;batch.isEnabled = !input.isEmpty && input.first?.comparison == nil
        if input.isEmpty {list.documentView=nil;apply.isEnabled=false;message.stringValue="未检索到题录，可更改检索词重试。";return}
        if input.first?.comparison != nil {results.selectItem(at:0)}
        else if hits.count==1 {results.selectItem(at:hits[0])}
        else if input.count>1 {results.addItem(withTitle:"请选择对应版本");results.selectItem(at:input.count);results.lastItem?.isEnabled=false}
        render()
    }
    @objc func render() {
        list.documentView=nil;choices=[:];apply.isEnabled=false
        message.stringValue="共 \(records.count) 条题录。仅推荐补入缺项，覆盖现有值和采用推算的 SS 号须手动勾选。"
        guard records.indices.contains(results.indexOfSelectedItem) else {status.stringValue="请选择要核对的版本。";return}
        let record=records[results.indexOfSelectedItem], diff=record.conflicts(original)
        let missing=record.missing(original)
        let notices=[record.warning,diff.isEmpty ? "" : "请核对差异："+diff.joined(separator:"、"),record.inferredSS ? "SS 号由封面推算，需独立核实。":""].filter{!$0.isEmpty}
        status.textColor=notices.isEmpty ? .secondaryLabelColor:.systemOrange
        status.stringValue=notices.isEmpty ? "请核实卷册与版次。勾选后填入草稿，保存前仍可修改。":notices.joined(separator:" · ")
        if let audit=record.comparison {
            message.stringValue=audit.headline+"。可从上方列表逐一查看原始题录。"
            status.stringValue="橙色项有差异，请选择原始题录核对后采用。"
            if audit.conflicts.isEmpty {status.stringValue="自动填入仅补空项，原有信息保持不变。"}
        }
        var rows=[NSView]()
        if let audit=record.comparison {
            let log=NSTextField(wrappingLabelWithString:audit.steps.joined(separator:"  →  "))
            log.font = .systemFont(ofSize:12);log.textColor = .secondaryLabelColor
            log.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            log.setContentCompressionResistancePriority(.required,for:.vertical)
            rows.append(log)
        }
        for key in BookMetadata.formFields {
            let detail=record.comparison?.evidence[key]
            guard record.values[key] != nil || detail != nil else {continue}
            let new=record.values[key] ?? ""
            let old=original[key] ?? ""
            let check=NSButton(checkboxWithTitle:BookMetadata.label(key)+(key=="SS号" && record.inferredSS ? "（推算）":""),target:self,action:#selector(update))
            check.widthAnchor.constraint(equalToConstant:130).isActive=true;choices[key]=check
            check.isEnabled=old != new && !new.isEmpty;check.state=(missing.contains(key) && diff.isEmpty && record.warning.isEmpty) ? .on:.off
            let a=NSTextField(wrappingLabelWithString:old.isEmpty ? "—":old), b=NSTextField(wrappingLabelWithString:new)
            for v in [a,b] {v.toolTip=v.stringValue;v.lineBreakMode = .byCharWrapping;v.maximumNumberOfLines=0;v.setContentCompressionResistancePriority(.required,for:.vertical);v.isSelectable=true;v.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)}
            if old==new {b.textColor = .secondaryLabelColor} else if !old.isEmpty {b.textColor = .systemOrange}
            if let detail {
                let warning=record.comparison?.conflicts.contains(key)==true
                let held=key=="页数" ? "正文页数未获两家确认":"仅供核对"
                let label=warning ? "有差异，待核对":(new.isEmpty ? held:"建议  "+new)
                if key=="摘要",!warning,!new.isEmpty {
                    let sources=detail.filter{$0.hasSuffix("  "+new)}.map{String($0.dropLast(new.count+2))}
                    b.stringValue=sources.count==detail.count ? sources.joined(separator:"、")+"\n"+new : detail.joined(separator:"\n")
                } else {b.stringValue=label+"\n"+detail.joined(separator:"\n")}
                b.toolTip=b.stringValue
                b.textColor=warning ? .systemOrange:(new.isEmpty ? .secondaryLabelColor:.labelColor)
            }
            let row=NamingFormLayout.row([check,a,b]);a.widthAnchor.constraint(equalTo:b.widthAnchor).isActive=true;row.heightAnchor.constraint(greaterThanOrEqualToConstant:26).isActive=true;rows.append(row)
        }
        let body=NamingFormLayout.column(rows,spacing:4)
        for row in rows {row.widthAnchor.constraint(equalTo:body.widthAnchor).isActive=true}
        body.translatesAutoresizingMaskIntoConstraints=false;list.documentView=body
        NSLayoutConstraint.activate([body.leadingAnchor.constraint(equalTo:list.contentView.leadingAnchor,constant:6),body.topAnchor.constraint(equalTo:list.contentView.topAnchor,constant:5),body.widthAnchor.constraint(equalTo:list.contentView.widthAnchor,constant:-18)])
        list.contentView.scroll(to:.zero);update()
    }
    @objc private func update(){apply.isEnabled=choices.values.contains{$0.state == .on}}
    @objc func adopt(){
        guard records.indices.contains(results.indexOfSelectedItem) else {return}
        let record=records[results.indexOfSelectedItem]
        let chosen=record.values.filter{choices[$0.key]?.state == .on}
        guard !chosen.isEmpty else {return}
        if !record.conflicts(original).isEmpty {
            let alert=NSAlert();alert.messageText="确认采用这条题录？"
            alert.informativeText="以下信息存在差异，请先核对版本和卷册。\n"+record.conflicts(original).joined(separator:"、")
            alert.addButton(withTitle:"返回核对");alert.addButton(withTitle:"采用所选字段")
            guard alert.runModal() == .alertSecondButtonReturn else {return}
        }
        if onApply?(chosen)==true {close()} else {status.stringValue="当前书或草稿已改变。请关闭此窗口后重新核对。"}
    }
    @objc private func matchBatch(){status.stringValue=onBatch?(records) ?? "请先读取书单。"}
    @objc func close(){importID=UUID();cancelSearch();NativeDialog.dismiss(window);onClose?()}
    func windowShouldClose(_ sender:NSWindow)->Bool {close();return false}
}
