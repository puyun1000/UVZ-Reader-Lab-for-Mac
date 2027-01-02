import AppKit
import PDFKit
import CryptoKit

struct ConversionGap: Codable {
    let first:Int, last:Int, beforeIndex:Int
    var display:String {first==last ? "\(first)" : "\(first)—\(last)"}
    var count:Int {last-first+1}
}

/// Only explicit body numbers bracket a gap. Never infer a gap from physical
/// positions, book metadata, front/back matter, or unpaginated leaves.
struct ConversionReview: Codable {
    var gaps=[ConversionGap]()
    var findings=[String]()
    var damage=[Int]()
    var blocked=false
    var scanned=false
    var signature=""
    var summary:String {
        let prefix=scanned ? "已体检":"结构预检"
        if blocked {return prefix+" · 暂停补页，请先校对"}
        if !damage.isEmpty {return prefix+" · \(damage.count) 张坏页"}
        return prefix+(gaps.isEmpty ? (findings.isEmpty ? " · 未发现异常":" · \(findings.count) 条提示"):" · \(gaps.count) 处正文断号")
    }
    var report:String {([summary]+findings).joined(separator:"\n")}
    init(_ book:BookArchive) {
        if let notice=book.contentsNotice {findings.append(notice)}
        let pending=book.chapters.filter{$0.unresolvedDAT != nil}.count
        if pending>0 {findings.append("目录有 \(pending) 条目标不能唯一定位。未确认补页的条目保留标题，不改指邻页。")}
        guard book.usesPDGNumbering else {return}
        findings += PageInspection.structural(book).map(\.text)
        var previous:Int?,total=0
        for (i,p) in book.pages.enumerated() where p.key.group==5 {
            defer {previous=i}
            guard let prior=previous else {continue}
            let n=book.pages[prior].number
            if p.number<=n {
                blocked=true;findings.append("物理第 \(i+1) 页正文重号或倒序。")
            } else if p.number>n+1 {
                let gap=ConversionGap(first:n+1,last:p.number-1,beforeIndex:i)
                gaps.append(gap)
                total+=gap.count
                if gap.count>50 || total>100 {blocked=true;findings.append("缺口过大，已停止全书补页。")}
                if i != prior+1 {
                    blocked=true;findings.append("正文 \(gap.display) 两侧夹有其他类型页面，先检查插图、跨页和拉页。")
                }
            }
        }
        if !gaps.isEmpty {
            if book.hasUnreadableContents || book.loose?.localMapReason != nil || book.loose?.stalePageMap==true {
                blocked=true;findings.append("文档受限、页码表失效或目录不全，已暂停补页。")
            }
            findings.append("正文断号："+gaps.prefix(30).map(\.display).joined(separator:"、")+"。断号也可能来自错编或分册。")
        }
    }
    static func deep(_ url:URL,cancelled:()->Bool,progress:(Int,Int)->Void) throws ->Self {
        let hash=try BatchNaming.fingerprint(url,cancelled:cancelled)
        let book=try BookArchive(url:url)
        var review=Self(book)
        let native=url.pathExtension.lowercased()=="pdf" ? PDFDocument(url:url):nil
        let mixed=book.exportNeedsPDFContext && native==nil
        var segmentReadings=[Int?](repeating:nil,count:book.pages.count)
        for i in book.pages.indices {
            if cancelled(){throw ConversionCancelled()}
            do {
                try autoreleasepool {
                    if book.exportNeedsPDFContext {
                        if let pdf=native {
                            guard pdf.page(at:i) != nil else {throw ReaderFailure("PDF 页面无法加载。")}
                        } else if book.pages[i].pdfPage != nil {
                            guard let page=try book.vectorPage(at:i) else {throw ReaderFailure("文本页无法读取。")}
                            segmentReadings[i]=PageTypeRecognition.nativeFolio(page)
                        } else {_=try book.exportImage(at:i)}
                    } else {_=try ExportImage.page(book,i,dpi:300,optimize:false)}
                }
            } catch {
                review.damage.append(i+1)
                review.findings.append("坏页或不支持的图像 · 物理第 \(i+1) 页（\(book.pages[i].name)）"+error.localizedDescription)
            }
            progress(i+1,book.pages.count)
        }
        if !review.damage.isEmpty {review.blocked=true}
        if mixed {
            // A segment start may encode the physical offset. Do not overwrite
            // it when visible page numbers disagree with the archive.
            let issues=PageInspection.discontinuities(segmentReadings)
            for issue in issues {review.findings.append(issue.text)}
            for gap in review.gaps {
                let i=gap.beforeIndex
                if let left=segmentReadings[i-1],let right=segmentReadings[i],
                   right-left != gap.count+1 {
                    review.blocked=true
                    review.findings.append("断号两侧的印刷页码与分段文件名不符，须核对原页。")
                }
            }
        }
        if !review.gaps.isEmpty || book.storesNativeInformation {
            // A second, independent check when a malformed DAT has no usable
            // title to match. A folio collision is only evidence for review.
            if !review.gaps.isEmpty && !review.blocked && !book.storesNativeInformation {
                let wanted=Set(review.gaps.flatMap{Array($0.first...$0.last)})
                let candidates=book.pages.indices.filter{[1,2,3,4,6,8,9,14,15,20].contains(book.pages[$0].key.group)}
                for i in candidates.prefix(64) {
                    if cancelled(){throw ConversionCancelled()}
                    let number:Int?=autoreleasepool {
                        guard let lines=try? PageInspection.lines(book.pageImage(at:i),marginOnly:true) else {return nil}
                        return PageInspection.printedNumber(lines)
                    }
                    if let n=number,wanted.contains(n) {
                        review.blocked=true
                        review.findings.append("物理第 \(i+1) 页边缘读到 \(n)，与正文断号重合。请核对页面类型。")
                    }
                }
                if candidates.count>64 {review.findings.append("附属页页边只抽查了前 64 张。")}
            }
            let notes:[PageFinding]
            if book.url.pathExtension.lowercased()=="pdf" {
                var numbers=[Int?]()
                notes=PageInspection.scanDocument(book,cancelled:cancelled,progress:progress){numbers=$0}
                if !cancelled() {review.checkFolios(numbers,book:book,pdf:native)}
            } else {notes=try PageInspection.scan(book,cancelled:cancelled)}
            var seen=Set(review.findings)
            for n in notes where seen.insert(n.text).inserted {review.findings.append(n.text)}
            for n in notes {
                if let change=n.suggestion,change.group==5,review.gaps.contains(where:{$0.first<=change.number && change.number<=$0.last}) {
                    review.blocked=true
                    review.findings.append("疑似错编：物理第 \(change.page) 页可能是正文第 \(change.number) 页，先到页面校对核对。")
                }
            }
        }
        if cancelled(){throw ConversionCancelled()}
        guard try BatchNaming.fingerprint(url,cancelled:cancelled)==hash else {throw ReaderFailure("体检时来源有变化，请重试。")}
        review.signature=hash;review.scanned=true
        return review
    }
    // Printed numbers provide evidence only inside a single, locally continuous run.
    mutating func checkFolios(_ digits:[Int?],book:BookArchive,pdf:PDFDocument?) {
        guard digits.count==book.pages.count,let pdf else {blocked=true;return}
        let observed=Set(digits.compactMap{$0})
        if !book.usesPDGNumbering && digits.count>=4 {
            // Both sides of the cut must be directly visible. One or two
            // unreadable leaves further away may be bridged only by measured
            // numbers with the same offset. Stop at the first contradiction.
            func supported(_ index:Int,_ number:Int,_ direction:Int)->Bool {
                for distance in 1...3 {
                    let j=index+distance*direction
                    guard digits.indices.contains(j),!book.pages[j].key.isSupplement else {return false}
                    if let other=digits[j] {return other==number+distance*direction}
                }
                return false
            }
            for i in 2..<(digits.count-1) {
                guard let left=digits[i-1],let right=digits[i],left>1,right>left+1,
                      right<1_000_000,supported(i-1,left,-1),supported(i,right,1) else {continue}
                let gap=ConversionGap(first:left+1,last:right-1,beforeIndex:i)
                guard gap.count<=50 else {blocked=true;findings.append("物理第 \(i+1) 页前读数跳变过大。");continue}
                gaps.append(gap)
                findings.append("印刷页码断号 \(gap.display) · 物理第 \(i)、\(i+1) 页之间，须核对原图。")
            }
        }
        guard !gaps.isEmpty else {return}
        if book.loose?.localMapReason != nil || book.loose?.stalePageMap==true || book.hasUnreadableContents || pdf.isEncrypted || !pdf.allowsDocumentAssembly || !pdf.allowsDocumentChanges {
            blocked=true;findings.append("文档受限或目录、页码表不完整，暂停补页。")
        }
        guard gaps.reduce(0,{$0+$1.count})<=100 else {blocked=true;findings.append("累计断号超过 100 页。");return}
        var claimed=Set<Int>()
        let counts=Dictionary(grouping:digits.compactMap{$0},by:{$0}).mapValues(\.count)
        for gap in gaps {
            let i=gap.beforeIndex
            let missing=Set(gap.first...gap.last)
            if !claimed.isDisjoint(with:missing) || !observed.isDisjoint(with:missing) {
                blocked=true;findings.append("断号 \(gap.display) 在其他页出现或跨卷重号，请先核对。")
            }
            claimed.formUnion(missing)
            for (j,num) in [(i-1,gap.first-1),(i,gap.last+1)] {
                if let seen=digits[j],seen != num || counts[seen,default:0]>1 {
                    blocked=true;findings.append("物理第 \(j+1) 页读数与编码冲突或重号，请先核对。")
                }
                if let page=pdf.page(at:j) {
                    let size=page.bounds(for:.cropBox).size
                    let wide=page.rotation%180==0 ? size.width>size.height*1.12 : size.height>size.width*1.12
                    if wide {blocked=true;findings.append("断号旁有横向宽页，先核对拉页或拼页。")}
                }
            }
        }
    }
    func plan(_ requested:Set<Int>) throws ->[Int:[Int]] {
        guard !requested.isEmpty else {return [:]}
        guard !blocked else {throw ReaderFailure("存在大缺口、错编风险或坏页，请先核对。")}
        var remaining=requested,result=[Int:[Int]]()
        for gap in gaps {
            for n in gap.first...gap.last where remaining.remove(n) != nil {
                result[gap.beforeIndex,default:[]].append(n)
            }
        }
        guard remaining.isEmpty else {throw ReaderFailure("只能补入两个正文号之间实际断号的页面。")}
        return result
    }
}

enum ConversionCheck {
    // Compare the two native trees directly, including unlinked grouping nodes.
    static func unchanged(_ before:PDFDocument,_ after:PDFDocument,remap:[Int:Int]?=nil)throws {
        func target(_ node:PDFOutline,_ document:PDFDocument)->Int? {
            let dest=node.destination ?? (node.action as? PDFActionGoTo)?.destination
            return dest?.page.map {document.index(for:$0)}
        }
        func visit(_ lhs:PDFOutline?,_ rhs:PDFOutline?,_ depth:Int)throws {
            let n=lhs?.numberOfChildren ?? 0
            guard depth<=128,n==(rhs?.numberOfChildren ?? 0) else {throw ReaderFailure("原有 PDF 目录层级或条数发生变化。")}
            for i in 0..<n {
                guard let a=lhs?.child(at:i),let b=rhs?.child(at:i),
                      a.label==b.label,target(a,before).map({remap?[$0] ?? $0})==target(b,after) else {
                    throw ReaderFailure("原有 PDF 书签无法对应，未提交输出。")
                }
                if let x=a.destination ?? (a.action as? PDFActionGoTo)?.destination {
                    guard let y=b.destination ?? (b.action as? PDFActionGoTo)?.destination,x.point==y.point,x.zoom==y.zoom else {
                        throw ReaderFailure("PDF 书签的原页位置或缩放已变化，未提交。")
                    }
                }
                try visit(a,b,depth+1)
            }
        }
        try visit(before.outlineRoot,after.outlineRoot,0)
    }

    static func outlines(_ pdf:PDFDocument,chapters:[BookChapter],map:[Int:Int]) throws {
        var row=0,depth=0
        func visit(_ parent:PDFOutline,_ level:Int)throws {
            guard level<=64 else {throw ReaderFailure("目录层级超限。")}
            for i in 0..<parent.numberOfChildren {
                guard row<chapters.count,let node=parent.child(at:i) else {throw ReaderFailure("PDF 目录条数不一致。")}
                let chapter=chapters[row]
                let dest=node.destination ?? (node.action as? PDFActionGoTo)?.destination
                let page=dest?.page.map{pdf.index(for:$0)}
                let intended=map[chapter.pageIndex]
                let expected=min(max(0,chapter.level),depth,63)
                guard node.label==chapter.title,level==expected,page==intended else {
                    throw ReaderFailure("第 \(row+1) 条目录标题、层级或跳页校验失败，未提交。")
                }
                depth=expected+1;row+=1
                if node.numberOfChildren>0 {try visit(node,level+1)}
            }
        }
        if let root=pdf.outlineRoot {try visit(root,0)}
        guard row==chapters.count else {throw ReaderFailure("目录回读不完整。")}
    }
}

extension ConversionReview {
    static func numbers(_ text:String)throws ->Set<Int> {
        var result=Set<Int>()
        let input=text.replacingOccurrences(of:"，",with:",").replacingOccurrences(of:"、",with:",").replacingOccurrences(of:"—",with:"-")
        if input.trimmingCharacters(in:.whitespaces).isEmpty {return []}
        for field in input.components(separatedBy:",") {
            let parts=field.components(separatedBy:"-").map{$0.trimmingCharacters(in:.whitespaces)}
            guard parts.count<=2,let a=Int(parts[0]),let b=Int(parts.last!),a>0,b>=a,b<1_000_000,b-a<50 else {
                throw ReaderFailure("请输入正文页号或连续范围，多段用逗号分隔。单段最多 50 页。")
            }
            result.formUnion(a...b)
            guard result.count<=100 else {throw ReaderFailure("一次最多补入 100 页。")}
        }
        return result
    }
}

/// Store only queue settings and checksums locally. A restore never starts a write.
struct ConversionHistory:Codable {
    struct Entry:Codable {
        var source:String
        var stem:String
        var manual:Bool
        var confirmed:Set<Int>
        var review:ConversionReview?
        var result:ConversionResult?
        var failure:String?
        var inputHash:String?,outputHash:String?
        func validResult(sourceURL:URL,options:ConversionOptions,hash:String) -> ConversionResult? {
            guard let result,inputHash==hash,let outputHash,
                  let target=try? ExportNaming.destination(sourceURL,stem:stem,options:options,partial:result.partial),
                  result.output==target.path,
                  (try? BatchNaming.fingerprint(target))==outputHash else {return nil}
            return result
        }
    }
    let options:ConversionOptions
    let needsFolder:Bool
    let entries:[Entry]
    static var file:URL? {
        let base=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first
        if CommandLine.arguments.contains("--conversion-ui-test") {
            return URL(fileURLWithPath:CommandLine.arguments.last!).deletingLastPathComponent().appendingPathComponent("mock-queue.json")
        }
        return base?.appendingPathComponent("UVZ Reader Lab/Conversion/queue.json")
    }
    static func read() throws ->Self {
        guard let file else {throw ReaderFailure("本机记录目录不可用。")}
        return try JSONDecoder().decode(Self.self,from:Data(contentsOf:file))
    }
    func save() throws {
        guard let file=Self.file else {throw ReaderFailure("本机记录目录不可用。")}
        let fm=FileManager.default
        if entries.isEmpty {
            if fm.fileExists(atPath:file.path) {try fm.removeItem(at:file)}
            return
        }
        try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try JSONEncoder().encode(self).write(to:file,options:.atomic)
    }
}

struct ConversionSample {
    let plain:Data,optimized:Data,detail:String
    static func run(_ book:BookArchive,index:Int,dpi:Double)throws ->Self {
        guard !book.exportNeedsPDFContext,book.pages.indices.contains(index),dpi.isFinite,(36...1200).contains(dpi) else {
            throw ReaderFailure("试压适用于图像型图书，请核对页码和 DPI。原生 PDF 和混合文字按原路径保留。")
        }
        func render(_ image:ExportImage)throws ->Data {
            let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".pdf")
            defer {try? FileManager.default.removeItem(at:url)}
            let writer=try PDFExportWriter(url)
            try writer.append(image)
            try writer.finish(metadata:[:],chapters:[],map:[:])
            return try Data(contentsOf:url)
        }
        let source=try ExportImage.page(book,index,dpi:dpi,optimize:false)
        let result=source.jpeg ? source : try ExportImage.page(book,index,dpi:dpi,optimize:true)
        let a=try render(source),b=try render(result)
        let format=ByteCountFormatter()
        func size(_ data:Data)->String {format.string(fromByteCount:Int64(data.count))}
        let note="\(source.width) × \(source.height) 像素　\(source.codec) \(size(a))　→　\(result.codec) \(size(b))　·　单页 PDF，纸张 \(Int(result.pageSize.width.rounded())) × \(Int(result.pageSize.height.rounded())) pt"
        return Self(plain:a,optimized:b,detail:note)
    }
}

final class ConversionProof:NSObject,NSWindowDelegate {
    let panel=ChineseWindow(contentRect:NSRect(x:0,y:0,width:970,height:710),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
    let number=CenteredTextField(string:"1"),samples=NSPopUpButton()
    private let left=PDFView(),right=PDFView(),status=CenteredTextField(wrappingLabelWithString:"")
    private let work=OperationQueue()
    private var token=UUID()
    let url:URL,count:Int,dpi:Double
    init(url:URL,pages:Int,dpi:Double) {
        self.url=url;count=pages;self.dpi=dpi
        super.init()
        work.maxConcurrentOperationCount=1
        panel.title="无损试压 · "+url.lastPathComponent
        panel.minSize=NSSize(width:740,height:480);panel.delegate=self;panel.isReleasedWhenClosed=false
        func button(_ title:String,_ selector:Selector)->NSButton {NSButton(title:title,target:self,action:selector)}
        number.widthAnchor.constraint(equalToConstant:64).isActive=true;number.target=self;number.action = #selector(load)
        samples.addItems(withTitles:["首页","首张正文","中间页","图版或插图","末页"])
        samples.target=self;samples.action = #selector(pick)
        let bar=NSStackView(views:[samples,CenteredTextField(labelWithString:"物理页"),number,CenteredTextField(labelWithString:"/ \(count)"),button("试压",#selector(load)),NSView(),button("整页",#selector(fit)),button("−",#selector(smaller)),button("＋",#selector(larger))])
        let headers=NSStackView(views:[CenteredTextField(labelWithString:"标准无损"),CenteredTextField(labelWithString:"择优无损")]);headers.distribution = .fillEqually
        let pair=NSStackView(views:[left,right]);pair.distribution = .fillEqually
        for v in [left,right] {v.displayMode = .singlePage;v.autoScales=true;v.setContentHuggingPriority(.defaultLow,for:.vertical)}
        let root=NSStackView(views:[bar,headers,pair,status]);root.orientation = .vertical;root.spacing=10
        panel.contentView=root;root.edgeInsets=NSEdgeInsets(top:16,left:16,bottom:16,right:16)
        for view in root.arrangedSubviews {view.widthAnchor.constraint(equalTo:root.widthAnchor,constant:-32).isActive=true}
        pair.heightAnchor.constraint(greaterThanOrEqualToConstant:240).isActive=true
    }
    var ready:Bool {left.document != nil && right.document != nil}
    @objc func fit(){for v in [left,right] {v.autoScales=true}}
    @objc func larger(){for v in [left,right] {v.zoomIn(nil)}}
    @objc func smaller(){for v in [left,right] {v.zoomOut(nil)}}
    @objc func load(){preview(nil)}
    @objc func pick(){preview(samples.indexOfSelectedItem)}
    func preview(_ choice:Int?) {
        let id=UUID(),requested=number.integerValue-1
        token=id;work.cancelAllOperations();status.stringValue="正在试压…"
        left.document=nil;right.document=nil
        work.addOperation {[weak self,url,dpi] in
            let result=Result { ()throws ->(Int,ConversionSample) in
                let book=try BookArchive(url:url)
                let index:Int?
                switch choice {
                case 0:index=0
                case 1:index=book.pages.firstIndex{$0.key.group==5}
                case 2:index=book.pages.count/2
                case 3:index=book.pages.firstIndex{[10,11,12,16,17,18,19].contains($0.key.group)}
                case 4:index=book.pages.count-1
                default:index=requested
                }
                guard let index else {throw ReaderFailure("没有对应类型的页面，请输入物理页号。")}
                return (index,try ConversionSample.run(book,index:index,dpi:dpi))
            }
            DispatchQueue.main.async {
                guard let self,self.token==id else {return}
                switch result {
                case .success(let (i,s)):
                    self.number.integerValue=i+1
                    self.left.document=PDFDocument(data:s.plain);self.right.document=PDFDocument(data:s.optimized)
                    self.fit();self.status.stringValue=s.detail
                case .failure(let e): self.status.stringValue=e.localizedDescription
                }
            }
        }
    }
    func windowWillClose(_ n:Notification){token=UUID();work.cancelAllOperations();left.document=nil;right.document=nil}
}
