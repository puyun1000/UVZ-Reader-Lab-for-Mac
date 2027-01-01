import AppKit

final class PageProofImageView: NSImageView {
    override var intrinsicContentSize: NSSize { NSSize(width:NSView.noIntrinsicMetric,height:NSView.noIntrinsicMetric) }
}
final class PageRepairWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    let window = ChineseWindow(contentRect:NSRect(x:0,y:0,width:1220,height:850),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
    let pageTable = NSTableView(), findingTable = NSTableView()
    let displayMode=NSSegmentedControl(labels:["列表","缩略图"],trackingMode:.selectOne,target:nil,action:nil)
    let grid=ProofGrid()
    private let edgeScroll=ProofEdgeScroll()
    private var dropHint:(location:NSPoint,gap:Int)?
    private let gridScroll=NSScrollView(),listScroll=NSScrollView()
    private let tileLayout=NSCollectionViewFlowLayout()
    private let tileSize=NSSlider(value:112,minValue:98,maxValue:200,target:nil,action:nil)
    private let selectionLabel=NSTextField(labelWithString:"")
    private let thumbnails=NSCache<NSNumber,NSImage>(),thumbnailQueue=OperationQueue()
    private var syncing=false
    private static let pageType=NSPasteboard.PasteboardType("lab.reader.proof-page")
    private let extended:Bool
    let numberField = CenteredTextField(string:"1")
    let search = NSSearchField(), physicalField = CenteredTextField(string:"1")
    let preview = PageProofImageView()
    private let main=NSSplitView()
    private let proof=ProofWindow()
    let backup = NSButton(checkboxWithTitle:"保存前备份",target:nil,action:nil)
    let preserveDates = NSButton(checkboxWithTitle:"保持文件日期",target:nil,action:nil)
    private let message = CenteredTextField(wrappingLabelWithString:"")
    private let evidenceLabel = CenteredTextField(wrappingLabelWithString:"点选检查结果可查看原图和核对依据。")
    private let saveButton = NSButton(title:"应用页面修改",target:nil,action:nil)
    private let scanButton = NSButton(title:"检查缺页与错编",target:nil,action:nil)
    private let typeScanButton = NSButton(title:"自动识别类型",target:nil,action:nil)
    private var typeScanning=false
    private var typeReview=Set<Int>()
    private let side=NSSegmentedControl(labels:["页前","页后"],trackingMode:.selectOne,target:nil,action:nil)
    let bodyStart=CenteredTextField(string:"1")
    private(set) var typeButtons=[Int:NSButton]()
    private(set) var numberingButtons=[NSButton]()
    private let destination=CenteredTextField(string:"")
    private var positions=[Int:Int]()
    private(set) var sequence:PageSequence
    private let folio=NSTextField(labelWithString:"")
    private var folios=[Int:Int]()
    private var history=[(PageSequence,[Int:PageCorrection],[Int],Set<Int>,[PageFinding],String)]()
    private let book: BookArchive
    private let extra: [InspectionTarget]
    private var rows: [Int] = []
    private(set) var pending: [Int:PageCorrection] = [:]
    private(set) var findings: [PageFinding]
    private(set) var isSaving = false
    private(set) var didScan = false
    private var closed = false, scanGeneration = UUID(), previewGeneration = UUID()
    private let scanQueue = OperationQueue(), previewQueue = OperationQueue(), folioQueue = OperationQueue()
    var onApplied: ((BookArchive,[Int:Int]) -> Void)?
    var onClosed: (() -> Void)?
    init(book: BookArchive, current: Int, extra: [InspectionTarget] = [], findings: [PageFinding]? = nil) {
        extended=book.storesNativeInformation || book.isZip && !book.pages.contains{$0.pdfPage != nil}
        self.book = book;sequence=PageSequence(book);self.extra = extra; self.findings = findings ?? PageInspection.structural(book)
        super.init(); rows = Array(book.pages.indices);positions=Dictionary(uniqueKeysWithValues:rows.map{($0,$0)})
        window.title = "页面校对与缺页检查 — " + book.title; window.isReleasedWhenClosed = false; window.minSize = NSSize(width:980,height:650); window.delegate = self
        scanQueue.maxConcurrentOperationCount = 1; scanQueue.qualityOfService = .utility
        previewQueue.maxConcurrentOperationCount = 1; previewQueue.qualityOfService = .userInitiated
        folioQueue.maxConcurrentOperationCount=1;folioQueue.qualityOfService = .utility
        let intro=CenteredTextField(wrappingLabelWithString:extended
            ? "编号并排序：空白按正文，按类型排列。　按行编号：空白继承上一类型，首行空白按正文。　两种方式都处理全书，点击应用后才写入。"
            : "选择一页或多页，点击类型，填写起始页号后点“选页设号”。")
        if let reason=book.loose?.localMapReason {
            intro.stringValue=reason+"。类型与页号仅保存在本机，原书及目录保持不变。请用“按行编号”或“选页设号”。"
        }
        intro.font = .systemFont(ofSize:12);intro.textColor = .secondaryLabelColor
        search.placeholderString = "按文件名或类型筛选"; search.target = self; search.action = #selector(filterRows)
        physicalField.widthAnchor.constraint(equalToConstant:60).isActive = true; physicalField.target = self; physicalField.action = #selector(goPhysical)
        displayMode.target=self;displayMode.action=#selector(changeDisplay);displayMode.selectedSegment=0
        displayMode.setImage(NSImage(systemSymbolName:"list.bullet",accessibilityDescription:nil),forSegment:0)
        displayMode.setImage(NSImage(systemSymbolName:"square.grid.2x2",accessibilityDescription:nil),forSegment:1)
        search.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let navigation = NSStackView(views:[displayMode,search,CenteredTextField(labelWithString:"物理页"),physicalField,button("定位",#selector(goPhysical))]); navigation.spacing = 8
        configure(pageTable,columns:[("file","行序 · 来源",166),("number","原类型 · 页号",102),("type","指定类型",82),("target",book.isZip || !extended ? "目标文件名":"目标类型 · 页号",170)])
        pageTable.allowsMultipleSelection = true
        let pages=NSView()
        configureViews(in:pages)
        preview.imageScaling = .scaleProportionallyUpOrDown; preview.wantsLayer = true; preview.layer?.backgroundColor = NSColor.underPageBackgroundColor.cgColor
        let left = NSStackView(views:[navigation,pages]); left.orientation = .vertical; left.alignment = .leading; left.spacing = 8
        navigation.widthAnchor.constraint(equalTo:left.widthAnchor).isActive = true; pages.widthAnchor.constraint(equalTo:left.widthAnchor).isActive = true
        let previewBar=NSStackView(views:[NSView(),folio,button("对照页码",#selector(compareFolios))])
        let right=NSStackView(views:[previewBar,preview]);right.orientation = .vertical;right.spacing=8
        previewBar.widthAnchor.constraint(equalTo:right.widthAnchor).isActive=true
        preview.widthAnchor.constraint(equalTo:right.widthAnchor).isActive=true
        main.isVertical = true; main.dividerStyle = .thin; main.addArrangedSubview(left); main.addArrangedSubview(right)
        left.widthAnchor.constraint(greaterThanOrEqualToConstant:530).isActive = true; preview.widthAnchor.constraint(greaterThanOrEqualToConstant:320).isActive = true
        func tool(_ title:String,_ symbol:String,_ action:Selector,_ tag:Int=0)->NSButton {
            let b=button(title,action);b.tag=tag
            b.image=NSImage(systemSymbolName:symbol,accessibilityDescription:nil);b.imagePosition = .imageLeading
            return b
        }
        side.selectedSegment=1
        destination.placeholderString="物理页";destination.widthAnchor.constraint(equalToConstant:62).isActive=true
        bodyStart.widthAnchor.constraint(equalToConstant:64).isActive=true
        bodyStart.toolTip="整本重新编号时，正文从此页号起算，其他类型独立累计。"
        let modify=#selector(modifyPages(_:))
        let sorted=tool("编号并排序","list.number",#selector(renumber(_:)),0)
        let inPlace=tool("按行编号","text.line.first.and.arrowtriangle.forward",#selector(renumber(_:)),1)
        sorted.toolTip="全书按行累计后依阅读次序排列。文前辅文、彩插及图版跟随其前的文前页面。未标记行按正文处理，第二张 cov 自动成为封底。"
        inPlace.toolTip="保留行序。只须指定每段第一页，空白行沿用上一个类型。"
        numberingButtons=[sorted,inPlace]
        let tools=NSStackView(views:[tool("上移","arrow.up",modify,4),tool("下移","arrow.down",modify,5),sorted,inPlace,
            CenteredTextField(labelWithString:"正文起号"),bodyStart,NSView(),side,
            tool("插入缺页","doc.badge.ellipsis",modify,2),tool("空白页","doc.badge.plus",modify,1),
            tool("删除","trash",modify,3)])
        if sequence.localOnly {
            for v in tools.arrangedSubviews where v===side || v===sorted || (v as? NSButton)?.action==modify {
                v.isHidden=true
            }
        }
        tools.isHidden = !extended;tools.spacing=7
        let types=NSStackView();types.spacing=5
        let extras=NSStackView();extras.spacing=5;extras.isHidden = !extended
        let sections=NSStackView(views:[CenteredTextField(labelWithString:"独立编号")]);sections.spacing=5
        extras.addArrangedSubview(CenteredTextField(labelWithString:"不占页码"))
        for g in PageKey.readingOrder {
            let b=button(PageKey.titles[g],#selector(setType(_:)))
            b.tag=g;b.setButtonType(.pushOnPushOff)
            b.toolTip="标记为"+PageKey.titles[g]+" · "+PageSequence.key(g,g==7 ? 2:1).name
            typeButtons[g]=b
            if PageKey.supplements.contains(g) {
                b.toolTip="仅标记所选图像，另行计数。重排时紧跟前一张原页，不占用正文页号。"
                extras.addArrangedSubview(b)
            } else if g>=14 {sections.addArrangedSubview(b)}
            else {types.addArrangedSubview(b)}
        }
        types.addArrangedSubview(NSView())
        let clear=button("留空",#selector(setType(_:)));clear.tag = -1;clear.toolTip="清除选中行的类型标记"
        types.addArrangedSubview(clear)
        let all=button("全部留空",#selector(setType(_:)));all.tag = -2;all.isHidden = !extended;typeButtons[-2]=all
        types.addArrangedSubview(all)
        types.addArrangedSubview(button("沿用现有",#selector(restoreTypes)))
        numberField.widthAnchor.constraint(equalToConstant:70).isActive=true
        let jump=NSStackView(views:[CenteredTextField(labelWithString:"移至第"),destination,tool("移动","arrow.up.arrow.down",modify)])
        jump.isHidden = !extended || sequence.localOnly
        let edits=NSStackView(views:[CenteredTextField(labelWithString:"选页起号"),numberField,button("选页设号",#selector(queueSelection)),jump,NSView(),selectionLabel,tileSize,
            tool("撤销","arrow.uturn.backward",#selector(removeSelection)),button("重置",#selector(clearChanges))])
        edits.spacing=8
        numberField.target=self;numberField.action=#selector(queueSelection)
        destination.target=jump.arrangedSubviews.last;destination.action=#selector(NSButton.performClick(_:))
        pageTable.target=self;pageTable.doubleAction=#selector(editNumber)
        configure(findingTable,columns:[("finding","检查结果（疑似问题须核对原图）",1120)])
        let issues = NSScrollView(); issues.documentView = findingTable; issues.hasVerticalScroller = true; issues.hasHorizontalScroller = true; issues.borderType = .bezelBorder; issues.heightAnchor.constraint(equalToConstant:102).isActive = true
        scanButton.target = self; scanButton.action = #selector(startScan); scanButton.bezelStyle = .rounded
        typeScanButton.target=self;typeScanButton.action=#selector(startTypeScan);typeScanButton.isHidden = !extended
        let checking = NSStackView(views:[scanButton,typeScanButton,button("采用所选建议",#selector(useFinding)),NSView()]); checking.spacing = 8
        for item in [checking,issues] {
            left.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo:left.widthAnchor).isActive=true
        }
        pages.heightAnchor.constraint(greaterThanOrEqualToConstant:120).isActive=true
        preview.setContentHuggingPriority(.defaultLow,for:.vertical)
        preview.imageAlignment = .alignCenter
        let secondaryTypes=NSStackView(views:[sections,NSView(),extras]);secondaryTypes.spacing=10
        backup.state = AppSettings().backups ? .on : .off; preserveDates.state = AppSettings().preserveFileDates ? .on : .off
        saveButton.target = self; saveButton.action = #selector(applyChanges); saveButton.bezelStyle = .rounded
        let close = button("关闭",#selector(closeWindow)); close.keyEquivalent = "\u{1b}"
        let footer = NSStackView()
        if sequence.localOnly {
            saveButton.title="仅存本机"
            let clear=button("清除本机校对…",#selector(clearLocalMap))
            clear.isEnabled=book.loose?.localMap != nil
            footer.addArrangedSubview(clear)
            footer.addArrangedSubview(CenteredTextField(labelWithString:clear.isEnabled ? "已载入本机校对":"原 PDF 不会改动"))
        } else {
            footer.addArrangedSubview(backup)
            footer.addArrangedSubview(preserveDates)
        }
        for v in [NSView(),close,saveButton] {footer.addArrangedSubview(v)}
        footer.spacing=12
        message.font = .systemFont(ofSize:11); message.textColor = .secondaryLabelColor
        evidenceLabel.font = .systemFont(ofSize:12); evidenceLabel.textColor = .secondaryLabelColor
        let root = NSStackView(views:[tools,types,secondaryTypes,intro,main,edits,evidenceLabel,message,footer]); root.orientation = .vertical; root.alignment = .leading; root.spacing = 8
        let host = NSView(); window.contentView = host; root.translatesAutoresizingMaskIntoConstraints = false; host.addSubview(root)
        NSLayoutConstraint.activate([root.leadingAnchor.constraint(equalTo:host.leadingAnchor,constant:16),root.trailingAnchor.constraint(equalTo:host.trailingAnchor,constant:-16),root.topAnchor.constraint(equalTo:host.topAnchor,constant:16),root.bottomAnchor.constraint(equalTo:host.bottomAnchor,constant:-16),main.heightAnchor.constraint(greaterThanOrEqualToConstant:210)])
        for view in [tools,types,secondaryTypes,intro,main,edits,evidenceLabel,message,footer] where !view.isHidden { view.widthAnchor.constraint(equalTo:root.widthAnchor).isActive = true }
        main.setContentHuggingPriority(.defaultLow,for:.vertical)
        window.contentView?.layoutSubtreeIfNeeded()
        pageTable.selectRowIndexes(IndexSet(integer:min(max(0,current),rows.count-1)),byExtendingSelection:false)
        updateMessage()
    }
    private func button(_ title: String,_ action: Selector) -> NSButton { let b = NSButton(title:title,target:self,action:action); b.bezelStyle = .rounded; return b }
    private func configure(_ table: NSTableView, columns: [(String,String,CGFloat)]) {
        for (id,title,width) in columns { let column = NSTableColumn(identifier:.init(id)); column.title = title; column.width = width; table.addTableColumn(column) }
        table.dataSource = self; table.delegate = self; table.rowHeight = 29; table.usesAlternatingRowBackgroundColors = true; table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
    }
    func show(on parent: NSWindow,automaticallyRecognize:Bool=false) {
        window.setContentSize(NamingFormLayout.reviewSize(on:parent))
        NativeDialog.present(window,on:parent)
        window.contentView?.layoutSubtreeIfNeeded()
        // Keep room for a full portrait leaf; the divider remains draggable.
        let width=max(320,(main.bounds.height-34)*0.78)
        main.setPosition(max(530,main.bounds.width-width-main.dividerThickness),ofDividerAt:0)
        window.contentView?.layoutSubtreeIfNeeded()
        selectPreview()
        if automaticallyRecognize {startTypeScan()} else {startScan()}
    }
    func numberOfRows(in tableView: NSTableView) -> Int { tableView === pageTable ? rows.count : findings.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let field = CenteredTextField(labelWithString:""); field.lineBreakMode = .byTruncatingMiddle; field.font = .systemFont(ofSize:12)
        if tableView === findingTable { field.stringValue = findings[row].text; field.toolTip = findings[row].text; return field }
        let id=rows[row],key=sequence.keys[id]!
        let page=id>=0 ? book.pages[id]:nil
        switch tableColumn?.identifier.rawValue {
        case "type":
            field.stringValue=(typeReview.contains(id) ? "？ ":"")+(sequence.marks[id].map{PageKey.titles[$0]} ?? "")
            if typeReview.contains(id) {field.textColor = .systemOrange;field.toolTip="自动识别待核对"}
            field.font = .systemFont(ofSize:12,weight:.medium)
            if sequence.unnumbered.contains(id) {field.textColor = .controlAccentColor}
        case "number":field.stringValue=page?.label ?? "新增"
        case "target":
            let changed=page==nil || page?.key.group != key.group || page?.number != key.number
            if sequence.unnumbered.contains(id) {field.stringValue="待编号";field.textColor = .secondaryLabelColor}
            else {
                field.stringValue=book.storesNativeInformation ? PageKey.titles[key.group]+" · "+String(key.number):
                    (sequence.normalizedNames || page?.key.group != key.group || page?.number != key.number ? key.name:(page?.name ?? key.name))
                if changed || (!book.storesNativeInformation && field.stringValue != page?.name) {field.textColor = .controlAccentColor}
            }
        default:
            let name=page.map{book.storesNativeInformation ? "原第 \(id+1) 页":$0.name} ?? (sequence.inserts[id]?.marked==true ? "原书缺页":"空白页")
            field.stringValue="\(filtering ? (positions[id] ?? row)+1:row+1)  ·  "+name
        }
        field.toolTip=field.stringValue;return field
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        if notification.object as? NSTableView === pageTable {
            guard !syncing else {return}
            selectPreview()
        }
        else if findings.indices.contains(findingTable.selectedRow) {
            let finding=findings[findingTable.selectedRow];evidenceLabel.stringValue=finding.text
            if let physical=finding.page {selectPhysical(physical)}
        }
    }
    private var selected:[Int] {pageTable.selectedRowIndexes.compactMap{rows.indices.contains($0) ? rows[$0]:nil}}
    private var filtering:Bool {!search.stringValue.isEmpty}
    private func focus(_ ids:[Int]) {
        search.stringValue="";rows=sequence.order
        positions=Dictionary(uniqueKeysWithValues:rows.enumerated().map{($1,$0)})
        reloadPages(selecting:IndexSet(ids.compactMap{positions[$0]}))
    }
    func selectPhysical(_ physical:Int) {
        guard physical>0,physical<=book.pages.count,sequence.keys[physical-1] != nil else {
            evidenceLabel.stringValue="此原页已加入删除列表。";return
        }
        focus([physical-1])
    }
    @objc func compareFolios() {
        guard let id=selected.first,id>=0,book.pages.count>=2 else {message.stringValue="请选择原书页面。";return}
        let finding=findings.indices.contains(findingTable.selectedRow) ? findings[findingTable.selectedRow]:nil
        let reference=finding?.page==id+1 ? finding?.referencePage:nil
        let other=reference.map{$0-1} ?? (id>0 ? id-1:1)
        proof.show("相邻原页与印刷读数",on:window,compare:true) { [book] in
            try [id,other].sorted().map { index in
                let image=try book.pageImage(at:index)
                let number=try? PageInspection.printed(book,index:index)
                if number==nil,index>0,index+1<book.pages.count,
                   let before=try? PageInspection.printed(book,index:index-1),
                   let after=try? PageInspection.printed(book,index:index+1),
                   let guess=PageInspection.implied([before,nil,after],1) {
                    return ("原书物理第 \(index+1) 页 · 未读到印刷页码，前后推测为 \(guess)",image)
                }
                return ("原书物理第 \(index+1) 页 · 印刷页 "+(number.map(String.init) ?? "未识别"),image)
            }
        }
    }
    @objc func goPhysical(){
        let p=physicalField.integerValue
        guard p>0,p<=sequence.order.count else {message.stringValue="物理页超出范围。";return}
        focus([sequence.order[p-1]])
    }
    @objc func filterRows() {
        let value=search.stringValue.lowercased()
        rows=sequence.order.filter { id in
            guard let key=sequence.keys[id] else {return false}
            if let mark=sequence.marks[id],PageKey.titles[mark].contains(value) {return true}
            return value.isEmpty || key.name.lowercased().contains(value) || PageAddressing.titles[key.group].contains(value) || (id>=0 && book.pages[id].name.lowercased().contains(value))
        }
        reloadPages(selecting:rows.isEmpty ? IndexSet():IndexSet(integer:0))
    }
    private func selectPreview() {
        guard window.isVisible else {return}
        let generation=UUID();previewGeneration=generation;previewQueue.cancelAllOperations();folioQueue.cancelAllOperations();preview.image=nil
        let ids=selected
        selectionLabel.stringValue="已选 \(ids.count) 页" + (extended ? " · 可拖动排序":"")
        guard !closed,!isSaving,let id=ids.first,let key=sequence.keys[id] else {folio.stringValue="";refreshTypes();return}
        physicalField.integerValue=(positions[id] ?? id)+1
        refreshTypes();numberField.integerValue=key.number
        let snapshot=sequence,needsReading = !key.isSupplement && id>=0 && folios[id]==nil
        folio.stringValue=key.isSupplement ? "不占页码" : id<0 ? "新增页":(folios[id].map{"印刷页 \($0)"} ?? "核对中…")
        folio.toolTip="按页面图像识别的印刷页码。页序和类型调整只改变逻辑编号。"
        previewQueue.addOperation { [weak self,book] in
            let image=try? snapshot.inserts[id].map{try snapshot.blank($0)} ?? book.pageImage(at:id)
            DispatchQueue.main.async {
                guard let self,!self.closed,self.previewGeneration==generation else {return}
                guard let image else {
                    self.folio.stringValue="原页预览失败，请重新选择该页"
                    return
                }
                self.preview.image=NSImage(cgImage:image,size:NSSize(width:image.width,height:image.height))
                guard needsReading else {return}
                // OCR for a previous selection must not block the next image.
                self.folioQueue.addOperation { [weak self,book] in
                    let native=(try? book.vectorPage(at:id)).flatMap{PageTypeRecognition.nativeFolio($0)}
                    let number=native ?? (try? PageInspection.printedImage(image))
                    DispatchQueue.main.async {
                        guard let self,!self.closed,self.previewGeneration==generation else {return}
                        self.folios[id]=number
                        self.folio.stringValue=number.map{"印刷页 \($0)"} ?? "印刷页未识别"
                    }
                }
            }
        }
    }
    private func stopTypeScanForEdit() {
        guard typeScanning else {return}
        scanGeneration=UUID();scanQueue.cancelAllOperations();typeScanning=false
        typeScanButton.title="自动识别类型"
        evidenceLabel.stringValue="已停止自动识别，保留手动修改。"
    }
    private func remember(){
        stopTypeScanForEdit()
        history.append((sequence,pending,selected,typeReview,findings,evidenceLabel.stringValue))
        if history.count>12 {history.removeFirst()}
    }
    private func refreshTypes() {
        let ids=selected
        let groups=Set(ids.map{sequence.marks[$0] ?? -1})
        for (group,b) in typeButtons where group>=0 {
            let active=groups.count==1 && groups.contains(group)
            b.state=active ? .on:.off
            b.contentTintColor=active ? .controlAccentColor:nil
        }
    }
    @objc private func editNumber() {
        guard pageTable.clickedRow>=0 else {return}
        numberField.selectText(nil)
    }
    @objc func setType(_ sender:NSButton) {
        let ids=sender.tag == -2 ? sequence.order:selected
        guard !isSaving,!ids.isEmpty else {refreshTypes();return}
        remember()
        sequence.mark(ids,group:sender.tag<0 ? nil:sender.tag)
        if sender.tag>=0 {typeReview.subtract(ids)}
        if sender.tag==7 {numberField.integerValue=2}
        else if sender.tag==0 {numberField.integerValue=1}
        refreshMarks()
    }
    @objc func restoreTypes() {
        guard !isSaving else {return}
        remember();sequence.useCurrentTypes();refreshMarks()
    }
    private func refreshMarks() {
        pageTable.reloadData(forRowIndexes:IndexSet(integersIn:0..<rows.count),columnIndexes:IndexSet([2,3]))
        if showingGrid {syncGrid(reveal:false)}
        refreshTypes();updateMessage()
    }
    @objc func renumber(_ sender:NSButton) {
        guard extended,!isSaving,(!sequence.localOnly || sender.tag==1) else {return}
        guard let start=Int(bodyStart.stringValue.trimmingCharacters(in:.whitespaces)) else {
            message.stringValue="请输入正文起号。";return
        }
        var next=sequence
        do {
            try next.renumber(sender.tag==0 ? .sorted:.inPlace,bodyStart:start)
            let ids=selected
            remember();sequence=next;pending.removeAll()
            focus(ids.isEmpty ? [next.order[0]]:ids);updateMessage()
        } catch {message.stringValue=error.localizedDescription;message.textColor = .systemRed}
    }
    @objc func queueSelection(){
        let ids=selected
        guard !isSaving,!ids.isEmpty,let n=Int(numberField.stringValue.trimmingCharacters(in:.whitespaces)),n>=0,n<=1000000-ids.count else {message.stringValue="请选择页面，并输入有效的起始页号。";return}
        let groups=Set(ids.compactMap{sequence.marks[$0] ?? sequence.keys[$0]?.group})
        guard groups.count==1,let group=groups.first,PageKey.prefixes.indices.contains(group) else {
            message.stringValue="请先为所选页面指定同一种类型。";return
        }
        remember()
        for (offset,id) in ids.enumerated() where id>=0 {pending[id]=PageCorrection(page:id+1,group:group,number:n+offset)}
        sequence.recode(ids,group:group,number:n)
        typeReview.subtract(ids);focus(ids);updateMessage()
    }
    @objc func removeSelection(){
        guard !isSaving,let last=history.popLast() else {return}
        stopTypeScanForEdit()
        sequence=last.0;pending=last.1;typeReview=last.3;findings=last.4;findingTable.reloadData();evidenceLabel.stringValue=last.5
        focus(last.2);updateMessage()
    }
    @objc func clearChanges(){
        guard !isSaving else {return}
        stopTypeScanForEdit()
        bodyStart.integerValue=1;sequence=PageSequence(book);pending.removeAll();history.removeAll();typeReview.removeAll();findings=PageInspection.structural(book);findingTable.reloadData()
        evidenceLabel.stringValue="已恢复原有页面类型。"
        focus([min(book.pages.count-1,max(0,physicalField.integerValue-1))]);updateMessage()
    }
    @objc func useFinding(){
        guard !isSaving,findings.indices.contains(findingTable.selectedRow),let change=findings[findingTable.selectedRow].suggestion,
              sequence.keys[change.page-1] != nil else {message.stringValue="此项没有可直接采用的建议，请对照原图。";return}
        selectPhysical(change.page);remember()
        pending[change.page-1]=change
        sequence.recode([change.page-1],group:change.group,number:change.number)
        focus([change.page-1]);updateMessage()
    }
    @objc func modifyPages(_ sender:NSButton) {
        guard !sequence.localOnly else {return}
        let ids=selected
        guard !isSaving,let id=ids.first,let pos=positions[id] else {message.stringValue="请先选择页面。";return}
        var next=sequence,selection=ids
        do {
            switch sender.tag {
            case 4,5:
                let delta=sender.tag==4 ? -1:1
                guard let last=ids.last,let end=positions[last],end-pos+1==ids.count else {throw ReaderFailure("上移或下移请连续选页，分散选页可用“移动”。")}
                guard pos+delta>=0,end+delta<next.order.count else {throw ReaderFailure("已到页面边界。")}
                try next.move(Set(ids),to:pos+delta)
            case 1,2:
                guard ids.count==1 else {throw ReaderFailure("请只选一张参照页，插页与它同尺寸。")}
                selection=[try next.insert(by:id,before:side.selectedSegment==0,marked:sender.tag==2)]
            case 3:
                let selected=Set(ids),affected=next.affected(selected)
                var fallback=PageSequence.Fallback.next,replace=false
                if !affected.isEmpty {
                    let alert=NSAlert(),picker=NSPopUpButton(),field=CenteredTextField(string:"")
                    alert.messageText="删除后，\(affected.count) 条书签跳到哪里？"
                    var proposal=next
                    try proposal.delete(selected)
                    let targets=proposal.chapters()
                    alert.informativeText="下方列出当前物理页和默认顺延后的落点。相邻方向无可用页时改用另一侧。"
                    picker.addItems(withTitles:["下一页，原位补缺时改指提示页","上一页","指定当前预览中的物理页","原位换成同尺寸的“原书缺页”"])
                    field.placeholderString="仅在指定物理页时填写"
                    let list=NSScrollView(frame:NSRect(x:0,y:0,width:400,height:115)),view=NSTextView()
                    list.hasVerticalScroller=true;view.isEditable=false;view.isVerticallyResizable=true
                    view.frame=list.bounds;view.textContainer?.widthTracksTextView=true
                    view.string=affected.map{ i in
                        "第 \((positions[next.anchors[i]] ?? 0)+1) 页 → 第 \(targets[i].pageIndex+1) 页　"+book.chapters[i].title
                    }.joined(separator:"\n")
                    list.documentView=view;list.widthAnchor.constraint(equalToConstant:400).isActive=true;list.heightAnchor.constraint(equalToConstant:115).isActive=true
                    let stack=NSStackView(views:[list,picker,field]);stack.orientation = .vertical
                    stack.frame=NSRect(x:0,y:0,width:410,height:190)
                    field.widthAnchor.constraint(equalToConstant:270).isActive=true
                    alert.accessoryView=stack;alert.addButton(withTitle:"加入草稿");alert.addButton(withTitle:"保留原页，稍后核对")
                    guard alert.runModal() == .alertFirstButtonReturn else {return}
                    replace=picker.indexOfSelectedItem==3
                    if picker.indexOfSelectedItem==1 {fallback = .previous}
                    if picker.indexOfSelectedItem==2 {
                        guard let target=Int(field.stringValue),target>=1,target<=next.order.count else {throw ReaderFailure("请填写有效物理页。")}
                        fallback = .page(next.order[target-1])
                    }
                }
                if replace {
                    selection=try next.replaceWithMarkers(selected)
                } else {
                    try next.delete(selected,fallback:fallback);selection=[next.order[min(pos,next.order.count-1)]]
                }
            default:
                guard let dest=Int(destination.stringValue),dest>0 else {throw ReaderFailure("请输入移动后的物理页。")}
                try next.move(Set(ids),to:dest-1)
            }
            remember();sequence=next;focus(selection);updateMessage()
        } catch {message.stringValue=error.localizedDescription;message.textColor = .systemRed}
    }
    private func updateMessage() {
        let changed=extended ? sequence.changed:!pending.isEmpty
        for b in numberingButtons {b.isEnabled=extended && !isSaving && (!sequence.localOnly || b.tag==1)}
        saveButton.isEnabled=changed && !isSaving
        message.textColor = .secondaryLabelColor
        if sequence.needsNumbering {
            saveButton.isEnabled=false
            if extended,selected.contains(where:{PageKey.supplements.contains(sequence.marks[$0] ?? -1)}) {
                message.stringValue="无页码图像只标记所选行。保留原书位置请选“按行编号”，确认页序和正文起号后再应用。"
                return
            }
            message.stringValue=extended ? "已标记 \(sequence.marks.count) 页 · 全书 \(sequence.order.count) 页。请选择编号方式，或用“选页设号”单独修改选中页。":"标记后请点击“选页设号”。"
            return
        }
        guard changed else {message.stringValue="共 \(sequence.order.count) 页 · 当前页序及页号与原书一致。双击列表行可指定选页起号。";return}
        do {
            if extended {try sequence.validate()}
            else {_=try PageCorrectionPlan(book:book,changes:Array(pending.values))}
            if sequence.localOnly {message.stringValue="本机校对只记类型和页号。相同文件改名后仍可使用。";return}
            message.stringValue="调整后共 \(sequence.order.count) 页 · 新增 \(sequence.inserts.count) 页 · 删除 \(sequence.removed.count) 页。目录及阅读位置跟随原图。"
        } catch {message.stringValue=error.localizedDescription;message.textColor = .systemRed;saveButton.isEnabled=false}
    }
    @objc func startTypeScan() {
        guard extended,!isSaving else {return}
        if typeScanning {
            scanGeneration=UUID();scanQueue.cancelAllOperations();typeScanning=false
            typeScanButton.title="自动识别类型";updateMessage();return
        }
        guard !sequence.changed,!sequence.needsNumbering else {
            message.stringValue="请先保存或重置现有页面草稿，再自动识别。";return
        }
        scanQueue.cancelAllOperations();scanButton.title="检查缺页与错编"
        let generation=UUID();scanGeneration=generation;typeScanning=true
        typeScanButton.title="停止类型识别";message.stringValue="正在核对标签、目录、页面版式及印刷页码…"
        let operation=BlockOperation()
        operation.addExecutionBlock { [weak self,weak operation,book] in
            let result=Result {try PageTypeRecognition.scan(book,cancelled:{operation?.isCancelled != false},progress:{ page in
                DispatchQueue.main.async {
                    guard let self,!self.closed,self.scanGeneration==generation else {return}
                    self.message.stringValue="正在抽查物理第 \(page) 页（全书 \(book.pages.count) 页），可随时停止。"
                }
            })}
            DispatchQueue.main.async {
                guard let self,!self.closed,self.scanGeneration==generation else {return}
                self.typeScanning=false;self.typeScanButton.title="自动识别类型"
                do {
                    let proposal=try result.get()
                    var next=self.sequence;try next.adoptRecognition(proposal)
                    self.remember();self.sequence=next
                    self.typeReview=Set(proposal.findings.compactMap{$0.page.map{$0-1}})
                    self.findings=proposal.findings;self.findingTable.reloadData()
                    self.focus(self.selected);self.updateMessage()
                    self.evidenceLabel.stringValue="自动标记 \(proposal.changed) 页 · \(proposal.findings.count) 页待核对。可修改、撤销或重置，应用后才保存。"
                } catch {self.message.stringValue=error.localizedDescription}
            }
        }
        scanQueue.addOperation(operation)
    }
    @objc func startScan() {
        guard !isSaving,!typeScanning else {return}
        if scanButton.title=="停止检查" {
            scanGeneration=UUID();scanQueue.cancelAllOperations();scanButton.title="检查缺页与错编";updateMessage();return
        }
        let generation = UUID(); scanGeneration = generation; scanQueue.cancelAllOperations(); scanButton.title="停止检查"; didScan = false
        message.stringValue = "正在核对目录与候选页面文字…"
        let operation = BlockOperation(); operation.addExecutionBlock { [weak self,weak operation,book,extra] in
            let result = Result { try PageInspection.scan(book,extra:extra,cancelled:{ operation?.isCancelled != false },progress:{ done,total in
                DispatchQueue.main.async { guard let self,!self.closed,self.scanGeneration == generation else { return }; if !self.sequence.changed && !self.sequence.needsNumbering {self.message.stringValue = "正在核对 \(done) / \(total)，可随时停止。" } }
            }) }
            DispatchQueue.main.async {
                guard let self,!self.closed,self.scanGeneration == generation else { return }; self.scanButton.title="检查缺页与错编"; self.didScan = true; self.updateMessage()
                switch result { case .success(let findings): self.findings = findings; self.findingTable.reloadData(); self.evidenceLabel.stringValue = findings.first(where:{$0.id=="low-coverage"})?.text ?? "检查完成：\(findings.count) 条提示。请选中提示查看原图，建议须人工确认。"
                case .failure(let error): self.message.stringValue = "部分页面未能核对："+error.localizedDescription }
            }
        }; scanQueue.addOperation(operation)
    }
    @objc private func clearLocalMap() {
        guard !isSaving,!typeScanning,sequence.localOnly,book.loose?.localMap != nil else {return}
        let alert=NSAlert()
        alert.messageText="清除这本书的本机校对？"
        alert.informativeText="将恢复原书的类型和页号，并放弃当前校对草稿。内容完全相同的副本共用记录。原 PDF 不会改动。"
        alert.addButton(withTitle:"取消")
        alert.addButton(withTitle:"清除本机校对")
        guard alert.runModal() == .alertSecondButtonReturn else {return}
        commit(sequence,changes:[],clearLocal:true)
    }
    @objc func applyChanges() {
        guard !isSaving,!typeScanning,saveButton.isEnabled else {return}
        let draft=sequence,useSequence=extended
        if !typeReview.isEmpty {
            let alert=NSAlert();alert.messageText="仍有 \(typeReview.count) 页自动分类待核对"
            alert.informativeText="可继续核对原图或按当前草稿应用。页面类型和页号将按当前目标列保存。"
            alert.addButton(withTitle:"继续核对");alert.addButton(withTitle:"按当前草稿应用")
            guard alert.runModal() == .alertSecondButtonReturn else {return}
        }
        let redirected=useSequence ? book.chapters.indices.filter{book.chapters[$0].pageIndex>=0 && draft.anchors[$0] != book.chapters[$0].pageIndex}:[]
        if useSequence && (!draft.removed.isEmpty || !redirected.isEmpty) {
            let alert=NSAlert(),chapters=draft.chapters()
            alert.messageText="确认应用修改？删除 \(draft.removed.count) 页，改指 \(redirected.count) 条书签"
            alert.informativeText="原书将被替换，建议先勾选备份。PDF 删除不适用于保密擦除。"
            if !redirected.isEmpty {
                let scroll=NSScrollView(frame:NSRect(x:0,y:0,width:405,height:140))
                let view=NSTextView(frame:scroll.bounds);view.isEditable=false
                view.isVerticallyResizable=true;view.textContainer?.widthTracksTextView=true
                view.string=redirected.map{ i in
                    let j=chapters[i].pageIndex
                    return "原第 \(book.chapters[i].pageIndex+1) 页 → 第 \(j+1) 页"+(draft.inserts[draft.order[j]]?.marked==true ? "（原书缺页）":"")+"　"+chapters[i].title
                }.joined(separator:"\n")
                scroll.documentView=view;scroll.hasVerticalScroller=true;alert.accessoryView=scroll
            }
            alert.addButton(withTitle:"取消");alert.addButton(withTitle:"应用修改")
            guard alert.runModal() == .alertSecondButtonReturn else {return}
        }
        let changes = Array(pending.values)
        do { if useSequence {try draft.validate()} else {_ = try PageCorrectionPlan(book:book,changes:changes)} } catch { message.stringValue = error.localizedDescription; return }
        commit(draft,changes:changes)
    }
    private func commit(_ draft:PageSequence,changes:[PageCorrection],clearLocal:Bool=false) {
        let useSequence=extended
        edgeScroll.stop();thumbnailQueue.cancelAllOperations();previewQueue.cancelAllOperations();folioQueue.cancelAllOperations()
        isSaving = true; scanButton.title="检查缺页与错编";saveButton.isEnabled = false; pageTable.isEnabled = false; findingTable.isEnabled = false; scanQueue.cancelAllOperations(); scanGeneration = UUID()
        message.stringValue = draft.localOnly ? "正在核对本机页号记录…":"正在校验图书并应用页面修改…"
        let backups = backup.state == .on, preserve = preserveDates.state == .on
        DispatchQueue.global(qos:.userInitiated).async { [weak self,book] in
            let result = Result { () throws -> (BookArchive,[Int:Int]) in
                if draft.localOnly {return try draft.persistLocalMap(clear:clearLocal)}
                if useSequence {return try draft.save(backup:backups,preserveDates:preserve)}
                let plan = try PageCorrectionPlan(book:book,changes:changes)
                _ = try book.correctPages(changes,backup:backups,preserveDates:preserve)
                let updated = try BookArchive(url:book.url); return (updated,try plan.indexMap(from:book,to:updated))
            }
            DispatchQueue.main.async {
                guard let self else { return }; self.isSaving = false; self.pageTable.isEnabled = true; self.findingTable.isEnabled = true
                switch result {
                case .success(let (updated,map)): self.onApplied?(updated,map); self.closeWindow()
                case .failure(let error): self.updateMessage(); if self.showingGrid {self.syncGrid(reveal:false)}; self.selectPreview();self.message.stringValue = error.localizedDescription; self.message.textColor = .systemRed; self.scanButton.isEnabled = true
                }
            }
        }
    }
    @objc func closeWindow() { guard !isSaving else { return }; closed = true; edgeScroll.stop();thumbnailQueue.cancelAllOperations(); proof.close(); scanGeneration = UUID(); previewGeneration = UUID(); scanQueue.cancelAllOperations(); previewQueue.cancelAllOperations();folioQueue.cancelAllOperations(); NativeDialog.dismiss(window); onClosed?() }
    func windowShouldClose(_ sender: NSWindow) -> Bool { closeWindow(); return false }
}

/// Non-destructive proof sheets. Decode and locate evidence off the main thread.
final class ProofWindow: NSObject {
    // ARC owns this reusable child, including when the reader closes
    // without ever requesting a proof. Do not let AppKit release it too.
    let window:ChineseWindow = {
        let panel=ChineseWindow(contentRect:NSRect(x:0,y:0,width:880,height:570),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        panel.isReleasedWhenClosed=false
        return panel
    }()
    private let area=NSPopUpButton(),columns=NSStackView()
    private var records=[(String,CGImage)]()
    private var generation=UUID()

    func show(_ title:String,on parent:NSWindow,compare:Bool,read:@escaping () throws -> [(String,CGImage)]) {
        let token=UUID();generation=token
        window.title=title
        area.removeAllItems()
        area.addItems(withTitles:compare ? ["整页","页眉","页脚","左侧页边","右侧页边"]:["所选标题附近","上半区","下半区","左半区","右半区"])
        area.target=self;area.action=#selector(refresh);area.selectItem(at:0)
        records=[];columns.arrangedSubviews.forEach{$0.removeFromSuperview()}
        columns.distribution = .fillEqually
        columns.addArrangedSubview(NSTextField(labelWithString:"正在读取原图…"))
        let bar=NSStackView(views:[area,NSView(),NSButton(title:"关闭",target:window,action:#selector(NSWindow.performClose(_:)))])
        let root=NSStackView(views:[bar,columns]);root.orientation = .vertical;root.spacing=10;root.edgeInsets=NSEdgeInsets(top:12,left:12,bottom:12,right:12)
        window.contentView=root;window.setContentSize(NSSize(width:880,height:compare ? 570:360))
        for item in [bar,columns] {item.widthAnchor.constraint(equalTo:root.widthAnchor,constant:-24).isActive=true}
        window.minSize=NSSize(width:470,height:280)
        window.center();window.makeKeyAndOrderFront(nil)
        if window.parent==nil {parent.addChildWindow(window,ordered:.above)}
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let result=Result {try read()}
            DispatchQueue.main.async {
                guard let self,self.generation==token else {return}
                switch result {
                case .success(let values):self.records=values;self.refresh()
                case .failure(let error):
                    self.columns.arrangedSubviews.forEach{$0.removeFromSuperview()}
                    self.columns.addArrangedSubview(NSTextField(labelWithString:error.localizedDescription))
                }
            }
        }
    }
    @objc private func refresh() {
        guard !records.isEmpty else {return}
        columns.arrangedSubviews.forEach{$0.removeFromSuperview()}
        for (title,image) in records {
            let w=CGFloat(image.width),h=CGFloat(image.height)
            let fraction:CGFloat=records.count>1 ? 0.16:0.5
            var rect=CGRect(x:0,y:0,width:w,height:h)
            switch area.indexOfSelectedItem {
            case 1:rect.size.height=h*fraction
            case 2:rect.origin.y=h*(1-fraction);rect.size.height=h*fraction
            case 3:rect.size.width=w*fraction
            case 4:rect.origin.x=w*(1-fraction);rect.size.width=w*fraction
            default:break
            }
            let page=PageProofImageView();page.imageScaling = .scaleProportionallyUpOrDown
            let clip=image.cropping(to:rect.integral) ?? image
            page.image=NSImage(cgImage:clip,size:NSSize(width:clip.width,height:clip.height))
            let label=NSTextField(labelWithString:title);label.lineBreakMode = .byTruncatingTail;label.toolTip=title
            label.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            let cell=NSStackView(views:[label,page]);cell.orientation = .vertical
            columns.addArrangedSubview(cell)
            cell.heightAnchor.constraint(equalTo:columns.heightAnchor).isActive=true
            page.widthAnchor.constraint(equalTo:cell.widthAnchor).isActive=true
        }
    }
    func close() {
        generation=UUID()
        window.parent?.removeChildWindow(window)
        window.orderOut(nil)
        records.removeAll()
        columns.arrangedSubviews.forEach{$0.removeFromSuperview()}
    }
}

private final class ProofTile:NSCollectionViewItem {
    static let reuseID=NSUserInterfaceItemIdentifier("ProofTile")
    let page=PageProofImageView(),caption=NSTextField(labelWithString:""),detail=NSTextField(labelWithString:"")
    let status=NSTextField(labelWithString:"")
    var task:BlockOperation?
    override func loadView() {
        let card=NSView()
        card.wantsLayer=true;card.layer?.cornerRadius=8
        page.imageScaling = .scaleProportionallyUpOrDown
        caption.font = .systemFont(ofSize:12,weight:.medium)
        detail.font = .systemFont(ofSize:11);status.font = .systemFont(ofSize:11)
        status.textColor = .secondaryLabelColor
        for label in [caption,detail,status] {
            label.alignment = .center;label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        }
        for part in [page,caption,detail,status] {
            card.addSubview(part);part.translatesAutoresizingMaskIntoConstraints=false
            part.leadingAnchor.constraint(equalTo:card.leadingAnchor,constant:5).isActive=true
            part.trailingAnchor.constraint(equalTo:card.trailingAnchor,constant:-5).isActive=true
        }
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo:card.topAnchor,constant:7),
            status.centerYAnchor.constraint(equalTo:page.centerYAnchor),
            caption.topAnchor.constraint(equalTo:page.bottomAnchor,constant:5),
            detail.topAnchor.constraint(equalTo:caption.bottomAnchor,constant:1),
            detail.bottomAnchor.constraint(equalTo:card.bottomAnchor,constant:-5)
        ])
        view=card;highlight()
    }
    override var isSelected:Bool {didSet {if isViewLoaded {highlight()}}}
    private func highlight() {
        view.layer?.backgroundColor=(isSelected ? NSColor.controlAccentColor.withAlphaComponent(0.16):NSColor.quaternaryLabelColor.withAlphaComponent(0.055)).cgColor
        view.layer?.borderWidth=isSelected ? 2:0
        view.layer?.borderColor=NSColor.controlAccentColor.cgColor
    }
    override func prepareForReuse() {
        task?.cancel();task=nil;page.image=nil
        super.prepareForReuse()
    }
}

extension PageRepairWindow:NSCollectionViewDataSource,NSCollectionViewDelegate {
    private var showingGrid:Bool {displayMode.selectedSegment==1}
    private func configureViews(in host:NSView) {
        thumbnailQueue.maxConcurrentOperationCount=2;thumbnailQueue.qualityOfService = .utility
        thumbnails.totalCostLimit=40*1024*1024;thumbnails.countLimit=160
        listScroll.documentView=pageTable;listScroll.hasHorizontalScroller=true
        tileSize.target=self;tileSize.action=#selector(resizeTiles);tileSize.isHidden=true
        tileSize.toolTip="缩略图大小";tileSize.setAccessibilityLabel("缩略图大小")
        tileSize.widthAnchor.constraint(equalToConstant:105).isActive=true
        selectionLabel.font = .systemFont(ofSize:12);selectionLabel.textColor = .secondaryLabelColor
        selectionLabel.toolTip="拖动时，在页面区上下边缘停留可连续滚动。移回中间停止，按 Esc 取消拖动。"
        tileLayout.minimumLineSpacing=8;tileLayout.minimumInteritemSpacing=6
        tileLayout.sectionInset=NSEdgeInsets(top:9,left:9,bottom:9,right:9)
        tileLayout.itemSize=tileDimensions
        grid.collectionViewLayout=tileLayout;grid.isSelectable=true;grid.allowsMultipleSelection=true
        grid.register(ProofTile.self,forItemWithIdentifier:ProofTile.reuseID)
        grid.delegate=self;grid.dataSource=self
        grid.toolTip="方向键选页，Page Up / Page Down 按屏翻页，Home / End 到首末页，按住 Shift 连选。"
        grid.rangeSelected={ [weak self] in self?.gridSelectionChanged() }
        gridScroll.documentView=grid;gridScroll.isHidden=true
        for scroll in [listScroll,gridScroll] {
            scroll.hasVerticalScroller=true;scroll.borderType = .bezelBorder
            scroll.translatesAutoresizingMaskIntoConstraints=false;host.addSubview(scroll)
            NSLayoutConstraint.activate([
                scroll.leadingAnchor.constraint(equalTo:host.leadingAnchor),scroll.topAnchor.constraint(equalTo:host.topAnchor),
                scroll.trailingAnchor.constraint(equalTo:host.trailingAnchor),scroll.bottomAnchor.constraint(equalTo:host.bottomAnchor)
            ])
        }
        guard extended else {return}
        for view:NSView in [pageTable,grid] {
            view.registerForDraggedTypes([Self.pageType])
            view.toolTip="按住 ⌘ 点选多页，按住 ⇧ 连选。拖至上下边缘可滚动，在插入线处松开。"
        }
        for local in [true,false] {
            pageTable.setDraggingSourceOperationMask(local ? .move:[],forLocal:local)
            grid.setDraggingSourceOperationMask(local ? .move:[],forLocal:local)
        }
    }
    private var tileDimensions:NSSize {
        let w=CGFloat(tileSize.integerValue)
        return NSSize(width:w,height:round((w-12)*1.32)+48)
    }
    @objc private func resizeTiles() {
        tileLayout.itemSize=tileDimensions
        tileLayout.invalidateLayout()
        revealGridSelection()
    }
    private func revealGridSelection() {
        guard let first=pageTable.selectedRowIndexes.first,rows.indices.contains(first) else {return}
        grid.layoutSubtreeIfNeeded()
        grid.scrollToItems(at:[IndexPath(item:first,section:0)],scrollPosition:.nearestHorizontalEdge.union(.nearestVerticalEdge))
    }
    @objc func changeDisplay() {
        edgeScroll.stop()
        gridScroll.isHidden = !showingGrid;listScroll.isHidden=showingGrid;tileSize.isHidden = !showingGrid
        window.contentView?.layoutSubtreeIfNeeded()
        syncGrid(reveal:true)
        if !showingGrid,let first=pageTable.selectedRowIndexes.first {pageTable.scrollRowToVisible(first)}
        window.makeFirstResponder(showingGrid ? grid:pageTable)
    }
    private func reloadPages(selecting indexes:IndexSet) {
        syncing=true
        pageTable.reloadData()
        pageTable.selectRowIndexes(indexes,byExtendingSelection:false)
        syncing=false
        if showingGrid {syncGrid(reveal:true)}
        else if let first=indexes.first {pageTable.scrollRowToVisible(first)}
        selectPreview()
    }
    private func syncGrid(reveal:Bool) {
        syncing=true;defer {syncing=false}
        thumbnailQueue.cancelAllOperations()
        grid.reloadData()
        guard showingGrid else {return}
        grid.selectionIndexes=pageTable.selectedRowIndexes
        grid.resetAnchor()
        if reveal {revealGridSelection()}
    }
    private func gridSelectionChanged() {
        guard showingGrid,!syncing,!isSaving,pageTable.selectedRowIndexes != grid.selectionIndexes else {return}
        pageTable.selectRowIndexes(grid.selectionIndexes,byExtendingSelection:false)
    }
    func collectionView(_ collectionView:NSCollectionView,didSelectItemsAt indexPaths:Set<IndexPath>) {gridSelectionChanged()}
    func collectionView(_ collectionView:NSCollectionView,didDeselectItemsAt indexPaths:Set<IndexPath>) {gridSelectionChanged()}
    func collectionView(_ collectionView:NSCollectionView,numberOfItemsInSection section:Int)->Int {showingGrid ? rows.count:0}
    func collectionView(_ collectionView:NSCollectionView,itemForRepresentedObjectAt indexPath:IndexPath)->NSCollectionViewItem {
        let cell=grid.makeItem(withIdentifier:ProofTile.reuseID,for:indexPath) as! ProofTile
        let id=rows[indexPath.item],key=sequence.keys[id]!,insert=sequence.inserts[id]
        let unnumbered=sequence.unnumbered.contains(id)
        let target=unnumbered ? (sequence.marks[id].map{PageKey.titles[$0]} ?? "留空") : "\(PageKey.titles[key.group]) \(key.number)"
        cell.caption.stringValue="\((positions[id] ?? indexPath.item)+1) · "+target
        let source=insert.map{$0.marked ? "原书缺页":"空白页"} ?? "原第 \(id+1) 页"
        cell.detail.stringValue=source+(unnumbered ? " · 待编号":typeReview.contains(id) ? " · 待核对":"")
        cell.detail.textColor=typeReview.contains(id) ? .systemOrange:unnumbered ? .controlAccentColor:.secondaryLabelColor
        cell.view.toolTip=(id>=0 ? book.pages[id].name:source)+" → "+(unnumbered ? "待编号":key.name)
        cell.task?.cancel();cell.task=nil
        cell.page.image=thumbnails.object(forKey:NSNumber(value:id))
        cell.status.stringValue=""
        guard cell.page.image==nil,!closed,!isSaving else {return cell}
        cell.status.stringValue="读取中…"
        let op=BlockOperation();cell.task=op
        op.addExecutionBlock { [weak op,weak cell,weak self,book] in
            guard op?.isCancelled==false else {return}
            let bitmap:CGImage?=autoreleasepool {
                guard let image=try? book.pageImage(at:insert?.reference ?? id,thumbnailLimit:384) else {return nil}
                if let insert {return try? PageSequence.paper(image.width,image.height,marked:insert.marked)}
                return image
            }
            DispatchQueue.main.async {
                guard let self,!self.closed,!self.isSaving,let op,!op.isCancelled,let cell,cell.task===op else {return}
                cell.task=nil
                guard let bitmap else {cell.status.stringValue="无法预览";return}
                let image=NSImage(cgImage:bitmap,size:NSSize(width:bitmap.width,height:bitmap.height))
                if id>=0 {self.thumbnails.setObject(image,forKey:NSNumber(value:id),cost:bitmap.bytesPerRow*bitmap.height)}
                cell.page.image=image;cell.status.stringValue=""
            }
        }
        thumbnailQueue.addOperation(op)
        return cell
    }
}

extension PageRepairWindow {
    func tableView(_ tableView:NSTableView,draggingSession session:NSDraggingSession,willBeginAt screenPoint:NSPoint,forRowIndexes rowIndexes:IndexSet) {
        if tableView===pageTable,canReorder {beginEdgeScroll(pageTable)}
    }
    func tableView(_ tableView:NSTableView,draggingSession session:NSDraggingSession,endedAt screenPoint:NSPoint,operation:NSDragOperation) {
        edgeScroll.stop()
    }
    func collectionView(_ collectionView:NSCollectionView,draggingSession session:NSDraggingSession,willBeginAt screenPoint:NSPoint,forItemsAt indexPaths:Set<IndexPath>) {
        if canReorder {beginEdgeScroll(grid)}
    }
    func collectionView(_ collectionView:NSCollectionView,draggingSession session:NSDraggingSession,endedAt screenPoint:NSPoint,dragOperation:NSDragOperation) {
        edgeScroll.stop()
    }
    private func beginEdgeScroll(_ view:NSView) {
        let normal=selectionLabel.stringValue
        edgeScroll.start(view,update:{ [weak self,weak view] point in
            guard let self,let view else {return}
            guard let point,let gap=self.insertionGap(in:view,at:point) else {
                self.dropHint=nil;self.selectionLabel.stringValue=normal;return
            }
            self.dropHint=(point,gap)
            let text=gap<self.rows.count ? "插至第 \((self.positions[self.rows[gap]] ?? gap)+1) 页前":"插至结果末尾"
            if self.selectionLabel.stringValue != text {self.selectionLabel.stringValue=text}
        })
    }

    // Drag destinations supplied by AppKit can describe the old viewport
    // after scrolling under a stationary pointer. Use the same hit test
    // for feedback and mouse-up, including the spaces between tiles.
    private func insertionGap(in view:NSView,at location:NSPoint)->Int? {
        guard !rows.isEmpty else {return nil}
        let point=view.convert(location,from:nil)
        if view===pageTable {
            let row=pageTable.row(at:point)
            guard rows.indices.contains(row) else {return point.y<0 ? 0:rows.count}
            return row+(point.y>=pageTable.rect(ofRow:row).midY ? 1:0)
        }
        let band=NSRect(x:0,y:point.y-tileLayout.itemSize.height,width:grid.bounds.width,height:tileLayout.itemSize.height*2)
        let cells=tileLayout.layoutAttributesForElements(in:band).filter{$0.representedElementCategory == .item}
        guard let nearest=cells.min(by:{abs($0.frame.midY-point.y)<abs($1.frame.midY-point.y)}) else {
            return point.y<tileLayout.sectionInset.top ? 0:rows.count
        }
        let line=cells.filter{abs($0.frame.midY-nearest.frame.midY)<1}.sorted{$0.frame.midX<$1.frame.midX}
        if let next=line.first(where:{$0.frame.midX>point.x})?.indexPath {return next.item}
        return line.last?.indexPath.map{$0.item+1}
    }
    private func currentGap(_ info:NSDraggingInfo,in view:NSView,fallback:Int)->Int {
        guard info.draggingDestinationWindow===window else {return fallback}
        return insertionGap(in:view,at:info.draggingLocation) ?? fallback
    }
    // A final native scroll can arrive between the last frame and mouse-up.
    // Honor the displayed target when the pointer stayed at the same place.
    private func acceptGap(_ info:NSDraggingInfo,in view:NSView,fallback:Int)->Int {
        if let hint=dropHint,info.draggingDestinationWindow===window,
           abs(hint.location.x-info.draggingLocation.x)<1,abs(hint.location.y-info.draggingLocation.y)<1 {
            return hint.gap
        }
        return currentGap(info,in:view,fallback:fallback)
    }
    private var canReorder:Bool {!sequence.localOnly && extended && !isSaving && !closed}
    private func pageWriter(at index:Int)->NSPasteboardWriting? {
        guard canReorder,rows.indices.contains(index) else {return nil}
        let item=NSPasteboardItem()
        item.setString(String(rows[index]),forType:Self.pageType)
        return item
    }
    private func localDrag(_ info:NSDraggingInfo,from view:NSView)->Bool {
        canReorder && (info.draggingSource as? NSView) === view &&
            info.draggingPasteboard.availableType(from:[Self.pageType]) != nil
    }
    func tableView(_ tableView:NSTableView,pasteboardWriterForRow row:Int)->NSPasteboardWriting? {
        tableView===pageTable ? pageWriter(at:row):nil
    }
    func tableView(_ tableView:NSTableView,validateDrop info:NSDraggingInfo,proposedRow row:Int,proposedDropOperation operation:NSTableView.DropOperation)->NSDragOperation {
        guard tableView===pageTable,localDrag(info,from:pageTable),(0...rows.count).contains(row) else {return []}
        let gap=currentGap(info,in:pageTable,fallback:row)
        pageTable.setDropRow(gap,dropOperation:.above)
        return .move
    }
    func tableView(_ tableView:NSTableView,acceptDrop info:NSDraggingInfo,row:Int,dropOperation:NSTableView.DropOperation)->Bool {
        tableView===pageTable && localDrag(info,from:pageTable) && dropPages(info.draggingPasteboard,at:acceptGap(info,in:pageTable,fallback:row))
    }
    func collectionView(_ collectionView:NSCollectionView,pasteboardWriterForItemAt indexPath:IndexPath)->NSPasteboardWriting? {
        pageWriter(at:indexPath.item)
    }
    func collectionView(_ collectionView:NSCollectionView,validateDrop info:NSDraggingInfo,proposedIndexPath path:AutoreleasingUnsafeMutablePointer<NSIndexPath>,dropOperation operation:UnsafeMutablePointer<NSCollectionView.DropOperation>)->NSDragOperation {
        let index=path.pointee as IndexPath
        guard localDrag(info,from:grid),index.count==2,index.section==0,(0...rows.count).contains(index.item) else {return []}
        let gap=currentGap(info,in:grid,fallback:index.item)
        path.pointee=IndexPath(item:gap,section:0) as NSIndexPath
        operation.pointee = .before
        return .move
    }
    func collectionView(_ collectionView:NSCollectionView,acceptDrop info:NSDraggingInfo,indexPath:IndexPath,dropOperation:NSCollectionView.DropOperation)->Bool {
        localDrag(info,from:grid) && indexPath.section==0 && dropPages(info.draggingPasteboard,at:acceptGap(info,in:grid,fallback:indexPath.item))
    }
    // Translate the visible gap to the full draft before lifting the dragged pages.
    private func dropPages(_ pasteboard:NSPasteboard,at gap:Int)->Bool {
        edgeScroll.stop()
        guard canReorder,(0...rows.count).contains(gap),let last=rows.last,
              let items=pasteboard.pasteboardItems,!items.isEmpty else {return false}
        let ids=Set(items.compactMap{$0.string(forType:Self.pageType).flatMap(Int.init)})
        guard ids.count==items.count,ids.isSubset(of:Set(rows)) else {return false}
        let boundary=gap==rows.count ? positions[last]!+1:positions[rows[gap]]!
        var next=sequence
        do {
            try next.drop(ids,at:boundary)
            guard next.order != sequence.order else {return true}
            remember();sequence=next;focus(Array(ids));updateMessage()
            return true
        } catch {
            message.stringValue=error.localizedDescription;message.textColor = .systemRed
            return false
        }
    }
}


// NSCollectionView may extend a selection by only the clicked item.
// Match Finder's contiguous Shift-click behavior across rows of thumbnails.
final class ProofGrid:NSCollectionView {
    override func wantsPeriodicDraggingUpdates()->Bool {true}
    private var rangeAnchor:Int?
    private var movingEnd:Int?
    func resetAnchor() { rangeAnchor=selectionIndexes.first; movingEnd=rangeAnchor }
    override var acceptsFirstResponder:Bool {true}

    // Derive the actual number of columns from AppKit, including its insets
    // and scrollbar. Only inspect the first row, even for very long books.
    private func pageStride(_ flow:NSCollectionViewFlowLayout, count:Int) -> (columns:Int,screen:Int) {
        layoutSubtreeIfNeeded()
        let y=layoutAttributesForItem(at:IndexPath(item:0,section:0))?.frame.minY
        var columns=1
        while columns<count,let y,
              let frame=layoutAttributesForItem(at:IndexPath(item:columns,section:0))?.frame,
              abs(frame.minY-y)<1 { columns+=1 }
        let pitch=max(1,flow.itemSize.height+flow.minimumLineSpacing)
        return (columns,columns*max(1,Int((visibleRect.height+flow.minimumLineSpacing)/pitch)))
    }

    override func keyDown(with event:NSEvent) {
        let flags=event.modifierFlags
        guard flags.intersection([.command,.control,.option]).isEmpty,
              [49,115,116,119,121,123,124,125,126].contains(event.keyCode),
              numberOfSections>0,let flow=collectionViewLayout as? NSCollectionViewFlowLayout else {
            super.keyDown(with:event);return
        }
        let count=numberOfItems(inSection:0)
        guard count>0 else {return}
        let stride=pageStride(flow,count:count)
        let extend=flags.contains(.shift) && event.keyCode != 49
        let current=movingEnd.flatMap{selectionIndexes.contains($0) ? $0:nil} ?? selectionIndexes.first ?? 0
        let next:Int
        switch event.keyCode {
        case 115:next=0
        case 119:next=count-1
        case 116:next=current-stride.screen
        case 121:next=current+stride.screen
        case 49:next=current+(flags.contains(.shift) ? -1:1)
        case 123:next=current-1
        case 124:next=current+1
        case 125:next=current+stride.columns
        default:next=current-stride.columns
        }
        let target=max(0,min(next,count-1))
        let anchor=extend ? (rangeAnchor.flatMap{selectionIndexes.contains($0) ? $0:nil} ?? current):target
        rangeAnchor=anchor;movingEnd=target
        selectionIndexes=IndexSet(integersIn:min(anchor,target)...max(anchor,target))
        rangeSelected?()
        if let frame=layoutAttributesForItem(at:IndexPath(item:target,section:0))?.frame {
            scrollToVisible(frame)
        }
    }
    var rangeSelected:(()->Void)?
    override func mouseDown(with event:NSEvent) {
        let point=convert(event.locationInWindow,from:nil)
        if let item=indexPathForItem(at:point)?.item {
            movingEnd=item
            if event.modifierFlags.contains(.shift),let anchor=rangeAnchor ?? selectionIndexes.first,
               anchor<numberOfItems(inSection:0) {
                window?.makeFirstResponder(self)
                let range=IndexSet(integersIn:min(anchor,item)...max(anchor,item))
                selectionIndexes=event.modifierFlags.contains(.command) ? selectionIndexes.union(range):range
                rangeSelected?()
                return
            }
            rangeAnchor=item
        } else {rangeAnchor=nil;movingEnd=nil}
        super.mouseDown(with:event)
    }
}

/// A stationary pointer may stop receiving drag updates, especially under
/// the table header. Add only the distance AppKit did not already scroll.
private final class ProofEdgeScroll {
    private var timer:Timer?
    private weak var document:NSView?
    private var previousY:CGFloat=0
    private var previousTime:TimeInterval=0
    private var direction:CGFloat=0
    private var entered:TimeInterval=0
    private var feedback:((NSPoint?)->Void)?
    func start(_ view:NSView,update:@escaping (NSPoint?)->Void) {
        stop()
        feedback=update
        document=view;previousY=view.visibleRect.minY
        previousTime=ProcessInfo.processInfo.systemUptime
        let clock=Timer(timeInterval:1.0/30,repeats:true) { [weak self] _ in self?.tick() }
        timer=clock
        RunLoop.main.add(clock,forMode:.common)
    }
    func stop() {
        timer?.invalidate();timer=nil;document=nil;direction=0
        feedback?(nil);feedback=nil
    }
    deinit {timer?.invalidate()}
    private func tick() {
        guard let view=document,let window=view.window,window.isVisible,
              NSEvent.pressedMouseButtons & 1 != 0 else {timer?.invalidate();timer=nil;return}
        let now=ProcessInfo.processInfo.systemUptime,dt=min(now-previousTime,0.06)
        defer {previousTime=now;previousY=view.visibleRect.minY}
        let location=window.mouseLocationOutsideOfEventStream
        let point=view.convert(location,from:nil)
        let rect=view.visibleRect,band=min(44,rect.height/4)
        defer {feedback?(rect.contains(point) ? location:nil)}
        guard band>0,point.x>=rect.minX,point.x<=rect.maxX,
              point.y>=rect.minY-28,point.y<=rect.maxY+12 else {direction=0;return}
        let top=point.y-rect.minY,bottom=rect.maxY-point.y
        let sign:CGFloat=top<band ? -1:(bottom<band ? 1:0)
        if sign != direction {direction=sign;entered=now}
        guard sign != 0,now-entered>0.16 else {return}
        let depth=1-max(0,min(top,bottom))/band
        let distance=(110+560*depth)*dt
        let remaining=distance-max(0,(rect.minY-previousY)*sign)
        guard remaining>0 else {return}
        var origin=rect.origin
        origin.y=min(max(0,view.bounds.height-rect.height),max(0,rect.minY+sign*remaining))
        if origin.y != rect.minY {view.scroll(origin)}
    }
}
