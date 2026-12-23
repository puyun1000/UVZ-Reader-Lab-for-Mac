import AppKit
import PDFKit

enum SpreadKind:String,CaseIterable {
    case keep="保留整页", pair="双页对开", covers="封底＋封面", jacket="整张书衣", spine="整张书衣（另切书脊）", front="封面与前折页", back="封底与后折页"
    var defaults:[CGFloat] {
        switch self {
        case .keep:return []
        case .spine:return [0.185,0.475,0.525,0.815]
        case .jacket:return [0.19,0.50,0.81]
        case .front:return [0.64]
        case .back:return [0.36]
        default:return [0.5]
        }
    }
    // Left to right in a conventional dust jacket viewed from outside.
    var panels:[Int] {
        switch self {
        case .keep:return []
        case .pair:return [5,5]
        case .covers:return [7,0]
        case .spine:return [9,7,13,0,8]
        case .jacket:return [9,7,0,8]
        case .front:return [0,8]
        case .back:return [9,7]
        }
    }
}
struct SpreadPlan {
    var kind:SpreadKind = .keep
    var cuts=[CGFloat]()
    var reverse=false
    var note=""
    var groups:[Int] {reverse ? Array(kind.panels.reversed()):kind.panels}
    mutating func choose(_ type:SpreadKind) {
        if type != kind {
            kind=type
            cuts=reverse ? type.defaults.reversed().map{1-$0}:type.defaults
        }
    }
    mutating func flip() {
        reverse.toggle()
        if kind != .pair {cuts=cuts.reversed().map{1-$0}}
    }
    func segments(_ p:StudioPage)throws->[StudioPage] {
        if kind == .keep {return [p]}
        guard p.source != nil,p.slice==nil,p.changes.isEmpty else {
            throw ReaderFailure("已切分页、空白页或有图文修改的页面不可再次切分，请保留整页或先保存。")
        }
        let edges=[CGFloat(0)]+cuts+[1]
        guard edges.count==groups.count+1,zip(edges,edges.dropFirst()).allSatisfy({$1-$0>=0.012}) else {
            throw ReaderFailure("切线必须从左到右排列，各分区至少占页面宽度的 1.2%。")
        }
        var children=[StudioPage]()
        for (i,group) in groups.enumerated() {
            var child=p
            let r=p.visible
            let a=edges[i],b=edges[i+1]
            switch (p.angle%360+360)%360 {
            case 0: child.visible=CGRect(x:r.minX+a*r.width,y:r.minY,width:(b-a)*r.width,height:r.height)
            case 90: child.visible=CGRect(x:r.minX,y:r.minY+a*r.height,width:r.width,height:(b-a)*r.height)
            case 180: child.visible=CGRect(x:r.minX+(1-b)*r.width,y:r.minY,width:(b-a)*r.width,height:r.height)
            case 270: child.visible=CGRect(x:r.minX,y:r.minY+(1-b)*r.height,width:r.width,height:(b-a)*r.height)
            default:throw ReaderFailure("请先将页面旋转至直角方向。")
            }
            child.group=kind == .pair ? p.group:group
            child.slice=kind == .pair ? (i==0 ? "左":"右"):PageKey.titles[group]
            children.append(child)
        }
        if kind == .pair && reverse {children.reverse()}
        return children
    }
}

extension StudioPage {
    var displayRatio:CGFloat {angle%180==0 ? visible.width/visible.height:visible.height/visible.width}
}
struct SpreadScan {
    let book:StudioBook
    private var documents=[URL:CGPDFDocument]()
    init(_ book:StudioBook){self.book=book}
    mutating func thumbnail(_ i:Int,width:Int)->CGImage? {
        let p=book.pages[i]
        guard let u=p.source,p.displayRatio.isFinite,p.displayRatio>0 else {return nil}
        if documents[u]==nil,let data=book.inputs[u],let provider=CGDataProvider(data:data as CFData) {documents[u]=CGPDFDocument(provider)}
        guard let page=documents[u]?.page(at:p.number+1) else {return nil}
        let height=Int(min(1550,max(1,CGFloat(width)/p.displayRatio)))
        let dest=CGRect(x:0,y:0,width:width,height:height)
        guard let ctx=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {return nil}
        ctx.setFillColor(gray:1,alpha:1);ctx.fill(dest)
        ctx.concatenate(page.getDrawingTransform(.cropBox,rect:dest,rotate:Int32(p.angle)-page.rotationAngle,preserveAspectRatio:false))
        ctx.interpolationQuality = .medium
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }
    // A scan shadow runs through most of the height. Reject isolated dark
    // letters and image edges. A white gutter needs blank space on both sides.
    static func gutter(_ image:CGImage)->(CGFloat,String)? {
        let w=image.width,h=image.height
        guard w>=100,h>=60,let ctx=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0),
              let data=ctx.data?.assumingMemoryBound(to:UInt8.self) else {return nil}
        ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        var means=[Double](repeating:0,count:w),ink=means
        for x in 0..<w {
            for y in 0..<h {
                let pixel=Int(data[y*w+x])
                means[x]+=Double(pixel)/Double(h)
                if pixel<205 {ink[x]+=1.0/Double(h)}
            }
        }
        let region=(w*40/100)...(w*60/100),delta=w/20
        func score(_ x:Int)->Double {
            min(means[x-delta],means[x+delta])-means[x]+ink[x]*32-Double(abs(x-w/2))*32/Double(w)
        }
        if let best=region.max(by:{score($0)<score($1)}),score(best)>24,ink[best]>0.42 {
            return ((CGFloat(best)+0.5)/CGFloat(w),"纵向书缝")
        }
        var start=region.lowerBound,best=0,location=0
        for x in region {
            if ink[x]>0.012 || means[x]<235 {start=x+1;continue}
            let n=x-start+1
            if n>best,abs((x+start)/2-w/2)<w/22 {best=n;location=(x+start)/2}
        }
        let left=ink[(w/10)..<(w*4/10)].max() ?? 0,right=ink[(w*6/10)..<(w*9/10)].max() ?? 0
        if best>=w/48 && best<w/5 && min(left,right)>0.04 {return (CGFloat(location)/CGFloat(w),"两栏间留白")}
        return nil
    }
    mutating func plans(cancelled:()->Bool={false},progress:(Int)->Void={_ in})throws->[SpreadPlan] {
        var result=[SpreadPlan]()
        for i in book.pages.indices {
            if cancelled(){throw CancellationError()}
            progress(i)
            let p=book.pages[i],ratio=p.displayRatio
            var plan=SpreadPlan()
            if p.slice != nil || p.source==nil || !p.changes.isEmpty {plan.note="已编辑"}
            else if let g=p.group,([0,7,8,9,14,15,16,17,18,19].contains(g) || PageKey.supplements.contains(g)) {plan.note="已标记，保留"}
            else if ratio>1.04 {
                let outer=i<2 || i>=book.pages.count-2
                let near=(max(0,i-3)...min(book.pages.count-1,i+3)).filter {
                    $0 != i && book.pages[$0].source==p.source && abs(book.pages[$0].displayRatio-ratio)<0.15
                }
                if ratio>1.95 {plan.note=outer ? "疑似书衣，待核对":"疑似拉页，保留"}
                else if near.isEmpty {plan.note=outer ? "疑似封面拼页":"孤立横页，保留"}
                else if i==0 || i==book.pages.count-1 {plan.note="首末页，待核对"}
                else if let image=autoreleasepool(invoking:{thumbnail(i,width:400)}) {
                    if let (x,reason)=Self.gutter(image) {
                        plan.choose(.pair);plan.cuts=[x];plan.note=reason
                    } else if near.count>=2 {
                        plan.choose(.pair);plan.note="连续横页，中线待核对"
                    } else {plan.note="横页，待核对"}
                } else {plan.note="无法预览，保留"}
            }
            result.append(plan)
        }
        return result
    }
}
extension StudioBook {
    mutating func splitSpreads(_ plans:[SpreadPlan])throws {
        guard plans.count==pages.count else {throw ReaderFailure("页序已改变，请重新检测。")}
        var front=[StudioPage](),body=[StudioPage](),back=[StudioPage]()
        for (page,plan) in zip(pages,plans) {
            let children=try plan.segments(page)
            if plan.kind == .keep || plan.kind == .pair {body+=children;continue}
            for child in children {
                if child.group==0 || child.group==8 {front.append(child)} else {back.append(child)}
            }
        }
        let groups=(front+back).compactMap(\.group)
        guard Set(groups).count==groups.count else {throw ReaderFailure("多张拼页同时指定了同一种封面或折页，请核对后再应用。")}
        // The front flap follows the front cover. The back flap precedes the back cover.
        pages=front.sorted{$0.group!<$1.group!}+body+back.sorted{$0.group!>$1.group!}
    }
}

extension StudioBook {
    static func numbering(_ pages:[StudioPage])->String? {
        guard pages.contains(where:{$0.group != nil}) else {return nil}
        var runs=[(Int,Int,Int)](),next=[Int:Int]()
        for p in pages {
            let g=p.group ?? 5
            let n=next[g] ?? p.folio ?? (g==7 ? 2:1)
            next[g]=n+1
            if let last=runs.last,last.0==g,last.1+last.2==n {runs[runs.count-1].2+=1}
            else {runs.append((g,n,1))}
        }
        return runs.map{"\($0.0),\($0.1),\($0.2)"}.joined(separator:";")
    }
}

private final class CutView:NSView {
    var image:CGImage? {didSet {needsDisplay=true}}
    var plan=SpreadPlan() {didSet {needsDisplay=true}}
    var edited:(([CGFloat])->Void)?
    private var active:Int?
    private var rect:CGRect {
        guard let image else {return .zero}
        let size=NSSize(width:image.width,height:image.height)
        return aspectFit(size,bounds.insetBy(dx:12,dy:32))
    }
    private func aspectFit(_ size:NSSize,_ box:NSRect)->NSRect {
        let factor=min(box.width/size.width,box.height/size.height)
        let w=size.width*factor,h=size.height*factor
        return CGRect(x:box.midX-w/2,y:box.midY-h/2,width:w,height:h)
    }
    override func draw(_ dirtyRect:NSRect) {
        NSColor.underPageBackgroundColor.setFill();bounds.fill()
        guard let image,let ctx=NSGraphicsContext.current?.cgContext else {return}
        let box=rect
        ctx.draw(image,in:box)
        let edges=[CGFloat(0)]+plan.cuts+[1]
        for (i,group) in plan.groups.enumerated() {
            let title=plan.kind == .pair ? ((i==0) != plan.reverse ? "先读":"后读"):PageKey.titles[group]
            let attr:[NSAttributedString.Key:Any]=[.font:NSFont.systemFont(ofSize:12,weight:.medium),.foregroundColor:NSColor.labelColor]
            let w=(title as NSString).size(withAttributes:attr).width
            (title as NSString).draw(at:CGPoint(x:box.minX+box.width*(edges[i]+edges[i+1])/2-w/2,y:box.maxY+9),withAttributes:attr)
        }
        for fraction in plan.cuts {
            let x=box.minX+fraction*box.width
            NSColor.white.setFill();NSRect(x:x-2,y:box.minY,width:4,height:box.height).fill()
            NSColor.systemBlue.setFill();NSRect(x:x-1,y:box.minY-6,width:2,height:box.height+12).fill()
            NSBezierPath(ovalIn:NSRect(x:x-6,y:box.minY-12,width:12,height:12)).fill()
        }
    }
    override func mouseDown(with event:NSEvent) {
        let x=convert(event.locationInWindow,from:nil).x,box=rect
        func distance(_ i:Int)->CGFloat {abs(box.minX+plan.cuts[i]*box.width-x)}
        if let i=plan.cuts.indices.min(by:{distance($0)<distance($1)}),distance(i)<14 {active=i}
    }
    override func mouseDragged(with event:NSEvent) {
        guard let i=active,plan.cuts.indices.contains(i),rect.width>0 else {return}
        let x=(convert(event.locationInWindow,from:nil).x-rect.minX)/rect.width
        let edges=[CGFloat(0)]+plan.cuts+[1]
        plan.cuts[i]=max(edges[i]+0.013,min(x,edges[i+2]-0.013))
        edited?(plan.cuts)
    }
    override func mouseUp(with event:NSEvent) {active=nil}
}

final class SpreadReview:NSObject,NSTableViewDataSource,NSTableViewDelegate,NSWindowDelegate {
    let window=ChineseWindow(contentRect:NSRect(x:0,y:0,width:1150,height:770),styleMask:[.titled,.resizable,.closable],backing:.buffered,defer:false)
    let table=NSTableView(),mode=NSPopUpButton()
    let reverse=NSButton(checkboxWithTitle:"从右向左阅读",target:nil,action:nil)
    private let canvas=CutView(),message=NSTextField(labelWithString:"正在检查页幅与书缝…")
    private let countLabel=NSTextField(labelWithString:"")
    private let apply=NSButton(title:"应用到草稿",target:nil,action:nil)
    private let summary=NSTextField(labelWithString:"")
    private let queue=OperationQueue()
    private var closed=false,token=0
    private let book:StudioBook,initial:IndexSet
    private(set) var plans=[SpreadPlan]()
    private var original=[SpreadPlan]()
    var finish:((StudioBook?)->Void)?
    init(_ book:StudioBook,selection:IndexSet) {
        self.book=book;self.initial=selection
        super.init()
        queue.maxConcurrentOperationCount=1
        window.title="拼页切分 · "+book.original.lastPathComponent
        window.minSize=NSSize(width:940,height:570)
        window.delegate=self;window.isReleasedWhenClosed=false
        table.allowsMultipleSelection=true;table.allowsEmptySelection=false;table.rowHeight=27
        table.usesAlternatingRowBackgroundColors=true
        for (id,title,width) in [("n","页",44),("mode","切分方式",122),("why","检测依据",130)] {
            let c=NSTableColumn(identifier:.init(id));c.width=CGFloat(width);c.title=title;table.addTableColumn(c)
        }
        table.delegate=self;table.dataSource=self
        let scroll=NSScrollView();scroll.hasVerticalScroller=true;scroll.hasHorizontalScroller=true;scroll.documentView=table
        mode.addItems(withTitles:SpreadKind.allCases.map(\.rawValue))
        mode.target=self;mode.action=#selector(setMode)
        reverse.target=self;reverse.action=#selector(flip)
        apply.target=self;apply.action=#selector(commit);apply.isEnabled=false
        let reset=NSButton(title:"恢复自动判断",target:self,action:#selector(resetRows))
        let only=NSButton(title:"仅切分原选区",target:self,action:#selector(limit))
        only.toolTip="保留工作台原选区以外的整页，选区内仍按当前方案处理。"
        let copy=NSButton(title:"切线同步到同类选页",target:self,action:#selector(sync))
        let cancel=NSButton(title:"取消",target:self,action:#selector(cancelReview));cancel.keyEquivalent="\u{1b}"
        let selectPairs=NSButton(title:"选中所有双页",target:self,action:#selector(pairs))
        let tip=NSTextField(wrappingLabelWithString:"可多选修改切分方式。拖动蓝线微调当前页。封面、前折页归到书首，书脊、后折页、封底归到书末。全幅插图请选“保留整页”。切分只改变可见范围，不永久删除框外内容。")
        tip.textColor = .secondaryLabelColor;tip.font = .systemFont(ofSize:12)
        let top=NSStackView(views:[NSTextField(labelWithString:"选页处理"),mode,reverse,reset,only,NSView(),countLabel])
        let center=NSStackView(views:[scroll,canvas]);center.alignment = .height
        let bar=NSStackView(views:[message,NSView(),selectPairs,copy])
        let foot=NSStackView(views:[summary,NSView(),cancel,apply])
        for label in [summary,message,countLabel] {label.lineBreakMode = .byTruncatingTail;label.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)}
        let root=NSStackView(views:[top,center,bar,tip,NSBox(),foot])
        (root.arrangedSubviews[4] as? NSBox)?.boxType = .separator
        root.orientation = .vertical;root.spacing=12;root.alignment = .leading
        let host=NSView();window.contentView=host;host.addSubview(root);root.translatesAutoresizingMaskIntoConstraints=false
        NSLayoutConstraint.activate([root.leadingAnchor.constraint(equalTo:host.leadingAnchor,constant:16),root.trailingAnchor.constraint(equalTo:host.trailingAnchor,constant:-16),root.topAnchor.constraint(equalTo:host.topAnchor,constant:16),root.bottomAnchor.constraint(equalTo:host.bottomAnchor,constant:-16),scroll.widthAnchor.constraint(equalToConstant:320)]+root.arrangedSubviews.map{$0.widthAnchor.constraint(equalTo:root.widthAnchor)})
        canvas.edited={ [weak self] cuts in
            guard let self,self.plans.indices.contains(self.table.selectedRow) else {return}
            self.plans[self.table.selectedRow].cuts=cuts;self.update()
        }
    }
    func start(on parent:NSWindow) {
        NativeDialog.present(window,on:parent)
        mode.isEnabled=false;reverse.isEnabled=false
        let op=BlockOperation()
        op.addExecutionBlock { [weak self,weak op,book] in
            var scanner=SpreadScan(book)
            guard let rows=try? scanner.plans(cancelled:{op?.isCancelled != false},progress:{ i in
                if i%10==0 {DispatchQueue.main.async {self?.message.stringValue="核对书缝 · \(i+1) / \(book.pages.count)"}}
            }) else {return}
            DispatchQueue.main.async {
                guard let self,!self.closed else {return}
                self.plans=rows;self.original=rows
                self.table.reloadData()
                let row=self.initial.first ?? 0
                self.table.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false)
                self.table.scrollRowToVisible(row)
                self.mode.isEnabled=true;self.reverse.isEnabled=true;self.preview()
            }
        }
        queue.addOperation(op)
    }
    func numberOfRows(in tableView:NSTableView)->Int {plans.count}
    func tableView(_ tableView:NSTableView,viewFor column:NSTableColumn?,row:Int)->NSView? {
        let p=plans[row],key=column?.identifier.rawValue
        let label=NSTextField(labelWithString:key=="n" ? String(row+1):key=="mode" ? p.kind.rawValue:p.note)
        label.toolTip=label.stringValue
        if key=="why" && p.note.contains("待核对") {label.textColor = .systemOrange}
        return label
    }
    func tableViewSelectionDidChange(_ notification:Notification) {preview()}
    private func preview(){
        let i=table.selectedRow
        guard plans.indices.contains(i) else {return}
        token+=1;let id=token
        canvas.image=nil;update()
        queue.cancelAllOperations()
        queue.addOperation { [weak self,book] in
            var scan=SpreadScan(book)
            let image=scan.thumbnail(i,width:1400)
            DispatchQueue.main.async {if let self,self.token==id,!self.closed {self.canvas.image=image}}
        }
    }
    private func update(){
        let row=table.selectedRow
        guard plans.indices.contains(row) else {return}
        let p=plans[row]
        canvas.plan=p
        reverse.title=p.kind == .pair || p.kind == .keep ? "从右向左阅读":"左右镜像"
        reverse.state=p.reverse ? .on:.off;mode.selectItem(withTitle:p.kind.rawValue)
        let pct=p.cuts.map{String(format:"%.1f%%",Double($0*100))}.joined(separator:" · ")
        message.stringValue="第 \(row+1) 页　"+(pct.isEmpty ? p.note:"切线位置　"+pct)
        let n=plans.filter{$0.kind != .keep}.count
        let count=plans.reduce(0){$0+max(1,$1.kind.panels.count)}
        countLabel.stringValue="已选 \(table.numberOfSelectedRows) 页"
        summary.stringValue="全书 \(plans.count) 页　·　切分 \(n) 张　·　输出 \(count) 页"
        apply.isEnabled=n>0
    }
    private func refresh(){
        table.reloadData(forRowIndexes:IndexSet(plans.indices),columnIndexes:IndexSet(integersIn:0..<3))
        update()
    }
    @objc func setMode(){
        guard mode.indexOfSelectedItem>=0 else {return}
        for i in table.selectedRowIndexes where plans.indices.contains(i) {
            plans[i].choose(SpreadKind.allCases[mode.indexOfSelectedItem]);plans[i].note="手动指定"
        }
        refresh()
    }
    @objc func flip(){
        for i in table.selectedRowIndexes where plans.indices.contains(i) && plans[i].reverse != (reverse.state == .on) {plans[i].flip()}
        refresh()
    }
    @objc func resetRows(){for i in table.selectedRowIndexes where original.indices.contains(i) {plans[i]=original[i]};refresh()}
    @objc private func pairs(){
        let group=IndexSet(plans.indices.filter{plans[$0].kind == .pair})
        if let first=group.first {table.selectRowIndexes(group,byExtendingSelection:false);table.scrollRowToVisible(first)}
    }
    @objc private func limit(){
        for i in plans.indices where !initial.contains(i) {plans[i].choose(.keep);plans[i].note="选区外保留"}
        refresh()
    }
    @objc private func sync(){
        guard plans.indices.contains(table.selectedRow) else {return}
        let p=plans[table.selectedRow]
        for i in table.selectedRowIndexes where plans[i].kind==p.kind {plans[i].cuts=p.cuts}
        update()
    }
    @objc func commit(){
        guard !closed,apply.isEnabled else {return}
        do {
            var result=book
            try result.splitSpreads(plans)
            close(result)
        } catch {NativeDialog.alert(NSAlert(error:error),on:window)}
    }
    private func close(_ result:StudioBook?) {
        guard !closed else {return}
        closed=true;queue.cancelAllOperations();NativeDialog.dismiss(window);finish?(result)
    }
    @objc func cancelReview(){close(nil)}
    func windowShouldClose(_ sender:NSWindow)->Bool {cancelReview();return false}
}
