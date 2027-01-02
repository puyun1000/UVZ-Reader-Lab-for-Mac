import UniformTypeIdentifiers
import AppKit

/// Converts the five-field bookmark record format (title | path | page | reserved | page type)
/// into editable TAB-indented directory text with page-type prefixes.
enum OnlineReferenceClient {
    static func directoryText(_ input:String)->String {
        let lines=input.replacingOccurrences(of:"\u{feff}",with:"").components(separatedBy:.newlines)
        let converted=lines.map {line -> String in
            let parts=BookArchive.directoryFields(line,editable:true)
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
final class OnlineReferences: NSObject,NSWindowDelegate,NSTextViewDelegate,NSTextFieldDelegate {
    let window=ChineseWindow(contentRect:NSRect(x:0,y:0,width:900,height:700),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
    let ssid=CenteredTextField(),text=ContentsTextView(),status=CenteredTextField(wrappingLabelWithString:"")
    let bookmarkButton=NSButton(title:"查询目录",target:nil,action:nil),adopt=NSButton(title:"添加到目录编辑…",target:nil,action:nil)
    private var task:Task<Void,Never>? { didSet {
        for control in [nativeButton,organize,nextIssue,parentButton,groupButton,assign,resetSource,setBase,numberButton,storeButton,chaoxingButton,chapterButton,publicButton,volumeButton,moveButton,probeButton,base,offsetBox] as [NSControl] {control.isEnabled=task==nil}
        restoreButton.isEnabled=task==nil && unshifted != nil
    } }
    private var directorySSID:String?,closed=false
    private lazy var numberButton=button("本机或原工具…",#selector(lookupNumber))
    private let numberField=CenteredTextField()
    private var knownDX:String { (fields["DX号"] ?? "").trimmingCharacters(in:.whitespacesAndNewlines) }
    enum Mode {
        case directory, bookmarks
        var title: String { self == .bookmarks ? "补书签" : "在线目录" }
        var buttonTitle: String { self == .bookmarks ? "查询书签" : "查询目录" }
    }
    let mode: Mode
    private lazy var nativeButton=button("常用书签库",#selector(fetchNative))
    private lazy var parentButton=button("父子同页 0 ›",#selector(checkParent))
    private lazy var organize=button("整理排版",#selector(arrange))
    private lazy var nextIssue=button("待核对 0 ›",#selector(focusIssue))
    private lazy var assign=button("指向此页",#selector(assignPage))
    private lazy var groupButton=button("设为分组",#selector(clearParentTarget))
    private lazy var setBase=button("设为正文首页",#selector(useCurrentBase))
    private lazy var resetSource=button("恢复原稿",#selector(restoreSource))
    private let workflow=NSStackView(),comparison=NSStackView()
    private let lineNote=CenteredTextField(labelWithString:"选中书签后显示原页")
    private(set) var proof:ContentsPagePreview?
    private(set) var replaceExisting=false
    private let sourceSSID:String
    private let fields: CatalogRecord.Fields
    var sourceBook:BookArchive? {
        didSet {
            installProof()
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
        ssid.stringValue=initial;ssid.placeholderString=RecordIDs.digits(knownDX,6...20) ? "SS 可由 DX 核对":"8位SS号";ssid.widthAnchor.constraint(equalToConstant:140).isActive=true
        window.title=mode.title;window.identifier = .init("UVZDocumentDialog");window.minSize=NSSize(width:780,height:590);window.isReleasedWhenClosed=false;window.delegate=self
        for (button,action) in [(bookmarkButton,#selector(fetchDirectory)),(adopt,#selector(adoptDirectory))] {button.target=self;button.action=action;button.bezelStyle = .rounded}
        bookmarkButton.title = "浙图查询"
        query.placeholderString="书名或 ISBN"
        query.stringValue=CatalogHits.terms(fields).first ?? ""
        query.widthAnchor.constraint(greaterThanOrEqualToConstant:140).isActive=true
        query.setContentHuggingPriority(.init(1),for:.horizontal)
        base.placeholderString="可选"
        base.widthAnchor.constraint(equalToConstant:65).isActive=true
        let baseRow=NSStackView(views:[CenteredTextField(labelWithString:"正文第 1 页所在物理页"),base,NSView()])
        baseRow.isHidden=true
        let controls = NSStackView(views: [CenteredTextField(labelWithString:"SS号"),ssid,nativeButton,storeButton,numberButton,query,bookmarkButton,portalButton])
        updatePrimary()
        controls.spacing=8;controls.heightAnchor.constraint(equalToConstant:28).isActive=true
        let explanation = CenteredTextField(wrappingLabelWithString: "超星读书需核对 SS 号。WBFan 限额，仅手动选用。")
        explanation.font = .systemFont(ofSize:12);explanation.textColor = .secondaryLabelColor
        let scroll=ocrTextScroll(text,editable:true,font:.monospacedSystemFont(ofSize:13,weight:.regular));scroll.borderType = .bezelBorder
        text.isHorizontallyResizable=true;text.autoresizingMask=[]
        text.textContainer?.widthTracksTextView=false
        scroll.hasHorizontalScroller=true
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant:210).isActive=true;scroll.setContentHuggingPriority(.init(1),for:.vertical)
        status.font = .systemFont(ofSize:12)
        comparison.alignment = .top
        comparison.spacing=14
        comparison.addArrangedSubview(scroll)
        scroll.heightAnchor.constraint(equalTo:comparison.heightAnchor).isActive=true
        lineNote.lineBreakMode = .byTruncatingTail
        lineNote.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        lineNote.font = .systemFont(ofSize:12)
        for item in [organize,nextIssue,lineNote,NSView(),resetSource,setBase,groupButton,assign] as [NSView] {
            workflow.addArrangedSubview(item)
        }
        let outdent=button("升一级",#selector(outdentSelection))
        let indent=button("降一级",#selector(indentSelection))
        workflow.insertArrangedSubview(outdent,at:1)
        workflow.insertArrangedSubview(indent,at:2)
        workflow.isHidden=true
        let bottom = NSStackView(views: [adopt,publicButton,button("导入原生目录…",#selector(importFile)),localButton,button(mode == .bookmarks ? "复制书签" : "复制目录",#selector(copyDirectory)),NSView(),button("关闭",#selector(close))]);bottom.spacing=8;bottom.heightAnchor.constraint(equalToConstant:28).isActive=true
        let credit=CenteredTextField(labelWithAttributedString:NSAttributedString(string:"浙江图书馆 · 读秀入口",attributes:[.link:CatalogBrowser.portal]));credit.allowsEditingTextAttributes=true;credit.isSelectable=true;credit.font = .systemFont(ofSize:11)
        offsetBox.placeholderString="+9 / -2";offsetBox.widthAnchor.constraint(equalToConstant:70).isActive=true
        restoreButton.isEnabled=false
        reviewLabel.font = .systemFont(ofSize:12);reviewLabel.textColor = .secondaryLabelColor
        let checks=NSStackView(views:[button("重新校验",#selector(refreshReview)),probeButton,volumeButton,NSView(),CenteredTextField(labelWithString:"正文偏移"),offsetBox,moveButton,restoreButton])
        checks.spacing=8;checks.heightAnchor.constraint(equalToConstant:28).isActive=true
        let referenceRow=NSStackView(views:[chaoxingButton,chapterButton,button("核对层级与页码…",#selector(reconcile)),parentButton,explanation,NSView()])
        let root=NSStackView(views:[controls,referenceRow,workflow,comparison,baseRow,checks,reviewLabel,status,credit,bottom]);root.orientation = .vertical;root.distribution = .fill;root.alignment = .leading;root.spacing=12;root.translatesAutoresizingMaskIntoConstraints=false;let host=NSView();window.contentView=host;host.addSubview(root)
        for v in [controls,referenceRow,workflow,comparison,baseRow,checks,reviewLabel,status,bottom] {v.widthAnchor.constraint(equalTo:root.widthAnchor).isActive=true;if v !== comparison {v.setContentHuggingPriority(.required,for:.vertical)}}
        NSLayoutConstraint.activate([root.leadingAnchor.constraint(equalTo:host.leadingAnchor,constant:20),root.trailingAnchor.constraint(equalTo:host.trailingAnchor,constant:-20),root.topAnchor.constraint(equalTo:host.topAnchor,constant:16),root.bottomAnchor.constraint(equalTo:host.bottomAnchor,constant:-16)])
        status.stringValue="查询结果可核对后导入目录草稿；只有在目录编辑器保存后才改动图书。";adopt.isEnabled=false
    }
    private func installProof() {
        guard mode == .bookmarks,let book=sourceBook,proof == nil else {return}
        window.minSize=NSSize(width:980,height:650)
        window.setContentSize(NSSize(width:1240,height:780))
        let preview=ContentsPagePreview(book:book)
        proof=preview
        comparison.addArrangedSubview(preview)
        preview.widthAnchor.constraint(equalTo:comparison.widthAnchor,multiplier:0.40).isActive=true
        preview.heightAnchor.constraint(equalTo:comparison.heightAnchor).isActive=true
        workflow.isHidden=false
        setBase.isHidden=book.usesPDGNumbering
        preview.setSource(book,origin:0)
        text.delegate=self
        base.delegate=self
        adopt.title="送到目录编辑…"
        updateProof()
    }
    static func primaryChoice(_ settings:UserDefaults)->Int? {
        // Never replay an old WBFan or Windows selection on a later request.
        let kind=(settings.object(forKey:"BookmarkSource") as? Int) ?? (settings.bool(forKey:"BookmarkUseRemote") ? 1:0)
        if kind==0,settings.url(forKey:"BookmarkStoreFile") != nil {return 0}
        if kind==1,let value=settings.string(forKey:"BookmarkStoreServer"),
           (try? BookmarkStore.Remote.configuration(value)) != nil {return 1}
        return nil
    }
    private func updatePrimary() {
        let kind=Self.primaryChoice(.standard)
        nativeButton.isHidden=mode != .bookmarks || kind==nil
        nativeButton.title=kind==0 ? "查本机库":"查授权服务"
        nativeButton.toolTip=kind==0 ? UserDefaults.standard.url(forKey:"BookmarkStoreFile")?.lastPathComponent:UserDefaults.standard.string(forKey:"BookmarkStoreServer")
        parentButton.isHidden=mode != .bookmarks
        parentButton.isEnabled=false
        parentButton.toolTip="逐项核对与首个子目同页的上级标题，在本机检查附近原页。未确认不会改动。"
    }
    @objc func fetchNative() {requestPrimary(.standard)}
    func requestPrimary(_ settings:UserDefaults) {
        guard let choice=Self.primaryChoice(settings) else {openStore();return}
        let server=choice==1 ? settings.string(forKey:"BookmarkStoreServer"):nil
        let db=choice==0 ? settings.url(forKey:"BookmarkStoreFile"):nil
        guard task==nil,!closed else {return}
        let ss=ssid.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        let template=server.flatMap {try? BookmarkStore.Remote.xmlTemplate($0)}
        let kind=template?.kind ?? (ss.isEmpty && !knownDX.isEmpty ? "DX":"SS")
        let number=kind=="SS" ? ss:knownDX
        do {
            try NumberDirectory.validate(kind,number)
            guard kind != "SS" || sourceSSID.isEmpty || number==sourceSSID else {throw ReaderFailure("输入的 SS 号与本书不符。")}
            if !text.string.isEmpty,(original != text.string || originalBase != base.stringValue) {
                let confirm=NSAlert()
                confirm.messageText="重新获取会替换当前编辑中的书签预览"
                confirm.addButton(withTitle:"重新获取");confirm.addButton(withTitle:"取消")
                guard confirm.runModal() == .alertFirstButtonReturn else {return}
            }
            requestStore(kind,number,db:db,map:settings.url(forKey:"BookmarkMapFile"),server:server)
        } catch {status.stringValue=error.localizedDescription}
    }
    private var preserveStructure=false
    private var original:String?
    private var originalBase=""
    private var snapshot:BookmarkDraft?
    private var pendingCheck:DispatchWorkItem?
    private var proofBase:Int {
        guard sourceBook?.usesPDGNumbering==false,!base.stringValue.isEmpty else {return 1}
        return firstBodyPage ?? 0
    }
    func controlTextDidChange(_ obj:Notification) {scheduleCheck()}
    func textDidChange(_ notification:Notification) {scheduleCheck()}
    private func scheduleCheck() {
        pendingCheck?.cancel()
        snapshot=nil;assign.isEnabled=false;groupButton.isEnabled=false
        let item=DispatchWorkItem { [weak self] in
            guard let self,!self.closed else {return}
            self.refreshReview()
        }
        pendingCheck=item
        DispatchQueue.main.asyncAfter(deadline:.now()+0.28,execute:item)
    }
    func textViewDidChangeSelection(_ notification:Notification) {
        guard let snapshot,let index=snapshot.index(at:text.selectedRange().location) else {return}
        showItem(index)
    }
    private func showItem(_ index:Int) {
        guard let snapshot,snapshot.rows.indices.contains(index),let proof else {return}
        let row=snapshot.rows[index]
        if let target=row.page {proof.showPage(target-1)}
        groupButton.isEnabled=task==nil && !row.token.isEmpty && index+1<snapshot.rows.count && snapshot.rows[index+1].depth==row.depth+1
        let shared=snapshot.parents.contains(index)
        let note=row.issue ?? row.page.map{(shared ? "与子目同页 · ":"")+"物理第 \($0) 页"} ?? "分组无跳转，右侧仅供参考"
        assign.toolTip="将这一条书签指向右侧预览页。无目标时右侧保留上一页。"
        lineNote.stringValue="第 \(index+1) 项 · "+note
        lineNote.toolTip=note
        lineNote.textColor=row.issue==nil && !shared ? .secondaryLabelColor:.systemOrange
        assign.isEnabled=task==nil && !row.title.isEmpty && !row.title.contains("|") && proof.page != nil
    }
    private func updateProof() {
        pendingCheck?.cancel()
        guard let book=sourceBook,let proof else {return}
        snapshot=nil
        groupButton.isEnabled=false;assign.isEnabled=false;nextIssue.isEnabled=false;parentButton.isEnabled=false;parentButton.title="父子同页 0 ›"
        resetSource.isEnabled=original != nil && task==nil
        organize.isEnabled = !text.string.isEmpty && task==nil
        do {
            let report=try BookmarkDraft(text.string,book:book,base:proofBase)
            snapshot=report
            parentButton.title="父子同页 \(report.parents.count) ›"
            parentButton.isEnabled=task==nil && !report.parents.isEmpty
            nextIssue.title="待核对 \(report.issues.count) ›"
            nextIssue.isEnabled = !report.issues.isEmpty && task==nil
            if let i=report.index(at:text.selectedRange().location) {showItem(i)}
            else {lineNote.stringValue="选中书签后显示原页";proof.showPage(0)}
        } catch {lineNote.stringValue=error.localizedDescription;lineNote.textColor = .systemOrange}
    }
    private var lastParent:Int?
    @objc func checkParent() {
        guard task==nil,let book=sourceBook else {return}
        updateProof()
        guard let snapshot,let first=snapshot.parents.first else {return}
        let current=snapshot.index(at:text.selectedRange().location) ?? -1
        let index=snapshot.parents.first(where:{$0>current || ($0==current && lastParent != current)}) ?? first
        lastParent=index
        let range=snapshot.rows[index].range
        text.setSelectedRange(range);text.scrollRangeToVisible(range);showItem(index)
        status.stringValue="正在本机核对上级标题和此前最多 6 页。保留原目标，不影响子目。"
        text.isEditable=false;adopt.isEnabled=false
        let before=text.string,oldBase=proofBase
        task=Task { @MainActor [weak self] in
            guard let self else {return}
            let worker=Task.detached(priority:.utility){try snapshot.parentCandidate(index,book:book)}
            var hit:Int?
            do {
                hit=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                status.stringValue="未找到唯一的独立标题页。父子可同页，原目标已保留。可翻页后点“指向此页”。"
            } catch {status.stringValue="上级标题待核对。"+error.localizedDescription}
            guard !closed,!Task.isCancelled else {return}
            finish()
            guard text.string==before,proofBase==oldBase,text.selectedRange()==range,let hit else {return}
            proof?.showPage(hit-1)
            status.stringValue="第 \(index+1) 项上级标题在物理第 \(hit) 页有独立命中，右侧为候选。确认后点“指向此页”，只改此项。"
        }
    }
    @objc func focusIssue() {
        guard task==nil else {return}
        updateProof()
        guard let snapshot,let first=snapshot.issues.first else {return}
        let current=snapshot.index(at:text.selectedRange().location) ?? -1
        let index=snapshot.issues.first(where:{$0>current}) ?? first
        let range=snapshot.rows[index].range
        text.setSelectedRange(range);text.scrollRangeToVisible(range);showItem(index)
    }
    @objc func clearParentTarget() {
        guard task==nil,let snapshot,let i=snapshot.index(at:text.selectedRange().location),
              i+1<snapshot.rows.count,snapshot.rows[i+1].depth==snapshot.rows[i].depth+1 else {return}
        let row=snapshot.rows[i]
        guard !row.title.isEmpty,!row.token.isEmpty,NSMaxRange(text.selectedRange())<=NSMaxRange(row.range),
              (text.string as NSString).substring(with:row.range).dropFirst(row.depth).components(separatedBy:"\t").count==2 else {return}
        let group=String(repeating:"\t",count:row.depth)+row.title
        unshifted=text.string;restoreButton.isEnabled=true
        text.insertText(group,replacementRange:row.range)
        text.setSelectedRange(NSRange(location:row.range.location,length:group.utf16.count))
        refreshReview()
        status.stringValue="已移除上级标题的跳转，子目保持原位。"
    }
    @objc func assignPage() {
        guard task==nil,let book=sourceBook,let proof,let page=proof.page,let snapshot,
              let index=snapshot.index(at:text.selectedRange().location) else {return}
        let row=snapshot.rows[index]
        let current=(text.string as NSString).substring(with:row.range)
        guard !row.title.isEmpty,current.dropFirst(row.depth).components(separatedBy:"\t").count<=2,
              NSMaxRange(text.selectedRange())<=NSMaxRange(row.range) else {
            status.stringValue="请先选中一条标题，核对分隔符。";return
        }
        let token=book.usesPDGNumbering ? PageAddressing(book).token(page+1):"@\(page+1)"
        let edited=String(repeating:"\t",count:row.depth)+row.title+"\t"+token
        unshifted=text.string;restoreButton.isEnabled=true
        text.insertText(edited,replacementRange:row.range)
        text.setSelectedRange(NSRange(location:row.range.location,length:edited.utf16.count))
        refreshReview()
        status.stringValue="第 \(index+1) 项已指向物理第 \(page+1) 页，其他条目保持不变。"
    }
    @objc func useCurrentBase() {
        guard task==nil,let page=proof?.page else {return}
        base.integerValue=page+1
        refreshReview()
        status.stringValue="正文第 1 页对应物理第 \(page+1) 页。手工指定的 @ 物理目标不变。"
    }
    @objc func indentSelection() {changeDepth(1)}
    @objc func outdentSelection() {changeDepth(-1)}
    private func changeDepth(_ amount:Int) {
        guard task==nil,!text.string.isEmpty else {return}
        window.makeFirstResponder(text)
        text.shiftIndent(amount)
        refreshReview()
    }
    @objc func arrange() {
        guard task==nil else {return}
        do {
            let before=text.string
            let after=try BookmarkDraft.format(before,preserveStructure:preserveStructure)
            if before != after {
                unshifted=before;restoreButton.isEnabled=true
                text.string=after;text.setSelectedRange(NSRange(location:0,length:0))
            }
            refreshReview()
            status.stringValue=preserveStructure ? "已保留原生目录层级和无页码标题。可在预览区手动调整、核对。" :
                (before==after ? "排版已规范。可点待核对项，或核对层级与页码。":"已整理分隔符、页码和明确的章节缩进。请核对预览，可还原。")
        } catch {status.stringValue=error.localizedDescription}
    }
    @objc func restoreSource() {
        guard task==nil,let original else {return}
        unshifted=nil;restoreButton.isEnabled=false
        base.stringValue=originalBase;text.string=original
        text.setSelectedRange(NSRange(location:0,length:0));refreshReview()
        status.stringValue="已恢复本次获取的原始书签和正文首页设置。"
    }
    private func button(_ title:String,_ action:Selector)->NSButton {let b=NSButton(title:title,target:self,action:action);b.bezelStyle = .rounded;return b}
    func show(on parent:NSWindow? = nil) {base.superview?.isHidden=sourceBook?.usesPDGNumbering != false;localButton.isHidden=sourceBook==nil;publicButton.isHidden=sourceBook==nil;volumeButton.isHidden=sourceBook==nil;adopt.isHidden=onDirectory == nil;if let parent {NativeDialog.present(window,on:parent)} else {window.center();window.makeKeyAndOrderFront(nil)};window.contentView?.layoutSubtreeIfNeeded()}
    private let offsetBox=CenteredTextField()
    private let reviewLabel=CenteredTextField(wrappingLabelWithString:"获取后自动检查页码和层级。")
    private lazy var storeButton=button("按号取书签…",#selector(openStore))
    private lazy var restoreButton=button("还原",#selector(restore))
    private lazy var probeButton=button("核对原页",#selector(probePages))
    private lazy var moveButton=button("预览修正…",#selector(shiftPages))
    private var unshifted:String?
    private var storeConfig:StorePanel?
    private final class StorePanel:NSObject {
        let source=NSSegmentedControl(labels:["SQLite 书签库","在线服务","WBFan 备选","联动 5.3.4"],trackingMode:.selectOne,target:nil,action:nil)
        let mapRow=NSStackView()
        let help=CenteredTextField(labelWithString:"对照表可选，前两列为 SS、DX，以逗号或制表符分隔。")
        let file=NSButton(),mapping=NSButton(),server=CenteredTextField()
        var db=UserDefaults.standard.url(forKey:"BookmarkStoreFile")
        var map=UserDefaults.standard.url(forKey:"BookmarkMapFile")
        let panel=NSAlert()
        let choice:NSSegmentedControl
        let feedback=NSTextField(wrappingLabelWithString:"")
        init(numberRow:NSStackView,choice:NSSegmentedControl) {
            self.choice=choice
            super.init()
            panel.messageText="按号取书签"

            let defaults=UserDefaults.standard
            source.selectedSegment=OnlineReferences.primaryChoice(defaults) ?? 1
            source.target=self;source.action=#selector(refresh)
            server.placeholderString="https://…/bookmark 或 https://…/目录/{SS}"
            server.stringValue=UserDefaults.standard.string(forKey:"BookmarkStoreServer") ?? ""
            for b in [file,mapping] {
                b.bezelStyle = .rounded
                b.target=self;b.action=#selector(selectFile(_:))
                (b.cell as? NSButtonCell)?.lineBreakMode = .byTruncatingMiddle
            }
            let clear=NSButton(title:"移除",target:self,action:#selector(removeMap))
            mapRow.addArrangedSubview(mapping);mapRow.addArrangedSubview(clear)
            help.font = .systemFont(ofSize:11);help.textColor = .secondaryLabelColor
            feedback.font = .systemFont(ofSize:12)
            feedback.widthAnchor.constraint(equalToConstant:410).isActive=true
            feedback.heightAnchor.constraint(equalToConstant:34).isActive=true
            let stack=NSStackView(views:[numberRow,feedback,source,file,server,mapRow,help])
            stack.orientation = .vertical;stack.alignment = .leading;stack.spacing=8
            for v in [file,server,mapRow] {v.widthAnchor.constraint(equalToConstant:410).isActive=true}
            stack.frame=NSRect(x:0,y:0,width:410,height:205)
            panel.accessoryView=stack
            panel.addButton(withTitle:"查询");panel.addButton(withTitle:"取消")
            refresh()
        }
        @objc func numberChanged(_ note:Notification) {clearFeedback()}
        func clearFeedback() {
            feedback.textColor = .secondaryLabelColor
            feedback.stringValue="也可复制官网试读页地址，在本机核对 SS 和 DX。"
        }
        @objc func refresh() {
            clearFeedback()
            let bridge=source.selectedSegment==3
            mapRow.isHidden=bridge;help.isHidden=bridge
            let form=source.selectedSegment==2
            panel.informativeText=form ? "仅向 wbfan.site 提交一次 SS 号，计入网站额度。DX 优先使用本册双号或对照表。缺少对应关系时，可在浙图读秀或移动图书馆核号。":"普通服务仅发送 SS。授权 XML 地址支持 /{SS}、/{DX}、?ssid={SS}、?dxNumber={DX}，仅发送对应编号。DX 查询需返回同册双号。"
            if bridge {
                panel.informativeText="可直接填写 SS 或 DX。需要本机原工具、Wine 和 .NET。仅传入编号，原工具将自行联网，部分通信使用明文 HTTP。"
            }
            file.isHidden=source.selectedSegment != 0;server.isHidden=source.selectedSegment != 1
            file.title=db?.lastPathComponent ?? "选择 SQLite 书签库…";file.toolTip=db?.path
            mapping.title=map?.lastPathComponent ?? "选择 SS、DX 对照表…";mapping.toolTip=map?.path
            panel.buttons.first?.title=bridge ? (NumberDirectory.installed ? "联动查询…":"配置联动…"):(file.isHidden ? "联网查询":"本机查询")
        }
        @objc func removeMap(){map=nil;refresh()}
        @objc func selectFile(_ sender:NSButton) {
            let open=NSOpenPanel()
            open.title=sender===file ? "选择含读秀书签表的 SQLite 文件":"选择 SS、DX 对照表"
            open.canChooseDirectories=false;open.allowsMultipleSelection=false
            if open.runModal() == .OK,let selected=open.url {
                if sender===file {db=selected} else {map=selected}
                refresh()
            }
        }
    }
    @objc private func pasteTrialID(_ sender:NSButton) {
        guard let ui=storeConfig else {return}
        let choice=ui.choice
        let entered=numberField.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        do {
            if !entered.isEmpty {try NumberDirectory.validate(choice.selectedSegment==0 ? "SS":"DX",entered)}
            let raw=NSPasteboard.general.string(forType:.string) ?? ""
            let pair=try RecordIDs.verifiedTrial(raw,expectedSS:sourceSSID,expectedDX:knownDX)
            guard entered.isEmpty || entered==(choice.selectedSegment==0 ? pair.ss:pair.dx) else {
                throw ReaderFailure("试读链接与输入的书号不符。")
            }
            choice.selectedSegment=0
            selectKind(choice)
            numberField.stringValue=pair.ss
            ui.refresh()
            ui.feedback.textColor = .labelColor
            ui.feedback.stringValue="已核对 DX "+pair.dx+" 和 SS "+pair.ss+"。\n确认册次后再查询。试读网址不会发送。"
        } catch {
            ui.feedback.textColor = .systemRed
            ui.feedback.stringValue=error.localizedDescription
        }
    }
    @objc private func openStore() {
        guard task==nil else{return}
        let choice=NSSegmentedControl(labels:["SS 号","DX 号"],trackingMode:.selectOne,target:self,action:#selector(selectKind(_:)))
        choice.selectedSegment=ssid.stringValue.isEmpty && !knownDX.isEmpty ? 1:0
        selectKind(choice)
        let paste=button("从试读链接核号",#selector(pasteTrialID(_:)))
        paste.toolTip="只在本机读取剪贴板中的试读链接，核对 DX 与 SS，不打开、保存或转发网址。"
        let row=NSStackView(views:[choice,numberField,paste])
        numberField.setContentHuggingPriority(.defaultLow,for:.horizontal)
        row.widthAnchor.constraint(equalToConstant:410).isActive=true
        let ui=StorePanel(numberRow:row,choice:choice)
        storeConfig=ui
        NotificationCenter.default.addObserver(ui,selector:#selector(StorePanel.numberChanged(_:)),name:NSControl.textDidChangeNotification,object:numberField)
        defer {NotificationCenter.default.removeObserver(ui);storeConfig=nil;numberField.removeFromSuperview()}
        while ui.panel.runModal() == .alertFirstButtonReturn {
            do {
                let kind=choice.selectedSegment==0 ? "SS":"DX"
                let value=numberField.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
                if ui.source.selectedSegment==3,!NumberDirectory.installed {configureBridge();return}
                try NumberDirectory.validate(kind,value)
                if ui.source.selectedSegment==3 {
                    let expected=kind=="SS" ? sourceSSID:knownDX
                    guard expected.isEmpty || expected==value else {throw ReaderFailure("输入的书号与本书不符。")}
                    confirmBridge(kind,value)
                    return
                }
                let online=ui.source.selectedSegment==1
                if ui.source.selectedSegment==2 {
                    guard (kind=="DX" ? knownDX:sourceSSID).isEmpty || (kind=="DX" ? knownDX:sourceSSID)==value else {throw ReaderFailure("输入的书号与本书不符。")}
                    let defaults=UserDefaults.standard
                    if let map=ui.map {defaults.set(map,forKey:"BookmarkMapFile")} else {defaults.removeObject(forKey:"BookmarkMapFile")}
                    requestStore(kind,value,db:nil,map:ui.map,server:nil,form:true)
                    return
                }
                let endpoint=online ? try BookmarkStore.Remote.configuration(ui.server.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)):nil
                guard online || ui.db != nil else {throw ReaderFailure("请先选择 SQLite 书签库。")}
                let defaults=UserDefaults.standard
                defaults.set(ui.source.selectedSegment,forKey:"BookmarkSource")
                defaults.set(online,forKey:"BookmarkUseRemote")
                if let endpoint {defaults.set(endpoint,forKey:"BookmarkStoreServer")}
                if let db=ui.db {defaults.set(db,forKey:"BookmarkStoreFile")}
                if let map=ui.map {defaults.set(map,forKey:"BookmarkMapFile")} else {defaults.removeObject(forKey:"BookmarkMapFile")}
                updatePrimary()
                requestStore(kind,value,db:online ? nil:ui.db,map:ui.map,server:endpoint)
                return
            } catch {
                ui.feedback.textColor = .systemRed
                ui.feedback.stringValue=error.localizedDescription
            }
        }
    }
    func requestStore(_ kind:String,_ value:String,db:URL?,map:URL?,server:String?,form:Bool=false) {
        guard task==nil,!closed else{return}
        let ss=sourceSSID,dx=knownDX
        directorySSID=nil;adopt.isEnabled=false
        bookmarkButton.isEnabled=false;localButton.isEnabled=false;portalButton.isEnabled=false
        text.isEditable=false;ssid.isEnabled=false;query.isEnabled=false
        status.stringValue="正在查询书签库，关闭窗口可取消。"
        task=Task { @MainActor [weak self] in
            guard let self else{return}
            defer {finish()}
            do {
                let result:BookmarkStore.Result
                if form,kind=="DX",map==nil,(value != dx || ss.isEmpty) {
                    try NumberDirectory.validate("DX",value)
                    guard dx.isEmpty || dx==value else {throw ReaderFailure("输入的 DX 号与本书不符。")}
                    let confirm=NSAlert()
                    let term=query.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
                    var local=fields
                    if !term.isEmpty,term != CatalogHits.terms(fields).first {
                        if let isbn=CatalogRecord.isbn(term) {local["ISBN"]=isbn}
                        else {local["书名"]=term}
                    }
                    let hasTerm = !CatalogHits.terms(local).isEmpty
                    confirm.messageText="核实 DX "+value+" 对应的 SS 号"
                    confirm.informativeText=(hasTerm ? "浙图读秀用本书 ISBN 或书名检索，仅接受 DX 号相符的明确编号。\n":"")+"移动图书馆只使用 DX 号，可能需要本人登录。核号成功后仅把 SS 号提交给 WBFan。"
                    confirm.addButton(withTitle:hasTerm ? "浙图读秀核号":"移动图书馆核号")
                    confirm.addButton(withTitle:"取消")
                    if hasTerm {confirm.addButton(withTitle:"移动图书馆核号")}
                    let action=confirm.runModal()
                    guard action == .alertFirstButtonReturn || action == .alertThirdButtonReturn else {throw CancellationError()}
                    let verified:String
                    if hasTerm && action == .alertFirstButtonReturn {
                        verified=try await DXReader.resolve(value,fields:local,on:window){ [weak self] note in self?.status.stringValue=note }
                    } else {verified=try await DXReader(value).lookup(on:window)}
                    guard ss.isEmpty || ss==verified else {throw ReaderFailure("试读页 SS 号与本书不符，已停止。")}
                    try Task.checkCancellation()
                    status.stringValue="已核实 SS "+verified+"，正在查询 WBFan…"
                    result=try await BookmarkStore.Remote().submit(verified)
                } else {
                    let worker=Task.detached(priority:.userInitiated) {
                        try await BookmarkStore.lookup(kind:kind,number:value,ss:ss,dx:dx,db:db,map:map,server:server,form:form)
                    }
                    result=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                }
                guard !closed,!Task.isCancelled else{return}
                receiveDirectory(result.text,ssid:result.ss,native:true)
                self.ssid.stringValue=result.ss
                let source=form ? "WBFan":(db==nil ? "在线书签库":"本机书签库")
                let count=result.text.split(separator:"\n").count
                let quota=result.remaining.map{" · 今日剩余 \($0) 次"} ?? ""
                if result.insertions>0 {
                    let warning=NSAlert()
                    warning.messageText="有 \(result.insertions) 项的 InsertPage 需要核对"
                    warning.informativeText="已按明确的页面类型和页号预览，未用该字段推算偏移或层级。请检查插页附近的跳转。"
                    warning.runModal()
                }
                status.stringValue=source+" · SS "+result.ss+" · \(count) 条"+quota+"。请核对册次、层级与附属页。"
            } catch is CancellationError {
                if !closed {status.stringValue="已取消核号或查询。"}
            } catch {
                if !closed {status.stringValue=error.localizedDescription+(text.string.isEmpty ? "":" 原有内容仅保留供复制。")}
            }
        }
    }
    private lazy var volumeButton=button("核对本册…",#selector(compareVolume))
    @objc private func compareVolume() {
        do {try applyVolume(confirm:true)} catch {status.stringValue=error.localizedDescription}
    }
    @discardableResult func applyVolume(confirm:Bool)throws->VolumeReview {
        guard task==nil,let book=sourceBook else {throw ReaderFailure("请先打开图书。")}
        let start=book.usesPDGNumbering ? 1:firstBodyPage ?? 0
        let result=try VolumeReview(text.string,book:book,base:start)
        let changes=result.corrected+result.outside>0
        if confirm {
            let alert=NSAlert()
            alert.messageText="核对本册跳页与层级"
            alert.informativeText=result.summary+"\n仅参照本书已有目录和正文页号。册外候选也可能是附属页，请逐项核实。"
            let notes=ChineseTextView()
            let scroll=ocrTextScroll(notes,editable:false,font:.systemFont(ofSize:13))
            scroll.frame=NSRect(x:0,y:0,width:510,height:230)
            scroll.borderType = .bezelBorder
            notes.string=result.details.isEmpty ? "暂无可确认的差异。请继续核对原页。":result.details.joined(separator:"\n")
            alert.accessoryView=scroll
            alert.addButton(withTitle:changes ? "应用到预览":"关闭")
            if changes {alert.addButton(withTitle:"取消")}
            guard alert.runModal() == .alertFirstButtonReturn else {return result}
        }
        if changes {
            unshifted=text.string;text.string=result.text;restoreButton.isEnabled=true
            refreshReview()
            status.stringValue=result.summary+"。已更新预览，可点“还原”。"
        }
        return result
    }
    private var webISBN:CenteredTextField?
    @objc private func webSearch(_ item:NSMenuItem) {
        guard let isbn=CatalogRecord.isbn(webISBN?.stringValue),
              publicKey.isbn.isEmpty || isbn==publicKey.isbn,
              let url=ReferenceSite.allCases[item.tag].url(isbn) else {NSSound.beep();return}
        NSWorkspace.shared.open(url)
    }
    @MainActor private func pastedDirectory() {
        guard let book=sourceBook else{return}
        let panel=NSAlert()
        panel.messageText="核对网页目录"
        panel.informativeText="核对分册后，从来源页填写 ISBN，只粘贴目录正文。每行一个标题，页码前用斜线、点线或两个空格。也可粘贴 MARC 505 的简单完整内容附注。确认后替换当前预览。"
        let isbn=CenteredTextField(),other=CenteredTextField(),body=ChineseTextView()
        isbn.stringValue=publicKey.isbn;isbn.placeholderString="本书 ISBN"
        isbn.isEditable=publicKey.isbn.isEmpty
        other.placeholderString="来源页 ISBN"
        webISBN=isbn
        defer {webISBN=nil}
        let sites=ReferenceSite.menu("打开网站",action:#selector(webSearch(_:)),target:self)
        let row=NSStackView(views:[isbn,sites,other])
        isbn.widthAnchor.constraint(equalTo:other.widthAnchor).isActive=true
        let scroll=ocrTextScroll(body,editable:true,font:.systemFont(ofSize:13));scroll.borderType = .bezelBorder
        let hint=CenteredTextField(labelWithString:"打开网站只使用本书 ISBN。复制目录后，在下方文本框内粘贴。")
        hint.font = .systemFont(ofSize:12)
        let stack=NSStackView(views:[row,hint,scroll]);stack.orientation = .vertical;stack.alignment = .leading
        stack.frame=NSRect(x:0,y:0,width:520,height:310)
        for box in [row,scroll] as [NSView] {box.widthAnchor.constraint(equalToConstant:520).isActive=true}
        panel.accessoryView=stack
        panel.addButton(withTitle:"核对并预览");panel.addButton(withTitle:"取消")
        while panel.runModal() == .alertFirstButtonReturn {
            do {
                let start=firstBodyPage
                if !book.usesPDGNumbering && !(1...book.pages.count).contains(start ?? 0) {throw ReaderFailure("请先在补书签窗口填写正文起始物理页。")}
                let value=try PublicDirectory.copied(body.string,sourceISBN:other.stringValue,expected:isbn.stringValue,book:book,base:start)
                receiveDirectory(value.text,ssid:sourceSSID,native:true)
                status.stringValue="手动核对的网页目录 · \(value.unresolved) 项无跳页，请确认分册与标题层级。"
                return
            } catch {panel.informativeText=error.localizedDescription}
        }
    }
    private lazy var publicButton=button("查公开目录…",#selector(openPublic))
    private var publicKey:PublicDirectory.Key {
        let raw=fields["ISBN"] ?? ""
        return .init(ss:sourceSSID,dx:knownDX,isbn:CatalogRecord.isbn(raw) ?? "")
    }
    @objc private func selectPublic(_ sender:NSSegmentedControl) {
        if sender.selectedSegment==2 {
            numberField.placeholderString="10 或 13 位 ISBN"
            numberField.stringValue=publicKey.isbn.isEmpty ? (CatalogRecord.isbn(query.stringValue) ?? ""):publicKey.isbn
        } else {selectKind(sender)}
    }
    @objc private func openCopied() {NSApp.stopModal(withCode:NSApplication.ModalResponse(rawValue:42))}
    @MainActor @objc private func openPublic() {
        guard task==nil,!closed else{return}
        let alert=NSAlert()
        alert.messageText="查公开目录"
        let kinds=["SS","DX","ISBN"]
        let choice=NSSegmentedControl(labels:kinds,trackingMode:.selectOne,target:self,action:#selector(selectPublic(_:)))
        choice.selectedSegment = !ssid.stringValue.isEmpty ? 0:(!knownDX.isEmpty ? 1:2)
        selectPublic(choice)
        let row=NSStackView(views:[choice,numberField])
        let providers=NSPopUpButton()
        providers.addItems(withTitles:PublicDirectory.Provider.allCases.map(\.rawValue))
        providers.setAccessibilityLabel("公开目录来源")
        let tools=NSStackView(views:[providers,NSView(),button("更多网站与粘贴目录…",#selector(openCopied))])
        let stack=NSStackView(views:[tools,row]);stack.orientation = .vertical;stack.alignment = .leading
        for v in [tools,row] {v.widthAnchor.constraint(equalToConstant:410).isActive=true}
        stack.frame=NSRect(x:0,y:0,width:410,height:66)
        alert.accessoryView=stack
        defer {numberField.removeFromSuperview()}
        alert.addButton(withTitle:"联网查询")
        alert.addButton(withTitle:"取消")
        let select=alert.addButton(withTitle:"选择书目表…")
        var table:URL?
        while true {
            let origin=table?.lastPathComponent ?? (publicKey.isbn.isEmpty ? "可选本机表，首两列为 SS、DX，末列为 ISBN。":"本书 ISBN \(publicKey.isbn)")
            alert.informativeText="\(origin)\n按 SS 或 DX 在本机定位 ISBN。单站只向所选来源发送 ISBN。“多来源核对”依次向豆瓣、Open Library、三民书局发送同一 ISBN，保留一份目录，清空同名冲突页。"
            select.title=table==nil ? "选择书目表…":"移除书目表"
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                requestPublic(kinds[choice.selectedSegment],numberField.stringValue.trimmingCharacters(in:.whitespacesAndNewlines),table:table,provider:PublicDirectory.Provider.allCases[providers.indexOfSelectedItem])
                return
            case NSApplication.ModalResponse(rawValue:42):pastedDirectory();return
            case .alertThirdButtonReturn:
                if table != nil {table=nil;continue}
                let pick=NSOpenPanel()
                pick.title="选择本机书目表（首两列 SS、DX，末列 ISBN）"
                pick.canChooseDirectories=false
                if pick.runModal() == .OK {table=pick.url}
            default:return
            }
        }
    }
    func requestPublic(_ kind:String,_ number:String,table:URL?,provider:PublicDirectory.Provider = .douban,confirm:Bool=true) {
        guard task==nil,!closed,let book=sourceBook else{return}
        let current=publicKey
        let start=firstBodyPage
        if !book.usesPDGNumbering && (start==nil || !(1...book.pages.count).contains(start ?? 0)) {
            status.stringValue="请先填写正文第 1 页所在的物理页，再查询公开目录。"
            return
        }
        bookmarkButton.isEnabled=false;localButton.isEnabled=false;portalButton.isEnabled=false
        text.isEditable=false;ssid.isEnabled=false;query.isEnabled=false
        status.stringValue="正在核对 ISBN 并查询"+provider.rawValue+"…"
        task=Task { @MainActor [weak self] in
            guard let self else{return}
            defer {finish()}
            let worker=Task.detached(priority:.userInitiated) {
                let key=try PublicDirectory.identify(kind,number,current:current,table:table)
                try Task.checkCancellation()
                return (key,try await PublicDirectory.lookup(key,book:book,base:start,provider:provider))
            }
            do {
                let (key,result)=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                guard !closed,!Task.isCancelled else{return}
                let count=result.text.split(separator:"\n").count
                let info=provider.rawValue+" · \(count) 项 · \(result.unresolved) 项无跳页"+(provider == .library ? " · 依来源层级，目录可能不全":provider == .compare ? " · 请核对所选来源":" · 层级为推断")
                if confirm {
                    let alert=NSAlert()
                    alert.messageText="请核对《\(result.title)》及册次"
                    let notes=result.warnings.prefix(4).joined(separator:"、")
                    let caution=text.string.isEmpty ? "仅载入预览，不写入原书。":"将替换当前预览中的文字，请先确认已保留需要的内容。"
                    alert.informativeText="当前图书《\(book.title)》\nISBN \(key.isbn)\n\(info)\n\(notes)\n\(caution)"
                    alert.addButton(withTitle:"载入预览")
                    alert.addButton(withTitle:"取消")
                    alert.addButton(withTitle:"查看来源")
                    var response=alert.runModal()
                    while response == .alertThirdButtonReturn {
                        NSWorkspace.shared.open(result.url)
                        response=alert.runModal()
                    }
                    guard response == .alertFirstButtonReturn else {status.stringValue="已取消，原预览未改动。";return}
                }
                receiveDirectory(result.text,ssid:key.ss)
                status.stringValue=info+" · 请核对分册、前言与正文的实际位置。"
            } catch {
                if !closed {status.stringValue=error.localizedDescription+(text.string.isEmpty ? "":" 原预览未改动。")}
            }
        }
    }
    private func review()throws->BookmarkReview {
        guard let book=sourceBook else {throw ReaderFailure("请先打开图书。")}
        let start=book.usesPDGNumbering || base.stringValue.isEmpty ? 1:firstBodyPage ?? 0
        return try BookmarkReview(text.string,book:book,base:start)
    }
    @objc func reconcile() {
        guard task==nil,let book=sourceBook else {return}
        do {
            let result=try BookmarkReconciliation(text.string,book:book,base:firstBodyPage ?? 1)
            guard result.levels+result.auxiliary+result.offsets>0 else {
                status.stringValue="没有足够证据调整。重名、分册及缺失的目录项请逐项核对。"
                return
            }
            let alert=NSAlert()
            alert.messageText="建议修正 \(result.levels) 处层级、\(result.auxiliary) 个附页及 \(result.offsets) 个正文目标"
            alert.informativeText=(result.samples+["正文按段核对，每段至少三个不同页的同名目标支持同一偏移。仅全表按顺序同名同页且目标可区分时沿用原层级。只调整预览，可还原。"]).joined(separator:"\n")
            alert.addButton(withTitle:"应用到预览");alert.addButton(withTitle:"取消")
            guard alert.runModal() == .alertFirstButtonReturn else {return}
            unshifted=text.string;text.string=result.text;restoreButton.isEnabled=true;refreshReview()
            status.stringValue="已核对层级、附页与正文偏移。请确认后再添加到编辑器。"
        } catch {status.stringValue=error.localizedDescription}
    }
    @objc func refreshReview() {
        updateProof()
        text.refreshExtent()
        guard sourceBook != nil else {return}
        offsetBox.stringValue=""
        do {
            let check=try review()
            reviewLabel.textColor=check.differentBook ? .systemOrange:.secondaryLabelColor
            reviewLabel.stringValue=check.summary
            if let n=check.suggestion {offsetBox.stringValue=BookmarkReview.signed(n)}
        } catch {reviewLabel.stringValue=error.localizedDescription}
    }
    @objc func probePages() {
        guard task==nil else{return}
        do {
            let check=try review()
            status.stringValue="正在本机抽查页首标题，最多前后各 12 页。关闭可取消。"
            offsetBox.stringValue=""
            text.isEditable=false;adopt.isEnabled=false
            task=Task { @MainActor [weak self] in
                guard let self else{return}
                defer {finish()}
                let worker=Task.detached(priority:.utility){try check.probe()}
                do {
                    let (d,n)=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                    guard !closed,!Task.isCancelled else{return}
                    offsetBox.stringValue=BookmarkReview.signed(d)
                    status.stringValue="本机抽查匹配 \(n) 个标题，"+(d==0 ? "页位吻合。":"建议偏移 "+offsetBox.stringValue+" 页。请预览后确认。")
                } catch {if !closed {status.stringValue=error.localizedDescription}}
            }
        } catch {status.stringValue=error.localizedDescription}
    }
    func applyShift(_ amount:Int,confirm:Bool) throws {
        let check=try review()
        let updated=try check.shifted(by:amount)
        if confirm {
            let alert=NSAlert()
            alert.messageText="将 \(check.targets.count) 个正文目标偏移 \(BookmarkReview.signed(amount)) 个物理页？"
            let t=check.targets
            let sample=Set([0,t.count/2,t.count-1]).sorted().map{t[$0]}
            alert.informativeText=sample.map {String($0.title.prefix(23))+"　\($0.physical) → \($0.physical+amount)"}.joined(separator:"\n")+"\n\n附属页、@ 物理页及分组保持原样。仅修改预览，可还原。"
            alert.addButton(withTitle:"应用到预览");alert.addButton(withTitle:"取消")
            guard alert.runModal() == .alertFirstButtonReturn else{return}
        }
        unshifted=text.string;text.string=updated;restoreButton.isEnabled=true
        refreshReview()
        status.stringValue="已修正预览。请核对分段偏移、缺页和插图，再添加到编辑器。"
    }
    @objc func shiftPages() {
        guard task==nil,let n=Int(offsetBox.stringValue.trimmingCharacters(in:.whitespaces)),n != 0 else {status.stringValue="请输入非零偏移，例如 +9 或 -2。";return}
        do {try applyShift(n,confirm:true)} catch {status.stringValue=error.localizedDescription}
    }
    @objc func restore() {
        guard task==nil,let previous=unshifted else{return}
        text.string=previous;unshifted=nil;restoreButton.isEnabled=false;refreshReview()
        status.stringValue="已还原上次修正前的目录。"
    }
    @objc private func selectKind(_ choice:NSSegmentedControl) {
        storeConfig?.clearFeedback()
        numberField.placeholderString=choice.selectedSegment==0 ? "8 位 SS 号":"DX 号，保留前导零"
        numberField.stringValue=choice.selectedSegment==0 ? ssid.stringValue:knownDX
    }
    private func configureBridge() {
        let needs=NumberDirectory.prerequisites()
        let info=NSAlert()
        info.messageText="本机联动 · 自动解压合成PDF 5.3.4"
        let ready=needs.isEmpty && (try? NumberDirectory.validateInstallation()) != nil
        if !needs.isEmpty {
            info.informativeText="尚需配置\n"+needs.joined(separator:"\n")+"\n\n仅联动原工具需要上述环境。可改用按号取书签中的 WBFan 或授权服务。"
        } else if ready {
            info.informativeText="原程序和连接程序均已就绪。使用“原工具联网…”时才会传入所选 SS 或 DX 号。"
        } else {
            info.informativeText="已找到专用运行环境。选择你获准使用的原版 5.3.4 ZIP。应用会在本机核对各组件并编译连接程序，保留原压缩包。"
        }
        let canInstall=needs.isEmpty && !ready
        info.addButton(withTitle:canInstall ? "选择原版 ZIP…":"好")
        info.addButton(withTitle:"查看配置说明")
        if canInstall {info.addButton(withTitle:"取消")}
        let action=info.runModal()
        if action == .alertSecondButtonReturn,let file=Bundle.main.url(forResource:"BookmarkBridge",withExtension:"md") {
            NSWorkspace.shared.open(file);return
        }
        guard action == .alertFirstButtonReturn,canInstall else {return}
        let open=NSOpenPanel();open.allowedContentTypes=[.zip];open.allowsMultipleSelection=false
        guard open.runModal() == .OK,let zip=open.url else {return}
        status.stringValue="正在本机验证和配置 5.3.4…"
        task=Task { @MainActor [weak self] in
            guard let self else {return}
            defer {finish()}
            do {
                try await Task.detached {try NumberDirectory.install(zip)}.value
                NumberDirectory.retireIfInstalled()
                status.stringValue="5.3.4 已就绪，请选择原工具联网。"
            } catch {status.stringValue=error.localizedDescription}
        }
    }
    private func confirmBridge(_ kind:String,_ value:String) {
        guard NumberDirectory.installed else {configureBridge();return}
        let consent=NSAlert()
        consent.messageText="用《自动解压合成PDF》5.3.4 查询书签"
        consent.informativeText="将启动本机 Windows 工具。Reader Lab 仅传入所选书号，不发送图书或账号。原工具会访问第三方服务，部分通信使用明文 HTTP。请确认有权使用并核对册次。"
        consent.addButton(withTitle:"启动并查询");consent.addButton(withTitle:"取消")
        guard consent.runModal() == .alertFirstButtonReturn else {return}
        requestNumber(kind,value)
    }
    @objc private func lookupNumber() {
        guard task==nil else{return}
        defer {numberField.removeFromSuperview()}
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
        alert.addButton(withTitle:"配置联动…")
        if saved != nil {alert.addButton(withTitle:"更换书库…")}
        let response=alert.runModal()
        guard response != .alertSecondButtonReturn,response.rawValue>=1000 else{return}
        if response.rawValue==1003 {configureBridge();return}
        let kind=choice.selectedSegment==0 ? "SS":"DX"
        let value=numberField.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        do {try NumberDirectory.validate(kind,value)} catch {status.stringValue=error.localizedDescription;return}
        if response == .alertThirdButtonReturn {
            confirmBridge(kind,value)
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
        receiveDirectory(content,ssid:kind=="SS" ? value:ss,native:true)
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
                receiveDirectory(result,ssid:kind=="SS" ? value:sourceSSID,native:true)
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
                if let rows=try? JSONSerialization.jsonObject(with:bytes) as? [[String:Any]],rows.first?["c"] != nil {
                    value=try BookmarkStore.decode(bytes,ss:sourceSSID,dx:knownDX)
                } else {value=try NativeDirectory.jsonDirectory(bytes,expectedDX:knownDX,expectedSS:sourceSSID)}
            } else if ext=="txt",let raw=String(data:bytes,encoding:.utf8),raw.contains("\t"),!raw.contains("|") {
                value=try NumberDirectory.parseText(raw.replacingOccurrences(of:"\u{feff}",with:""))
            } else {value=try NativeDirectory.parse(bytes,xml:ext=="xml",pages:sourceBook?.pages ?? [],expectedSS:sourceSSID,expectedDX:knownDX)}
            receiveDirectory(value,ssid:sourceSSID,native:ext != "txt")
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
    private lazy var chapterButton=button("查读秀目次…",#selector(findChapters))
    @objc private func findChapters() {
        guard task==nil,!closed else {return}
        let sheet=NSAlert()
        sheet.messageText="在本书目次中检索"
        sheet.informativeText="浙图读秀将按书名或 ISBN 定位同册，再检索下方关键词。只返回命中的部分标题与正文页号，不含层级。"
        let keyword=CenteredTextField(frame:NSRect(x:0,y:0,width:390,height:26))
        keyword.placeholderString="输入章节关键词"
        sheet.accessoryView=keyword;sheet.window.initialFirstResponder=keyword
        sheet.addButton(withTitle:"检索");sheet.addButton(withTitle:"取消")
        guard sheet.runModal() == .alertFirstButtonReturn else{return}
        var values=fields
        let ss=ssid.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        guard ss==sourceSSID || sourceSSID.isEmpty && knownDX.isEmpty else {
            status.stringValue="查询号已更改，请先核实本书编号。";return
        }
        values["SS号"]=ss
        let term=query.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        if term != CatalogHits.terms(fields).first {
            values["ISBN"]=CatalogRecord.isbn(term)
            values["书名"]=values["ISBN"]==nil ? term:nil
        }
        text.isEditable=false;query.isEnabled=false;ssid.isEnabled=false;adopt.isEnabled=false
        bookmarkButton.isEnabled=false;localButton.isEnabled=false;portalButton.isEnabled=false
        task=Task { @MainActor [weak self] in
            guard let self else {return}
            defer {finish()}
            do {
                let result=try await CatalogBrowser.shared.chapters(keyword.stringValue,fields:values,on:window){[weak self] in self?.status.stringValue=$0}
                guard !closed,!Task.isCancelled else {return}
                let panel=NSAlert()
                panel.messageText="读秀目次 · 部分结果"
                let view=ChineseTextView()
                let scroll=ocrTextScroll(view,editable:false,font:.monospacedSystemFont(ofSize:13,weight:.regular))
                scroll.frame=NSRect(x:0,y:0,width:440,height:235)
                view.string=result.text
                var note=result.note
                if directorySSID==ss,let check=try? review() {
                    let byTitle=Dictionary(grouping:check.targets,by:\.key)
                    let map=PageAddressing(check.book,base:check.base)
                    var matches=0,conflicts=0
                    for row in result.rows {
                        guard let targets=byTitle[BookmarkReview.key(row.title)],targets.count==1,
                              let actual=try? map.resolve(String(row.page)) else {continue}
                        if actual==targets[0].physical {matches+=1} else {conflicts+=1}
                    }
                    note+="\n与预览中唯一同名项比较，页位一致 \(matches) 条，页位不同 \(conflicts) 条。"
                }
                let replacing = !text.string.isEmpty
                if replacing {note+="\n替换会清空当前预览及其层级。可仅复制命中项。"}
                panel.informativeText=note
                panel.accessoryView=scroll
                panel.addButton(withTitle:"复制命中项")
                panel.addButton(withTitle:"取消")
                let put=panel.addButton(withTitle:replacing ? "替换当前预览":"放入预览")
                put.hasDestructiveAction=replacing
                switch panel.runModal() {
                case .alertFirstButtonReturn:
                    NSPasteboard.general.clearContents();NSPasteboard.general.setString(result.text,forType:.string)
                    status.stringValue="已复制部分目次，原预览未改动。"
                case .alertThirdButtonReturn:
                    receiveDirectory(result.text,ssid:ss);status.stringValue=result.note
                default:status.stringValue="已保留原预览。"
                }
            } catch {if !closed {status.stringValue=error.localizedDescription}}
        }
    }
    private lazy var chaoxingButton=button("超星目录…",#selector(publicTrial))
    @objc private func publicTrial() {
        guard task==nil,!closed else {return}
        let input=ssid.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        let resolve=input.isEmpty && sourceSSID.isEmpty && RecordIDs.digits(knownDX,6...20)
        if !resolve && (try? ZhejiangBookmarkCodec.ssid(input))==nil {
            status.stringValue="请填写 8 位 SS 号。仅有 DX 号时需先通过同册题录核号。";return
        }
        guard sourceSSID.isEmpty || sourceSSID==input else {status.stringValue="SS 号与当前图书不符，未开始检索。";return}
        let dialog=NSAlert()
        dialog.messageText="从超星读书试读页获取原生目录"
        let title=CenteredTextField(frame:NSRect(x:0,y:0,width:330,height:26))
        title.placeholderString="可选书名，留空仅匹配首页书单"
        let term=query.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        title.stringValue=CatalogRecord.isbn(term)==nil ? term:(fields["书名"] ?? "")
        dialog.accessoryView=title
        dialog.informativeText=(resolve ? "先用本书题录在浙图读秀核对 DX 和 SS 号。\n":"核对 SS 号 "+input+"。\n")+"填写书名会把该检索词提交给超星读书，仅在试读页书号相符时采用目录。不会提交书籍文件。"+(text.string.isEmpty ? "":"\n获取成功将替换当前书签预览。")
        dialog.addButton(withTitle:"获取目录");dialog.addButton(withTitle:"取消")
        guard dialog.runModal() == .alertFirstButtonReturn else {return}
        requestTrial(input,title:title.stringValue)
    }
    func requestTrial(_ input:String,title:String){
        guard !closed,task==nil,sourceSSID.isEmpty || sourceSSID==input else {return}
        bookmarkButton.isEnabled=false;localButton.isEnabled=false;portalButton.isEnabled=false
        adopt.isEnabled=false;ssid.isEnabled=false;text.isEditable=false;query.isEnabled=false
        task=Task { @MainActor [weak self] in
            guard let self else {return}
            defer {self.finish()}
            do {
                let update:(String)->Void={ [weak self] in self?.status.stringValue=$0 }
                var local=fields
                let term=title.trimmingCharacters(in:.whitespacesAndNewlines)
                if !term.isEmpty {local["书名"]=term}
                let target=input.isEmpty ? try await DXReader.resolve(knownDX,fields:local,on:window,progress:update):input
                try Task.checkCancellation()
                let result=try await ChaoxingReader().fetch(ss:target,title:title,on:window,progress:update)
                try Task.checkCancellation()
                guard !closed else {return}
                ssid.stringValue=result.ssid
                receiveDirectory(result.text,ssid:result.ssid,native:true)
                status.stringValue=result.note
            } catch {
                guard !closed else {return}
                status.stringValue=(error is CancellationError ? "查询已取消":error.localizedDescription)+(text.string.isEmpty ? "":" 已保留查询前的预览。")
            }
        }
    }

    @objc func fetchDirectory() {
        let value=ssid.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        do {
            let target=value.isEmpty && RecordIDs.digits(knownDX,6...20) ? "":try ZhejiangBookmarkCodec.ssid(value)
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
                    let result=try await CatalogBrowser.shared.fetchDirectory(ssid:target,fields:fields,on:self.window,verifiedSS:{ [weak self] verified in
                        guard let self,!self.closed else {return}
                        self.ssid.stringValue=verified
                    }) { [weak self] message in
                        guard let self,!self.closed else {return}
                        self.status.stringValue=message
                    }
                    try Task.checkCancellation()
                    guard !self.closed else {return}
                    self.receiveDirectory(result.text,ssid:result.ssid,native:true)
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
        updateProof()
        text.isEditable=true;query.isEnabled=true
        adopt.isEnabled=onDirectory != nil && directorySSID != nil && (sourceSSID.isEmpty || directorySSID==sourceSSID)
        bookmarkButton.isEnabled=true;ssid.isEnabled=true;portalButton.isEnabled=true;localButton.isEnabled=true}}
    func receiveDirectory(_ content:String,ssid value:String,native:Bool=false) {
        guard !closed else{return}
        preserveStructure=native
        lastParent=nil;original=content;originalBase=base.stringValue
        text.string=content;text.undoManager?.removeAllActions(withTarget:text);text.setSelectedRange(NSRange(location:0,length:0))
        directorySSID=value;unshifted=nil;restoreButton.isEnabled=false;refreshReview()
        adopt.isEnabled=onDirectory != nil && (sourceSSID.isEmpty || sourceSSID==value)
        status.stringValue=adopt.isEnabled ? "已获取。请核对层级和目标页，再送到目录编辑。" : "查询号与当前图书不一致，可复制结果核对。"
    }
    @objc func adoptDirectory() {transfer(replacing:nil)}
    func transfer(replacing:Bool?) {
        guard task==nil,let directorySSID,(sourceSSID.isEmpty || directorySSID == sourceSSID),!text.string.isEmpty else{return}
        if let book=sourceBook,!book.usesPDGNumbering,!base.stringValue.isEmpty,
           !(1...book.pages.count).contains(firstBodyPage ?? 0) {
            status.stringValue="请填写正文第 1 页对应的有效物理页码。"
            return
        }
        if replacing==nil,let check=try? review(),check.differentBook {
            let alert=NSAlert()
            alert.messageText="这份书签可能属于其他图书"
            alert.informativeText="来稿与原目录都包含多条标题，但未找到相同标题。请核对书名、册次和页码。仍可将结果加入编辑草稿。"
            alert.addButton(withTitle:"返回核对");alert.addButton(withTitle:"仍添加到草稿")
            guard alert.runModal() == .alertSecondButtonReturn else {return}
        }
        replaceExisting=false
        if mode == .bookmarks,let book=sourceBook {
            do {
                _=try review()
                let rows=try ContentsTextCodec.chapters(text.string,book:book,base:proofBase)
                guard !rows.isEmpty else {throw ReaderFailure("尚无可添加的书签。")}
            } catch {
                focusIssue();status.stringValue=error.localizedDescription;return
            }
            if let replacing {replaceExisting=replacing}
            else if !book.chapters.isEmpty {
                let choice=NSAlert()
                choice.messageText="本书已有 \(book.chapters.count) 条目录"
                choice.informativeText="替换只影响目录编辑草稿。追加会保留现有条目，可能产生重复。保存前可关闭编辑器放弃更改。"
                choice.addButton(withTitle:"替换草稿");choice.addButton(withTitle:"取消")
                choice.addButton(withTitle:"追加到末尾")
                switch choice.runModal() {
                case .alertFirstButtonReturn:replaceExisting=true
                case .alertThirdButtonReturn:break
                default:return
                }
            }
        }
        if onDirectory?(text.string) != true {status.stringValue="请先处理编辑器中的提示，再添加目录。"}
    }
    @objc func copyDirectory() {NSPasteboard.general.clearContents();NSPasteboard.general.setString(text.string,forType:.string)}
    @objc func close() {pendingCheck?.cancel();closed=true;CatalogBrowser.shared.cancel(window);task?.cancel();task=nil;NativeDialog.dismiss(window);onClosed?()}
    func windowShouldClose(_ sender:NSWindow)->Bool {close();return false}
}
