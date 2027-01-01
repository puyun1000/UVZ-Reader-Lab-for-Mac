import AppKit
import PDFKit
import UniformTypeIdentifiers

struct StudioObject {
    let index:Int32
    let bounds:CGRect
    let text:String?
    let size:CGFloat
    var draftSlot:Int?
}
struct StudioEdit {
    var remove:Int32?
    var box:CGRect
    var text:String?
    var font:CGFloat=14
    var image:CGImage?
}
struct StudioPage {
    let source:URL?
    let number:Int
    let bounds:CGRect
    var angle:Int
    var visible:CGRect
    var slice:String?
    var group:Int?
    var folio:Int?
    var changes=[StudioEdit]()
    var pendingObjects:[StudioObject] {
        changes.enumerated().compactMap { i,op in
            guard op.text != nil || op.image != nil else {return nil}
            return StudioObject(index:op.remove ?? -1,bounds:op.box,text:op.text,size:op.font,draftSlot:i)
        }
    }
    mutating func revise(_ op:StudioEdit,slot:Int?)throws {
        guard let slot else {changes.append(op);return}
        guard changes.indices.contains(slot) else {throw ReaderFailure("请重新选择待改对象。")}
        var replacement=op
        replacement.remove=changes[slot].remove
        if replacement.text==nil && replacement.image==nil && replacement.remove==nil {changes.remove(at:slot)}
        else {changes[slot]=replacement}
    }
}

// Only this serial queue calls PDFium. Apply changes to the source objects
// before assembling pages, since import may renumber the original operators.
enum StudioEngine {
    private static let serial=DispatchQueue(label:"ReaderLab.PDFium")
    private static let initialized:Void=FPDF_InitLibrary()
    static func withEngine<T>(_ body:()throws->T)throws->T {
        try serial.sync { _=initialized;return try body() }
    }
    private static func process<T>(_ data:Data,_ body:(UnsafeMutableRawPointer)throws->T)throws->T {
        try serial.sync {
            _=initialized
            return try data.withUnsafeBytes { bytes in
                guard let doc=FPDF_LoadMemDocument64(bytes.baseAddress,bytes.count,nil) else {throw ReaderFailure("无法解读 PDF 对象。")}
                defer {FPDF_CloseDocument(doc)}
                return try body(doc)
            }
        }
    }
    static func objects(_ data:Data,_ index:Int)throws->[StudioObject] {
        try process(data) { doc in
            guard let page=FPDF_LoadPage(doc,Int32(index)) else {throw ReaderFailure("无法读取页面对象。")}
            defer {FPDF_ClosePage(page)}
            let layer=FPDFText_LoadPage(page)
            defer {if let layer {FPDFText_ClosePage(layer)}}
            var list=[StudioObject]()
            for i in 0..<max(0,FPDFPage_CountObjects(page)) {
                guard let obj=FPDFPage_GetObject(page,i) else {continue}
                let kind=FPDFPageObj_GetType(obj)
                var l:Float=0,b:Float=0,r:Float=0,t:Float=0,sz:Float=14
                guard (kind==1 || kind==3),FPDFPageObj_GetBounds(obj,&l,&b,&r,&t) != 0,r>l,t>b else {continue}
                var label:String?
                if kind==1 {
                    guard let layer else {continue}
                    let count=FPDFTextObj_GetText(obj,layer,nil,0)
                    guard count>2,count<2000000 else {continue}
                    var units=[UInt16](repeating:0,count:Int(count/2))
                    guard FPDFTextObj_GetText(obj,layer,&units,count)==count else {continue}
                    label=String(decoding:units.dropLast(),as:UTF16.self)
                    _=FPDFTextObj_GetFontSize(obj,&sz)
                }
                list.append(StudioObject(index:i,bounds:CGRect(x:Double(l),y:Double(b),width:Double(r-l),height:Double(t-b)),text:label,size:CGFloat(sz)))
            }
            return list
        }
    }
    static func draw(_ edits:[StudioEdit],in bounds:CGRect)throws->Data {
        var rect=bounds
        let output=NSMutableData()
        guard let consumer=CGDataConsumer(data:output),let ctx=CGContext(consumer:consumer,mediaBox:&rect,nil) else {throw ReaderFailure("无法创建图文层。")}
        ctx.beginPDFPage(nil)
        for e in edits {
            if let text=e.text {
                let label=NSAttributedString(string:text,attributes:[.font:NSFont.systemFont(ofSize:e.font),.foregroundColor:NSColor.black])
                let setter=CTFramesetterCreateWithAttributedString(label)
                let frame=CTFramesetterCreateFrame(setter,CFRange(),CGPath(rect:e.box,transform:nil),nil)
                guard CTFrameGetVisibleStringRange(frame).length==label.length else {throw ReaderFailure("文字超出区域，请扩大宽高或减小字号。")}
                ctx.saveGState();ctx.textMatrix = .identity;CTFrameDraw(frame,ctx);ctx.restoreGState()
            }
            if let image=e.image {
                let w=CGFloat(image.width),h=CGFloat(image.height),k=min(e.box.width/w,e.box.height/h)
                ctx.draw(image,in:CGRect(x:e.box.midX-w*k/2,y:e.box.midY-h*k/2,width:w*k,height:h*k))
            }
        }
        ctx.endPDFPage();ctx.closePDF()
        return output as Data
    }
    static func apply(_ pages:[StudioPage],to data:Data)throws->Data {
        let pending=pages.filter{!$0.changes.isEmpty}
        for page in pending {
            for change in page.changes where change.text != nil || change.image != nil {
                guard page.visible.insetBy(dx:-0.1,dy:-0.1).contains(change.box) else {throw ReaderFailure("图文超出页面可见范围，请调整位置。")}
            }
        }
        if pending.isEmpty {return data}
        return try process(data) { doc in
            for p in pending {
                guard let page=FPDF_LoadPage(doc,Int32(p.number)) else {throw ReaderFailure("无法打开待编辑页。")}
                defer {FPDF_ClosePage(page)}
                for i in Set(p.changes.compactMap(\.remove)).sorted(by:>) {
                    guard let obj=FPDFPage_GetObject(page,i),[1,3].contains(FPDFPageObj_GetType(obj)),FPDFPage_RemoveObject(page,obj) != 0 else {throw ReaderFailure("无法移除原对象。")}
                    FPDFPageObj_Destroy(obj)
                }
                if p.changes.contains(where:{$0.text != nil || $0.image != nil}) {
                    guard p.bounds.origin == .zero else {throw ReaderFailure("页面原点存在偏移，请先校正页面边界，再添加图文。")}
                    let layer=try draw(p.changes,in:p.bounds)
                    try layer.withUnsafeBytes { bytes in
                        guard let src=FPDF_LoadMemDocument64(bytes.baseAddress,bytes.count,nil) else {throw ReaderFailure("图文层读取失败。")}
                        defer {FPDF_CloseDocument(src)}
                        guard let x=FPDF_NewXObjectFromPage(doc,src,0) else {throw ReaderFailure("无法导入图文。")}
                        defer {FPDF_CloseXObject(x)}
                        guard let obj=FPDF_NewFormObjectFromXObject(x) else {throw ReaderFailure("无法写入图文。")}
                        if p.bounds.origin != .zero {FPDFPageObj_Transform(obj,1,0,0,1,p.bounds.minX,p.bounds.minY)}
                        FPDFPage_InsertObject(page,obj)
                    }
                }
                guard FPDFPage_GenerateContent(page) != 0 else {throw ReaderFailure("无法生成修改后的页面。")}
            }
            let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer {try? FileManager.default.removeItem(at:url)}
            guard labPDFSave(doc,url.path) != 0 else {throw ReaderFailure("PDF 写入失败。")}
            return try Data(contentsOf:url)
        }
    }
}

struct StudioBook {
    let original:URL
    private(set) var inputs=[URL:Data]()
    var pages=[StudioPage]()
    init(_ url:URL)throws {
        original=url.standardizedFileURL.resolvingSymlinksInPath()
        try insert([original],at:0)
    }
    mutating func insert(_ urls:[URL],at index:Int)throws {
        var added=[StudioPage](),files=inputs
        for u in urls {
            let url=u.standardizedFileURL.resolvingSymlinksInPath()
            guard files[url]==nil else {throw ReaderFailure("该文件已在工作台中。")}
            let data=try Data(contentsOf:url)
            guard let doc=PDFDocument(data:data),doc.pageCount>0,!doc.isEncrypted,doc.allowsDocumentAssembly,doc.allowsDocumentChanges else {throw ReaderFailure("无法编辑加密、受限或损坏的 PDF。")}
            if let catalog=doc.documentRef?.catalog {
                var value:CGPDFObjectRef?
                var form:CGPDFDictionaryRef?,fields:CGPDFArrayRef?
                if CGPDFDictionaryGetDictionary(catalog,"AcroForm",&form),let form {
                    guard CGPDFDictionaryGetArray(form,"Fields",&fields),let fields,CGPDFArrayGetCount(fields)==0,
                          !CGPDFDictionaryGetObject(form,"XFA",&value),!CGPDFDictionaryGetObject(form,"SigFlags",&value)
                    else {throw ReaderFailure("不支持修改交互表单或签名 PDF。")}
                }
                for key in ["Perms","Collection"] where CGPDFDictionaryGetObject(catalog,key,&value) {
                    throw ReaderFailure("此文件包含签名、表单或 PDF 包，工作台暂不支持编辑。")
                }
            }
            files[url]=data
            let mapKey=PDFDocumentAttribute(rawValue:LooseBook.mapKey)
            let encoded=doc.documentAttributes?[mapKey] as? String
            let map=try LooseBook.pageKeys(encoded,count:doc.pageCount,name:"") ??
                PublisherPageLabels.keys((0..<doc.pageCount).map{doc.page(at:$0)?.label ?? ""},name:"")
            for i in 0..<doc.pageCount {
                guard let p=doc.page(at:i) else {throw ReaderFailure("无法读取第 \(i+1) 页。")}
                added.append(StudioPage(source:url,number:i,bounds:p.bounds(for:.mediaBox),angle:p.rotation,visible:p.bounds(for:.cropBox),group:map?[i].group,folio:map?[i].number))
            }
        }
        inputs=files;pages.insert(contentsOf:added,at:index)
    }
    mutating func blank(after index:Int) {
        let rect=CGRect(origin:.zero,size:pages[index].visible.size)
        pages.insert(StudioPage(source:nil,number:0,bounds:rect,angle:pages[index].angle,visible:rect),at:index+1)
    }
    mutating func move(_ selection:IndexSet,to index:Int) {
        let selected=selection.map{pages[$0]}
        for i in selection.reversed(){pages.remove(at:i)}
        pages.insert(contentsOf:selected,at:index)
    }
    func output(_ selection:[StudioPage])throws->Data {
        guard !selection.isEmpty else {throw ReaderFailure("请保留至少一页。")}
        // A text/image-only edit must not rebuild the outline as generic
        // PDFDestination objects. Keep the native actions, fit modes and zoom.
        if let first=selection.first?.source,let input=inputs[first],let before=PDFDocument(data:input),
           before.pageCount==selection.count,
           selection.enumerated().allSatisfy({ i,p in
               p.slice==nil && p.source==first && p.number==i && before.page(at:i)?.rotation==p.angle
           }) {
            let data=try StudioEngine.apply(selection,to:input)
            guard let verified=PDFDocument(data:data),verified.pageCount==before.pageCount,
                  NativeDocumentMetadata.pdfValues(before)==NativeDocumentMetadata.pdfValues(verified) else {
                throw ReaderFailure("编辑后的页数或图书信息不一致，未写入文件。")
            }
            func targets(_ document:PDFDocument)throws->[String] {
                var result=[String]()
                func visit(_ node:PDFOutline,_ level:Int)throws {
                    guard level<128 else {throw ReaderFailure("目录嵌套过深。")}
                    for j in 0..<node.numberOfChildren {
                        guard let item=node.child(at:j) else {throw ReaderFailure("无法校验目录。")}
                        let target=item.destination ?? (item.action as? PDFActionGoTo)?.destination
                        let index=target?.page.map{document.index(for:$0)} ?? -1
                        result.append("\(level) \(index) \(item.label ?? "")")
                        try visit(item,level+1)
                    }
                }
                if let root=document.outlineRoot {try visit(root,0)}
                return result
            }
            guard try targets(before)==targets(verified) else {throw ReaderFailure("编辑后书签目标发生变化，未写入文件。")}
            return data
        }
        var docs=[URL:PDFDocument](),lookup=[URL:[Int:[PDFPage]]](),order=[URL]()
        let result=PDFDocument()
        var blanks=[PDFDocument]()
        var expected=[Int]()
        for p in selection {
            let page:PDFPage
            if let u=p.source {
                if docs[u]==nil {
                    guard let data=inputs[u],let doc=PDFDocument(data:try StudioEngine.apply(selection.filter{$0.source==u && $0.slice==nil},to:data)) else {throw ReaderFailure("不能打开编辑结果。")}
                    docs[u]=doc;order.append(u)
                }
                var source=docs[u]
                if p.slice != nil,!p.changes.isEmpty,let input=inputs[u] {
                    guard let edited=PDFDocument(data:try StudioEngine.apply([p],to:input)) else {throw ReaderFailure("切分页修改失败。")}
                    blanks.append(edited);source=edited
                }
                guard let copy=source?.page(at:p.number)?.copy() as? PDFPage else {throw ReaderFailure("无法提取页面。")}
                page=copy
                if p.slice != nil {page.setBounds(p.visible,for:.cropBox)}
                lookup[u,default:[:]][p.number,default:[]].append(page)
            } else {
                guard let blank=PDFDocument(data:try StudioEngine.draw(p.changes,in:p.bounds)),let copy=blank.page(at:0)?.copy() as? PDFPage else {throw ReaderFailure("空白页生成失败。")}
                blanks.append(blank);page=copy
            }
            page.rotation=p.angle;result.insert(page,at:result.pageCount)
        }
        let owner=docs[original] ?? order.first.flatMap{docs[$0]}
        let key=PDFDocumentAttribute(rawValue:LooseBook.mapKey)
        var attributes=owner?.documentAttributes ?? [:]
        let map=Self.numbering(selection)
        attributes[key]=map
        result.documentAttributes=attributes
        let root=PDFOutline()
        for u in order {
            guard let doc=docs[u],let old=doc.outlineRoot else {continue}
            func transfer(_ node:PDFOutline,to parent:PDFOutline,_ depth:Int)throws {
                guard depth<128 else {throw ReaderFailure("目录嵌套过深。")}
                for j in 0..<node.numberOfChildren {
                    guard let item=node.child(at:j) else {continue}
                    let copy=PDFOutline();copy.label=item.label
                    let dest=item.destination ?? (item.action as? PDFActionGoTo)?.destination
                    if let dest,let src=dest.page,let choices=lookup[u]?[doc.index(for:src)],let first=choices.first {
                        // Read XYZ coordinates in original PDF space, including rotated pages.
                        let dst=choices.first { $0.bounds(for:.cropBox).insetBy(dx:-0.1,dy:-0.1).contains(dest.point) } ?? first
                        let d=PDFDestination(page:dst,at:dest.point);d.zoom=dest.zoom;copy.destination=d
                        expected.append(result.index(for:dst))
                    }
                    try transfer(item,to:copy,depth+1)
                    if copy.destination != nil || copy.numberOfChildren>0 {parent.insertChild(copy,at:parent.numberOfChildren)}
                }
            }
            try transfer(old,to:root,0)
        }
        if root.numberOfChildren>0 {result.outlineRoot=root}
        guard var data=result.dataRepresentation(),var check=PDFDocument(data:data) else {throw ReaderFailure("输出文件无法回读。")}
        // PDFKit may omit non-standard Info keys during page assembly. Recover
        // managed fields without rendering pages or changing the new outline.
        if let owner,NativeDocumentMetadata.pdfValues(check) != NativeDocumentMetadata.pdfValues(owner) || map != nil {
            let temp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:false)
            defer {try? FileManager.default.removeItem(at:temp)}
            let input=temp.appendingPathComponent("input.pdf"),output=temp.appendingPathComponent("output.pdf")
            try data.write(to:input)
            try NativePDFOutline.writeInformation(attributes,from:input,to:output)
            if let map {
                let labeled=temp.appendingPathComponent("labeled.pdf")
                try NativePDFOutline.arrange(Array(selection.indices),inserts:[:],map:map,source:output,target:labeled)
                data=try Data(contentsOf:labeled)
            } else {data=try Data(contentsOf:output)}
            guard let verified=PDFDocument(data:data),NativeDocumentMetadata.pdfValues(verified)==NativeDocumentMetadata.pdfValues(owner)
            else {throw ReaderFailure("图书信息校验失败，未写入文件。")}
            check=verified
        }
        guard map == (check.documentAttributes?[key] as? String),check.pageCount==selection.count else {throw ReaderFailure("页数校验失败。")}
        for (i,p) in selection.enumerated() {
            guard let read=check.page(at:i),read.rotation==p.angle,
                  abs(read.bounds(for:.cropBox).minX-p.visible.minX)<0.1,abs(read.bounds(for:.cropBox).minY-p.visible.minY)<0.1,
                  abs(read.bounds(for:.cropBox).height-p.visible.height)<0.1,
                  abs(read.bounds(for:.cropBox).width-p.visible.width)<0.1,abs(read.bounds(for:.mediaBox).width-p.bounds.width)<0.1,abs(read.bounds(for:.mediaBox).height-p.bounds.height)<0.1 else {throw ReaderFailure("第 \(i+1) 页尺寸或方向校验失败。")}
        }
        var actual=[Int]()
        func collect(_ node:PDFOutline){
            if let page=node.destination?.page {actual.append(check.index(for:page))}
            for j in 0..<node.numberOfChildren {if let child=node.child(at:j){collect(child)}}
        }
        if let old=check.outlineRoot {collect(old)}
        guard actual==expected else {throw ReaderFailure("书签跳转校验失败。")}
        return data
    }
    func write(_ jobs:[(URL,[StudioPage])],direct:Bool=false,backup:Bool=false)throws {
        let fm=FileManager.default
        guard !direct || jobs.count==1 && jobs.first?.0==original else {throw ReaderFailure("保存位置不符。")}
        guard direct || jobs.allSatisfy({!fm.fileExists(atPath:$0.0.path)}) else {throw ReaderFailure("目标文件已存在，请更换名称或位置。")}
        var staged=[(URL,URL)](),written=[URL]()
        defer {for (temp,_) in staged {try? fm.removeItem(at:temp)}}
        do {
            for (url,selection) in jobs {
                try autoreleasepool {
                    let temp=url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).pdf")
                    let data=try output(selection)
                    try data.write(to:temp,options:.withoutOverwriting)
                    staged.append((temp,url))
                    guard try Data(contentsOf:temp)==data else {throw ReaderFailure("临时文件回读失败。")}
                }
            }
            if direct {
                guard let old=inputs[original],try Data(contentsOf:original)==old else {throw ReaderFailure("原文件已被其他程序修改，请另存为新文件。")}
                if backup {try fm.copyItem(at:original,to:BookArchive.backupURL(original))}
                _=try fm.replaceItemAt(original,withItemAt:staged[0].0)
            } else {
                for (temp,url) in staged {try fm.moveItem(at:temp,to:url);written.append(url)}
            }
        } catch {
            for file in written {try? fm.removeItem(at:file)}
            throw error
        }
    }
}

private final class StudioView:PDFView {
    var pick:((CGPoint)->Void)?
    override func mouseDown(with event:NSEvent) {
        let p=convert(event.locationInWindow,from:nil)
        if let page=page(for:p,nearest:false) {pick?(convert(p,to:page))}
        else {super.mouseDown(with:event)}
    }
}

final class PDFStudio:NSObject,NSWindowDelegate,NSTableViewDelegate,NSTableViewDataSource {
    let window=ChineseWindow(contentRect:NSRect(x:0,y:0,width:1080,height:730),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
    private var spreadReview:SpreadReview?
    private var book:StudioBook
    private var past=[StudioBook](),future=[StudioBook]()
    private let table=NSTableView(),view=StudioView(),status=NSTextField(labelWithString:"")
    private let object=NSPopUpButton(),text=ChineseTextView()
    private let numbers=(0..<5).map{_ in CenteredTextField(string:"")}
    private var objects=[StudioObject]()
    private var current=0,generation=0
    private var buttons=[NSButton]()
    private let queue=OperationQueue()
    private(set) var busy=false
    var canReplace:((URL)->Bool)?
    var didReplace:((URL)->Void)?
    var onClose:(()->Void)?
    private var dirty:Bool {!past.isEmpty}
    var canUndo:Bool {!busy && !past.isEmpty}
    var canRedo:Bool {!busy && !future.isEmpty}
    var editingText:Bool {window.firstResponder is NSTextView}
    private var selection:IndexSet {table.selectedRowIndexes.isEmpty ? IndexSet(integer:current):table.selectedRowIndexes}
    private func button(_ title:String,_ selector:Selector)->NSButton {
        let b=NSButton(title:title,target:self,action:selector);b.bezelStyle = .rounded
        buttons.append(b);return b
    }
    init(_ url:URL,page:Int)throws {
        book=try StudioBook(url)
        super.init()
        queue.maxConcurrentOperationCount=1
        window.identifier=NSUserInterfaceItemIdentifier("UVZDocumentDialog")
        window.delegate=self;window.isReleasedWhenClosed=false;window.minSize=NSSize(width:945,height:640)
        window.title="PDF 编辑与整理 · "+url.lastPathComponent
        let column=NSTableColumn(identifier:.init("pages"));column.title="页面 · 可多选";column.width=174
        table.addTableColumn(column);table.allowsMultipleSelection=true;table.allowsEmptySelection=false
        table.rowHeight=28;table.dataSource=self;table.delegate=self;table.usesAlternatingRowBackgroundColors=true
        let list=NSScrollView();list.hasVerticalScroller=true;list.documentView=table
        view.displayMode = .singlePage;view.autoScales=true;view.pick={[weak self] p in self?.choose(p)}
        object.target=self;object.action=#selector(selectObject)
        let area=NSScrollView();area.hasVerticalScroller=true;area.borderType = .bezelBorder
        text.isRichText=false;text.font = .systemFont(ofSize:14);text.isVerticallyResizable=true
        text.autoresizingMask = [.width];text.textContainer?.widthTracksTextView=true
        area.documentView=text
        func stack(_ views:[NSView],vertical:Bool=false)->NSStackView {
            let box=NSStackView(views:views);box.spacing=8
            if vertical {box.orientation = .vertical;box.alignment = .leading}
            return box
        }
        func heading(_ title:String)->NSTextField {
            let field=NSTextField(labelWithString:title);field.font = .boldSystemFont(ofSize:13);return field
        }
        func line(_ i:Int)->NSStackView {
            let names=["左","下","宽","高","字号"]
            return stack((i..<min(i+2,5)).flatMap{[NSTextField(labelWithString:names[$0]),numbers[$0]]})
        }
        for field in numbers {field.widthAnchor.constraint(equalToConstant:74).isActive=true}
        let note=NSTextField(wrappingLabelWithString:"点选原对象或草稿可再次编辑。点击空处定位新增内容。坐标以未旋转可见区域左下为基准，单位为点。")
        note.textColor = .secondaryLabelColor;note.font = .systemFont(ofSize:12)
        let inspector=stack([heading("编辑图文"),object,note,line(0),line(2),line(4),area,
           stack([button("添加文字",#selector(addText)),button("替换文字",#selector(replaceText))]),
           stack([button("添加图像…",#selector(addImage)),button("替换图像…",#selector(replaceImage))]),
           stack([button("应用位置",#selector(reposition)),button("移除所选对象",#selector(removeObject))]),NSView(),
           heading("导出页面"),stack([button("提取选页…",#selector(extract)),button("拆分文档…",#selector(split))])],vertical:true)
        let bar=stack([button("拼页切分…",#selector(spreads)),button("合并…",#selector(merge)),button("插入 PDF…",#selector(insert)),button("空白页",#selector(blank)),button("移动…",#selector(move)),button("左转",#selector(left)),button("右转",#selector(right)),button("删除选页",#selector(deletePages)),NSView(),button("撤销",#selector(undo)),button("重做",#selector(redo))])
        let body=stack([list,view,inspector]);body.alignment = .height
        status.lineBreakMode = .byTruncatingTail;status.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let bottom=stack([status,NSView(),button("保存",#selector(save)),button("另存为…",#selector(saveAs))])
        let panel=stack([bar,body,bottom],vertical:true);panel.spacing=14
        panel.translatesAutoresizingMaskIntoConstraints=false
        let root=window.contentView!;root.addSubview(panel)
        NSLayoutConstraint.activate([panel.leadingAnchor.constraint(equalTo:root.leadingAnchor,constant:15),panel.trailingAnchor.constraint(equalTo:root.trailingAnchor,constant:-15),panel.topAnchor.constraint(equalTo:root.topAnchor,constant:14),panel.bottomAnchor.constraint(equalTo:root.bottomAnchor,constant:-14),list.widthAnchor.constraint(equalToConstant:180),inspector.widthAnchor.constraint(equalToConstant:238),area.heightAnchor.constraint(equalToConstant:102)]+[bar,body,bottom].map{$0.widthAnchor.constraint(equalTo:panel.widthAnchor)}+[area,note,object].map{$0.widthAnchor.constraint(equalTo:inspector.widthAnchor)})
        window.center();reload([min(max(0,page),book.pages.count-1)])
    }
    func numberOfRows(in tableView:NSTableView)->Int {book.pages.count}
    func tableView(_ t:NSTableView,viewFor c:NSTableColumn?,row:Int)->NSView? {
        let p=book.pages[row]
        let label=NSTextField(labelWithString:"\(row+1)   "+(p.source==nil ? "空白页":"原 \(p.number+1)")+"  \(p.angle)°"+(p.changes.isEmpty ? "":"  •"))
        if let tag=p.slice {label.stringValue+=" · "+tag}
        label.toolTip=p.source?.lastPathComponent;return label
    }
    private var reloading=false
    func tableViewSelectionDidChange(_ notification:Notification) {
        guard !busy,!reloading,table.selectedRow>=0 else {return}
        current=table.selectedRow;preview()
    }
    private func reload(_ indexes:IndexSet) {
        reloading=true;current=indexes.first ?? 0;table.reloadData();table.selectRowIndexes(indexes,byExtendingSelection:false)
        table.scrollRowToVisible(current);reloading=false;window.isDocumentEdited=dirty
        preview()
    }
    private func preview(){
        generation+=1
        let ticket=generation,snapshot=book,p=book.pages[current]
        view.document=nil;objects=[];object.removeAllItems();selectObject()
        status.stringValue="第 \(current+1) / \(book.pages.count) 页 · 选中 \(selection.count) 页 · "+(p.source?.lastPathComponent ?? "空白页")
        queue.cancelAllOperations()
        queue.addOperation { [weak self] in
            let result=Result { ()throws->(PDFDocument,[StudioObject]) in
                guard let url=p.source,let data=snapshot.inputs[url] else {
                    guard let doc=PDFDocument(data:try StudioEngine.draw(p.changes,in:p.bounds)) else {throw ReaderFailure("无法预览。")}
                    doc.page(at:0)?.rotation=p.angle;return (doc,[])
                }
                let removed=Set(p.changes.compactMap(\.remove))
                let list=try StudioEngine.objects(data,p.number).filter{!removed.contains($0.index) && p.visible.intersects($0.bounds)}
                guard let doc=PDFDocument(data:try StudioEngine.apply([p],to:data)),let page=doc.page(at:p.number) else {throw ReaderFailure("无法预览。")}
                let preview=PDFDocument()
                guard let copy=page.copy() as? PDFPage else {throw ReaderFailure("页面复制失败。")}
                if p.slice != nil {copy.setBounds(p.visible,for:.cropBox)}
                copy.rotation=p.angle;preview.insert(copy,at:0);return (preview,list)
            }
            DispatchQueue.main.async {
                guard let self,self.generation==ticket,!self.busy else {return}
                do {
                    let (doc,originals)=try result.get()
                    let items=originals+p.pendingObjects
                    self.view.document=doc
                    if let page=doc.page(at:0){self.view.go(to:page)}
                    self.view.autoScales=true;self.objects=items
                    self.object.addItem(withTitle:"新增图文")
                    for x in items {
                        let tag=x.draftSlot.map{"草稿 \($0+1)"} ?? String(x.index+1)
                        self.object.addItem(withTitle:tag+" · "+String((x.text ?? "图片").prefix(18)))
                    }
                    self.selectObject()
                }catch {self.status.stringValue=error.localizedDescription}
            }
        }
    }
    private var target:StudioObject? {
        let i=object.indexOfSelectedItem-1
        return objects.indices.contains(i) ? objects[i]:nil
    }
    private func choose(_ point:CGPoint) {
        let hit=objects.indices.reversed().filter{objects[$0].bounds.insetBy(dx:-1,dy:-1).contains(point)}.min{
            let a=objects[$0].bounds,b=objects[$1].bounds;return a.width*a.height<b.width*b.height
        }
        object.selectItem(at:(hit ?? -1)+1);selectObject()
        if hit==nil {
            let bounds=book.pages[current].visible
            numbers[0].doubleValue=point.x-bounds.minX;numbers[1].doubleValue=point.y-bounds.minY
            numbers[2].doubleValue=min(numbers[2].doubleValue,bounds.maxX-point.x)
            numbers[3].doubleValue=min(numbers[3].doubleValue,bounds.maxY-point.y)
        }
    }
    @objc private func selectObject(){
        let p=book.pages[current],x=target
        let region=p.visible
        let margin=min(24,region.width/10)
        let rect=x?.bounds.intersection(region) ?? CGRect(x:region.minX+margin,y:region.midY,width:region.width-margin*2,height:min(region.height/2,60))
        let size=x?.size ?? 14
        let height=x?.text==nil || x?.draftSlot != nil ? rect.height:max(rect.height+5,size*1.5)
        let bottom=max(region.minY,min(region.maxY-height,rect.minY-(height-rect.height)/2))
        let width=min(region.maxX-rect.minX,rect.width+(x?.text==nil || x?.draftSlot != nil ? 0:6))
        for (i,n) in [rect.minX-region.minX,bottom-region.minY,width,height,size].enumerated(){numbers[i].stringValue=String(format:"%.2f",n)}
        text.string=x?.text ?? ""
        buttons.first{$0.title=="应用位置"}?.isEnabled=x?.draftSlot != nil
        for button in buttons where ["替换文字","替换图像…","移除所选对象"].contains(button.title){
            button.isEnabled=x != nil && (button.title=="移除所选对象" || (button.title=="替换文字")==(x?.text != nil))
        }
    }
    private func alert(_ message:String,_ detail:String,_ action:String)->Bool {
        let a=NSAlert();a.messageText=message;a.informativeText=detail
        a.addButton(withTitle:action);a.addButton(withTitle:"取消");return a.runModal() == .alertFirstButtonReturn
    }
    private func change(_ indexes:IndexSet?=nil,_ block:(inout StudioBook)throws->Void){
        guard !busy else {return}
        do {
            var copy=book
            try block(&copy)
            past.append(book);future=[];book=copy;reload(indexes ?? selection)
        }catch {NSAlert(error:error).runModal()}
    }
    @objc func undo(){
        guard canUndo else {return}
        if let prior=past.popLast(){future.append(book);book=prior;reload([min(current,book.pages.count-1)])}
    }
    @objc func redo(){
        guard canRedo else {return}
        if let next=future.popLast(){past.append(book);book=next;reload([min(current,book.pages.count-1)])}
    }
    private func edit(_ type:String,replace:Bool) {
        guard view.document != nil,!replace || target != nil else {return}
        if replace,book.pages[current].slice != nil,let target,!book.pages[current].visible.insetBy(dx:-0.1,dy:-0.1).contains(target.bounds) {
            status.stringValue="此对象跨过切线，请在切分前修改原页或添加局部图文。";return
        }
        let v=numbers.map{Double($0.stringValue) ?? .nan}
        let visible=book.pages[current].visible
        let box=CGRect(x:visible.minX+v[0],y:visible.minY+v[1],width:v[2],height:v[3])
        let slot=replace ? target?.draftSlot:nil
        var op=StudioEdit(remove:replace && slot==nil ? target?.index:nil,box:box)
        if type != "" {
            guard v.prefix(4).allSatisfy({$0.isFinite}),v[2]>0,v[3]>0,visible.insetBy(dx:-0.1,dy:-0.1).contains(box) else {status.stringValue="请检查位置与宽高，图文应在页面内。";return}
            if type=="文字" {
                guard !text.string.isEmpty,(1...500).contains(v[4]) else {status.stringValue="请输入文字和 1–500 点的字号。";return}
                op.text=text.string;op.font=v[4]
            } else {
                let panel=NSOpenPanel();panel.allowedContentTypes=[.png,.jpeg,.tiff,.heic]
                guard panel.runModal() == .OK,let url=panel.url else {return}
                guard let image=NSImage(contentsOf:url)?.cgImage(forProposedRect:nil,context:nil,hints:nil) else {status.stringValue="无法读取图片。";return}
                op.image=image
            }
        }
        change { value in
            let page=value.pages[current]
            _=try StudioEngine.draw([op],in:page.bounds)
            try value.pages[current].revise(op,slot:slot)
        }
    }
    @objc private func reposition(){
        guard let slot=target?.draftSlot,book.pages[current].changes.indices.contains(slot) else {return}
        let v=numbers.prefix(4).map{Double($0.stringValue) ?? .nan}
        let region=book.pages[current].visible
        let box=CGRect(x:region.minX+v[0],y:region.minY+v[1],width:v[2],height:v[3])
        guard v.allSatisfy({$0.isFinite}),v[2]>0,v[3]>0,region.insetBy(dx:-0.1,dy:-0.1).contains(box) else {
            status.stringValue="调整位置与尺寸时请勿超出可见范围。";return
        }
        change { value in
            var op=value.pages[current].changes[slot]
            op.box=box
            _=try StudioEngine.draw([op],in:value.pages[current].bounds)
            try value.pages[current].revise(op,slot:slot)
        }
    }
    @objc private func addText(){edit("文字",replace:false)}
    @objc private func replaceText(){edit("文字",replace:true)}
    @objc private func addImage(){edit("图片",replace:false)}
    @objc private func replaceImage(){edit("图片",replace:true)}
    @objc private func removeObject(){edit("",replace:true)}
    private func include(at i:Int) {
        let panel=NSOpenPanel();panel.allowedContentTypes=[.pdf];panel.allowsMultipleSelection=true
        guard panel.runModal() == .OK else {return}
        change([i]){try $0.insert(panel.urls,at:i)}
    }
    @objc private func spreads() {
        if let review=spreadReview {review.window.makeKeyAndOrderFront(nil);return}
        guard !busy else {return}
        let review=SpreadReview(book,selection:selection)
        spreadReview=review
        busy=true;buttons.forEach{$0.isEnabled=false};table.isEnabled=false
        review.finish={ [weak self] result in
            guard let self else {return}
            self.spreadReview=nil;self.busy=false
            self.buttons.forEach{$0.isEnabled=true};self.table.isEnabled=true
            if let updated=result {
                let old=self.book.pages[self.current]
                let i=updated.pages.firstIndex{$0.source==old.source && $0.number==old.number} ?? 0
                self.change(IndexSet(integer:i)){$0=updated}
                self.status.stringValue="已切分为 \(updated.pages.count) 页，可撤销。请核对后保存或另存。"
            } else {self.preview()}
        }
        review.start(on:window)
    }
    @objc private func merge(){include(at:book.pages.count)}
    @objc private func insert(){include(at:current+1)}
    @objc private func blank(){change([current+1]){$0.blank(after:current)}}
    @objc private func left(){change{b in for i in selection {b.pages[i].angle=(b.pages[i].angle+270)%360}}}
    @objc private func right(){change{b in for i in selection {b.pages[i].angle=(b.pages[i].angle+90)%360}}}
    @objc private func deletePages(){
        let indexes=selection,n=book.pages.count-indexes.count
        guard n>0 else {status.stringValue="请至少保留一页。";return}
        change([min(current,n-1)]){b in for i in indexes.reversed(){b.pages.remove(at:i)}}
    }
    private func ask(_ message:String,max:Int)->Int? {
        let a=NSAlert();a.messageText=message;a.informativeText="输入 1 至 \(max) 之间的整数。"
        let input=CenteredTextField(frame:NSRect(x:0,y:0,width:200,height:26));input.stringValue="1"
        a.accessoryView=input;a.addButton(withTitle:"继续");a.addButton(withTitle:"取消")
        a.window.initialFirstResponder=input
        guard a.runModal() == .alertFirstButtonReturn else {return nil}
        guard let value=Int(input.stringValue),(1...max).contains(value) else {status.stringValue="页数不在有效范围内。";return nil}
        return value
    }
    @objc private func move(){
        let indexes=selection
        guard let n=ask("将选页移动至新的起始页",max:book.pages.count-indexes.count+1) else {return}
        let i=n-1;change(IndexSet(integersIn:i..<i+indexes.count)){$0.move(indexes,to:i)}
    }
    private func export(_ jobs:[(URL,[StudioPage])],direct:Bool=false,switchToNew:Bool=false) {
        guard !busy,!jobs.isEmpty else {return}
        if direct && canReplace?(book.original)==false {
            status.stringValue="其他窗口正在编辑这本书，请完成后再保存。"
            return
        }
        busy=true;generation+=1;queue.cancelAllOperations()
        buttons.forEach{$0.isEnabled=false};table.isEnabled=false
        let snapshot=book,backup=AppSettings().backups
        let progress=DocumentSave.begin(window,"正在写入并核对 PDF…")
        status.stringValue="正在生成并校验 \(jobs.count) 份文档…"
        queue.addOperation { [weak self] in
            let result=Result{try snapshot.write(jobs,direct:direct,backup:backup)}
            DispatchQueue.main.async {
                guard let self else {return}
                self.window.endSheet(progress)
                self.busy=false;self.buttons.forEach{$0.isEnabled=true};self.table.isEnabled=true
                do {
                    try result.get()
                    if direct || switchToNew {
                        if direct {self.didReplace?(snapshot.original)}
                        self.book=try StudioBook(jobs[0].0)
                        self.window.title="PDF 编辑与整理 · "+self.book.original.lastPathComponent
                        self.past=[];self.future=[];self.reload([self.current])
                    }else {self.preview()}
                    self.status.stringValue=(direct || switchToNew) ? "已保存 · "+self.book.original.lastPathComponent:"已导出 \(jobs.count) 份文档，当前工作台仍编辑原稿。"
                }catch{self.preview();NSAlert(error:error).runModal()}
            }
        }
    }
    @objc func save(){
        guard !busy else {return}
        guard dirty else {status.stringValue="当前文档没有待保存的修改。";return}
        guard canReplace?(book.original) != false else {status.stringValue="请先关闭这本书的目录、校对或图书信息编辑窗口。";return}
        guard alert("保存到「\(book.original.lastPathComponent)」？","将用当前 \(book.pages.count) 页替换原文件。合并来源保持不变。复杂链接、附件和特殊书签视图可能变化。","保存") else {return}
        export([(book.original,book.pages)],direct:true)
    }
    private func destination(_ suffix:String)->URL? {
        let p=NSSavePanel();p.allowedContentTypes=[.pdf];p.directoryURL=book.original.deletingLastPathComponent()
        p.nameFieldStringValue=book.original.deletingPathExtension().lastPathComponent+suffix+".pdf"
        p.message="请指定新文件名。要更新原文件，请使用「保存」。"
        return p.runModal() == .OK ? p.url:nil
    }
    @objc func saveAs(){if let url=destination("-编辑"){export([(url,book.pages)],switchToNew:true)}}
    @objc private func extract(){if let url=destination("-选页"){export([(url,selection.map{book.pages[$0]})])}}
    @objc private func split(){
        guard let step=ask("每份文档的页数",max:book.pages.count) else {return}
        let p=NSOpenPanel();p.canChooseDirectories=true;p.canChooseFiles=false;p.canCreateDirectories=true;p.prompt="选择输出目录"
        guard p.runModal() == .OK,let folder=p.url else {return}
        let stem=book.original.deletingPathExtension().lastPathComponent
        var jobs=[(URL,[StudioPage])]()
        for i in stride(from:0,to:book.pages.count,by:step){
            let path=folder.appendingPathComponent(stem+String(format:"-%04d.pdf",jobs.count+1))
            jobs.append((path,Array(book.pages[i..<min(i+step,book.pages.count)])))
        }
        if alert("拆分为 \(jobs.count) 份文档？","输出目录为 \(folder.path)。同名文件将阻止本次拆分。","拆分"){export(jobs)}
    }
    func owns(_ url:URL)->Bool {book.original==url.standardizedFileURL.resolvingSymlinksInPath()}
    func windowShouldClose(_ sender:NSWindow)->Bool {
        !busy && (!dirty || alert("放弃原文件的未保存修改？","已导出的其他文件会保留。","放弃修改"))
    }
    func windowWillClose(_ notification:Notification){queue.cancelAllOperations();generation+=1;onClose?()}
}
