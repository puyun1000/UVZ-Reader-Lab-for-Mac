import AppKit

final class PageProofImageView: NSImageView {
    override var intrinsicContentSize: NSSize { NSSize(width:NSView.noIntrinsicMetric,height:NSView.noIntrinsicMetric) }
}
final class PageRepairWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    let window = ChineseWindow(contentRect:NSRect(x:0,y:0,width:1220,height:850),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
    let pageTable = NSTableView(), findingTable = NSTableView()
    let numberField = CenteredTextField(string:"1")
    let search = NSSearchField(), physicalField = CenteredTextField(string:"1")
    let preview = PageProofImageView()
    private let proof=ProofWindow()
    let backup = NSButton(checkboxWithTitle:"保存前备份",target:nil,action:nil)
    let preserveDates = NSButton(checkboxWithTitle:"保持文件日期",target:nil,action:nil)
    private let message = CenteredTextField(wrappingLabelWithString:"")
    private let evidenceLabel = CenteredTextField(wrappingLabelWithString:"点选检查结果可查看原图和核对依据。")
    private let saveButton = NSButton(title:"应用页面修改",target:nil,action:nil)
    private let scanButton = NSButton(title:"检查缺页与错编",target:nil,action:nil)
    private let side=NSSegmentedControl(labels:["页前","页后"],trackingMode:.selectOne,target:nil,action:nil)
    let bodyStart=CenteredTextField(string:"1")
    private(set) var typeButtons=[Int:NSButton]()
    private(set) var numberingButtons=[NSButton]()
    private let destination=CenteredTextField(string:"")
    private var positions=[Int:Int]()
    private(set) var sequence:PageSequence
    private let folio=NSTextField(labelWithString:"")
    private var folios=[Int:Int]()
    private var history=[(PageSequence,[Int:PageCorrection])]()
    private var extended:Bool {book.storesNativeInformation || book.isZip && !book.pages.contains{$0.pdfPage != nil}}
    private let book: BookArchive
    private let extra: [InspectionTarget]
    private var rows: [Int] = []
    private(set) var pending: [Int:PageCorrection] = [:]
    private(set) var findings: [PageFinding]
    private(set) var isSaving = false
    private(set) var didScan = false
    private var closed = false, scanGeneration = UUID(), previewGeneration = UUID()
    private let scanQueue = OperationQueue(), previewQueue = OperationQueue()
    var onApplied: ((BookArchive,[Int:Int]) -> Void)?
    var onClosed: (() -> Void)?
    init(book: BookArchive, current: Int, extra: [InspectionTarget] = [], findings: [PageFinding]? = nil) {
        self.book = book;sequence=PageSequence(book);self.extra = extra; self.findings = findings ?? PageInspection.structural(book)
        super.init(); rows = Array(book.pages.indices);positions=Dictionary(uniqueKeysWithValues:rows.map{($0,$0)})
        window.title = "页面校对与缺页检查 — " + book.title; window.isReleasedWhenClosed = false; window.minSize = NSSize(width:1000,height:760); window.delegate = self
        scanQueue.maxConcurrentOperationCount = 1; scanQueue.qualityOfService = .utility
        previewQueue.maxConcurrentOperationCount = 1; previewQueue.qualityOfService = .userInitiated
        let intro=CenteredTextField(wrappingLabelWithString:extended
            ? "编号并排序：空白按正文，按类型排列。　按行编号：空白继承上一类型，首行空白按正文。　两种方式都处理全书，点击应用后才写入。"
            : "选择一页或多页，点击类型，填写起始页号后点“选页设号”。")
        intro.font = .systemFont(ofSize:12);intro.textColor = .secondaryLabelColor
        search.placeholderString = "按文件名或类型筛选"; search.target = self; search.action = #selector(filterRows)
        physicalField.widthAnchor.constraint(equalToConstant:60).isActive = true; physicalField.target = self; physicalField.action = #selector(goPhysical)
        let navigation = NSStackView(views:[search,folio,CenteredTextField(labelWithString:"物理页"),physicalField,button("定位",#selector(goPhysical)),button("对照页码",#selector(compareFolios))]); navigation.spacing = 8
        configure(pageTable,columns:[("file","行序 · 来源",166),("number","原类型 · 页号",102),("type","指定类型",82),("target",book.isZip || !extended ? "目标文件名":"目标类型 · 页号",170)])
        pageTable.allowsMultipleSelection = true
        let pages = NSScrollView(); pages.documentView = pageTable; pages.hasVerticalScroller = true; pages.hasHorizontalScroller = true; pages.borderType = .bezelBorder
        preview.imageScaling = .scaleProportionallyUpOrDown; preview.wantsLayer = true; preview.layer?.backgroundColor = NSColor.underPageBackgroundColor.cgColor
        let left = NSStackView(views:[navigation,pages]); left.orientation = .vertical; left.alignment = .leading; left.spacing = 8
        navigation.widthAnchor.constraint(equalTo:left.widthAnchor).isActive = true; pages.widthAnchor.constraint(equalTo:left.widthAnchor).isActive = true
        let main = NSSplitView(); main.isVertical = true; main.dividerStyle = .thin; main.addArrangedSubview(left); main.addArrangedSubview(preview)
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
        sorted.toolTip="全书按行累计后依阅读次序排列。未标记行按正文处理，第二张 cov 自动成为封底。"
        inPlace.toolTip="保留行序。只须指定每段第一页，空白行沿用上一个类型。"
        numberingButtons=[sorted,inPlace]
        let tools=NSStackView(views:[tool("上移","arrow.up",modify,4),tool("下移","arrow.down",modify,5),sorted,inPlace,
            CenteredTextField(labelWithString:"正文起号"),bodyStart,NSView(),side,
            tool("插入缺页","doc.badge.ellipsis",modify,2),tool("空白页","doc.badge.plus",modify,1),
            tool("删除","trash",modify,3)])
        tools.isHidden = !extended;tools.spacing=7
        let types=NSStackView();types.spacing=5
        for g in PageKey.readingOrder {
            let b=button(PageKey.titles[g],#selector(setType(_:)))
            b.tag=g;b.setButtonType(.pushOnPushOff)
            b.toolTip="标记为"+PageKey.titles[g]+" · "+PageSequence.key(g,g==7 ? 2:1).name
            typeButtons[g]=b;types.addArrangedSubview(b)
        }
        types.addArrangedSubview(NSView())
        let clear=button("留空",#selector(setType(_:)));clear.tag = -1;clear.toolTip="清除选中行的类型标记"
        types.addArrangedSubview(clear)
        let all=button("全部留空",#selector(setType(_:)));all.tag = -2;all.isHidden = !extended;typeButtons[-2]=all
        types.addArrangedSubview(all)
        types.addArrangedSubview(button("沿用现有",#selector(restoreTypes)))
        numberField.widthAnchor.constraint(equalToConstant:70).isActive=true
        let jump=NSStackView(views:[CenteredTextField(labelWithString:"移至第"),destination,tool("移动","arrow.up.arrow.down",modify)])
        jump.isHidden = !extended
        let edits=NSStackView(views:[CenteredTextField(labelWithString:"选页起号"),numberField,button("选页设号",#selector(queueSelection)),jump,NSView(),
            tool("撤销","arrow.uturn.backward",#selector(removeSelection)),button("重置",#selector(clearChanges))])
        edits.spacing=8
        numberField.target=self;numberField.action=#selector(queueSelection)
        destination.target=jump.arrangedSubviews.last;destination.action=#selector(NSButton.performClick(_:))
        pageTable.target=self;pageTable.doubleAction=#selector(editNumber)
        configure(findingTable,columns:[("finding","检查结果（疑似问题须核对原图）",1120)])
        let issues = NSScrollView(); issues.documentView = findingTable; issues.hasVerticalScroller = true; issues.hasHorizontalScroller = true; issues.borderType = .bezelBorder; issues.heightAnchor.constraint(equalToConstant:102).isActive = true
        scanButton.target = self; scanButton.action = #selector(startScan); scanButton.bezelStyle = .rounded
        let checking = NSStackView(views:[scanButton,button("采用所选建议",#selector(useFinding)),CenteredTextField(labelWithString:"建议只加入修改列表，确认后才写入图书。"),NSView()]); checking.spacing = 8
        backup.state = AppSettings().backups ? .on : .off; preserveDates.state = AppSettings().preserveFileDates ? .on : .off
        saveButton.target = self; saveButton.action = #selector(applyChanges); saveButton.bezelStyle = .rounded
        let close = button("关闭",#selector(closeWindow)); close.keyEquivalent = "\u{1b}"
        let footer = NSStackView(views:[backup,preserveDates,NSView(),close,saveButton]); footer.spacing = 12
        message.font = .systemFont(ofSize:11); message.textColor = .secondaryLabelColor
        evidenceLabel.font = .systemFont(ofSize:12); evidenceLabel.textColor = .secondaryLabelColor
        let root = NSStackView(views:[tools,types,intro,main,edits,checking,issues,evidenceLabel,message,footer]); root.orientation = .vertical; root.alignment = .leading; root.spacing = 8
        let host = NSView(); window.contentView = host; root.translatesAutoresizingMaskIntoConstraints = false; host.addSubview(root)
        NSLayoutConstraint.activate([root.leadingAnchor.constraint(equalTo:host.leadingAnchor,constant:16),root.trailingAnchor.constraint(equalTo:host.trailingAnchor,constant:-16),root.topAnchor.constraint(equalTo:host.topAnchor,constant:16),root.bottomAnchor.constraint(equalTo:host.bottomAnchor,constant:-16),main.heightAnchor.constraint(greaterThanOrEqualToConstant:210)])
        for view in [tools,types,intro,main,edits,checking,issues,evidenceLabel,message,footer] where !view.isHidden { view.widthAnchor.constraint(equalTo:root.widthAnchor).isActive = true }
        main.setContentHuggingPriority(.defaultLow,for:.vertical)
        window.contentView?.layoutSubtreeIfNeeded(); main.setPosition(620,ofDividerAt:0)
        pageTable.selectRowIndexes(IndexSet(integer:min(max(0,current),rows.count-1)),byExtendingSelection:false)
        updateMessage()
    }
    private func button(_ title: String,_ action: Selector) -> NSButton { let b = NSButton(title:title,target:self,action:action); b.bezelStyle = .rounded; return b }
    private func configure(_ table: NSTableView, columns: [(String,String,CGFloat)]) {
        for (id,title,width) in columns { let column = NSTableColumn(identifier:.init(id)); column.title = title; column.width = width; table.addTableColumn(column) }
        table.dataSource = self; table.delegate = self; table.rowHeight = 29; table.usesAlternatingRowBackgroundColors = true; table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
    }
    func show(on parent: NSWindow) { NativeDialog.present(window,on:parent); window.contentView?.layoutSubtreeIfNeeded(); selectPreview(); startScan() }
    func numberOfRows(in tableView: NSTableView) -> Int { tableView === pageTable ? rows.count : findings.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let field = CenteredTextField(labelWithString:""); field.lineBreakMode = .byTruncatingMiddle; field.font = .systemFont(ofSize:12)
        if tableView === findingTable { field.stringValue = findings[row].text; field.toolTip = findings[row].text; return field }
        let id=rows[row],key=sequence.keys[id]!
        let page=id>=0 ? book.pages[id]:nil
        switch tableColumn?.identifier.rawValue {
        case "type":
            field.stringValue=sequence.marks[id].map{PageKey.titles[$0]} ?? ""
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
            let name=page.map{book.storesNativeInformation ? "原第 \(id+1) 页":$0.name} ?? (sequence.inserts[id]?.marked==true ? "本页缺":"空白页")
            field.stringValue="\(filtering ? (positions[id] ?? row)+1:row+1)  ·  "+name
        }
        field.toolTip=field.stringValue;return field
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        if notification.object as? NSTableView === pageTable { selectPreview() }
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
        pageTable.reloadData()
        let selection=IndexSet(ids.compactMap{positions[$0]})
        pageTable.selectRowIndexes(selection,byExtendingSelection:false)
        if let row=selection.first {pageTable.scrollRowToVisible(row)}
        selectPreview()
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
        pageTable.reloadData()
        if !rows.isEmpty {pageTable.selectRowIndexes(IndexSet(integer:0),byExtendingSelection:false)}
        selectPreview()
    }
    private func selectPreview() {
        let generation=UUID();previewGeneration=generation;previewQueue.cancelAllOperations();preview.image=nil
        guard let id=selected.first,let key=sequence.keys[id] else {refreshTypes();return}
        physicalField.integerValue=(positions[id] ?? id)+1
        refreshTypes();numberField.integerValue=key.number
        let snapshot=sequence,needsReading=id>=0 && folios[id]==nil
        folio.stringValue=id<0 ? "新增页":(folios[id].map{"印刷页 \($0)"} ?? "核对中…")
        folio.toolTip="按页面图像识别的印刷页码。页序和类型调整只改变逻辑编号。"
        previewQueue.addOperation { [weak self,book] in
            let image=try? snapshot.inserts[id].map{try snapshot.blank($0)} ?? book.pageImage(at:id)
            DispatchQueue.main.async {
                guard let self,!self.closed,self.previewGeneration==generation else {return}
                self.preview.image=image.map{NSImage(cgImage:$0,size:NSSize(width:$0.width,height:$0.height))}
            }
            guard needsReading,let image else {return}
            let number=try? PageInspection.printedImage(image)
            DispatchQueue.main.async {
                guard let self,!self.closed,self.previewGeneration==generation else {return}
                self.folios[id]=number
                self.folio.stringValue=number.map{"印刷页 \($0)"} ?? "印刷页未识别"
            }
        }
    }
    private func remember(){
        history.append((sequence,pending))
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
        refreshTypes();updateMessage()
    }
    @objc func renumber(_ sender:NSButton) {
        guard extended,!isSaving else {return}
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
        focus(ids);updateMessage()
    }
    @objc func removeSelection(){
        guard !isSaving,let last=history.popLast() else {return}
        let old=selected.first ?? 0
        sequence=last.0;pending=last.1
        focus([sequence.keys[old]==nil ? sequence.order[0]:old]);updateMessage()
    }
    @objc func clearChanges(){
        guard !isSaving else {return}
        bodyStart.integerValue=1;sequence=PageSequence(book);pending.removeAll();history.removeAll()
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
                    picker.addItems(withTitles:["下一页，原位补缺时改指提示页","上一页","指定当前预览中的物理页","原位换成同尺寸的“本页缺”"])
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
        for b in numberingButtons {b.isEnabled=extended && !isSaving}
        saveButton.isEnabled=changed && !isSaving
        message.textColor = .secondaryLabelColor
        if sequence.needsNumbering {
            saveButton.isEnabled=false
            message.stringValue=extended ? "已标记 \(sequence.marks.count) 页 · 全书 \(sequence.order.count) 页。请选择编号方式，或用“选页设号”单独修改选中页。":"标记后请点击“选页设号”。"
            return
        }
        guard changed else {message.stringValue="共 \(sequence.order.count) 页 · 当前页序及页号与原书一致。双击行可指定选页起号。";return}
        do {
            if extended {try sequence.validate()}
            else {_=try PageCorrectionPlan(book:book,changes:Array(pending.values))}
            message.stringValue="调整后共 \(sequence.order.count) 页 · 新增 \(sequence.inserts.count) 页 · 删除 \(sequence.removed.count) 页。目录及阅读位置跟随原图。"
        } catch {message.stringValue=error.localizedDescription;message.textColor = .systemRed;saveButton.isEnabled=false}
    }
    @objc func startScan() {
        guard !isSaving else {return}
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
    @objc func applyChanges() {
        guard !isSaving,saveButton.isEnabled else {return}
        let draft=sequence,useSequence=extended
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
                    return "原第 \(book.chapters[i].pageIndex+1) 页 → 第 \(j+1) 页"+(draft.inserts[draft.order[j]]?.marked==true ? "（本页缺）":"")+"　"+chapters[i].title
                }.joined(separator:"\n")
                scroll.documentView=view;scroll.hasVerticalScroller=true;alert.accessoryView=scroll
            }
            alert.addButton(withTitle:"取消");alert.addButton(withTitle:"应用修改")
            guard alert.runModal() == .alertSecondButtonReturn else {return}
        }
        let changes = Array(pending.values)
        do { if useSequence {try draft.validate()} else {_ = try PageCorrectionPlan(book:book,changes:changes)} } catch { message.stringValue = error.localizedDescription; return }
        isSaving = true; scanButton.title="检查缺页与错编";saveButton.isEnabled = false; pageTable.isEnabled = false; findingTable.isEnabled = false; scanQueue.cancelAllOperations(); scanGeneration = UUID()
        message.stringValue = "正在校验图书并应用页面修改…"
        let backups = backup.state == .on, preserve = preserveDates.state == .on
        DispatchQueue.global(qos:.userInitiated).async { [weak self,book] in
            let result = Result { () throws -> (BookArchive,[Int:Int]) in
                if useSequence {return try draft.save(backup:backups,preserveDates:preserve)}
                let plan = try PageCorrectionPlan(book:book,changes:changes)
                _ = try book.correctPages(changes,backup:backups,preserveDates:preserve)
                let updated = try BookArchive(url:book.url); return (updated,try plan.indexMap(from:book,to:updated))
            }
            DispatchQueue.main.async {
                guard let self else { return }; self.isSaving = false; self.pageTable.isEnabled = true; self.findingTable.isEnabled = true
                switch result {
                case .success(let (updated,map)): self.onApplied?(updated,map); self.closeWindow()
                case .failure(let error): self.message.stringValue = error.localizedDescription; self.message.textColor = .systemRed; self.saveButton.isEnabled = true; self.scanButton.isEnabled = true
                }
            }
        }
    }
    @objc func closeWindow() { guard !isSaving else { return }; closed = true; proof.close(); scanGeneration = UUID(); previewGeneration = UUID(); scanQueue.cancelAllOperations(); previewQueue.cancelAllOperations(); NativeDialog.dismiss(window); onClosed?() }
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
