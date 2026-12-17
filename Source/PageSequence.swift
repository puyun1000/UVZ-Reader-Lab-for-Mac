import AppKit
import PDFKit
import CryptoKit
import UniformTypeIdentifiers

/// Nonnegative identities always refer to the opened snapshot. Negative ones
/// refer to inserts and never participate in the original bookmark lookup.
struct PageSequence {
    struct Insert { let reference:Int; let marked:Bool }
    let book:BookArchive
    var order:[Int]
    var keys:[Int:PageKey]
    var inserts=[Int:Insert]()
    private var nextID = -1
    init(_ book:BookArchive) {
        self.book=book; order=Array(book.pages.indices)
        keys=Dictionary(uniqueKeysWithValues:book.pages.enumerated().map{($0.offset,$0.element.key)})
    }
    var removed:Set<Int> {Set(book.pages.indices).subtracting(order)}
    var changed:Bool {
        !order.elementsEqual(book.pages.indices) || order.contains { keys[$0]?.group != book.pages[$0].key.group || keys[$0]?.number != book.pages[$0].number }
    }
    var map:[Int:Int] {
        var result=[Int:Int]()
        for (i,old) in order.enumerated() where old>=0 {result[old]=i}
        var following:Int?
        for i in book.pages.indices.reversed() {
            if let pos=result[i] {following=pos}
            else if let following {result[i]=following}
        }
        var previous=0
        for i in book.pages.indices {
            if let pos=result[i] {previous=pos} else {result[i]=previous}
        }
        return result
    }
    var encoded:String {
        var runs=[String](),offset=0
        while offset<order.count {
            let k=keys[order[offset]]!
            var end=offset+1
            while end<order.count,let next=keys[order[end]],next.group==k.group,next.number==k.number+end-offset {end+=1}
            runs.append("\(k.group),\(k.number),\(end-offset)");offset=end
        }
        return runs.joined(separator:";")
    }
    static func key(_ group:Int,_ number:Int)->PageKey {
        let prefix=PageAddressing.prefixes.indices.contains(group) ? PageAddressing.prefixes[group]:"other"
        let name=prefix+String(format:"%0*d",[4,5].contains(group) ? 6:3,number)+".pdg"
        return PageKey(group:group,number:number,name:name)
    }
    mutating func recode(_ ids:[Int],group:Int,number:Int) {
        for (i,id) in ids.enumerated() {keys[id]=Self.key(group,number+i)}
        order.sort {keys[$0]! < keys[$1]!}
    }
    mutating func move(_ selected:Set<Int>,to destination:Int) throws {
        let picked=order.filter(selected.contains)
        guard !picked.isEmpty,destination>=0,destination<=order.count-picked.count else {throw ReaderFailure("请输入移动后首张所在的有效物理页。")}
        let layout=order.map {keys[$0]!}
        order.removeAll(where:selected.contains)
        order.insert(contentsOf:picked,at:destination)
        for (id,k) in zip(order,layout) {keys[id]=k}
    }
    @discardableResult mutating func insert(by id:Int,before:Bool,marked:Bool) throws ->Int {
        guard let position=order.firstIndex(of:id),let k=keys[id],order.count<100000 else {throw ReaderFailure("请选择相邻页面。")}
        let at=position+(before ? 0:1)
        let ref=inserts[id]?.reference ?? id
        let left=at>0 ? keys[order[at-1]]:nil
        let right=at<order.count ? keys[order[at]]:nil
        let group:Int
        if k.group==0 && !before && right?.group != 0 {group=right?.group ?? 5}
        else if k.group==7 && before && left?.group != 7 {group=left?.group ?? 5}
        else {group=k.group}
        let n:Int
        if group==0 && before && k.number==1 {n=0}
        else if let left,left.group==group {n=left.number+1}
        else if let right,right.group==group,right.number>1 {n=right.number-1}
        else {n=1}
        var target=n
        for item in order.dropFirst(at) {
            guard let prior=keys[item],prior.group==group,prior.number==target else {break}
            keys[item]=Self.key(group,target+1);target+=1
        }
        let newID=nextID;nextID-=1
        keys[newID]=Self.key(group,n)
        inserts[newID]=Insert(reference:ref,marked:marked)
        order.insert(newID,at:at)
        return newID
    }
    mutating func delete(_ selected:Set<Int>) throws {
        guard !selected.isEmpty,order.contains(where:{!selected.contains($0)}) else {throw ReaderFailure("图书至少要保留一页。")}
        var shifts=[Int:Int]()
        for id in order {
            let key=keys[id]!
            if selected.contains(id) {
                shifts[key.group,default:0]+=1;inserts[id]=nil;keys[id]=nil
            } else if let delta=shifts[key.group] {keys[id]=Self.key(key.group,key.number-delta)}
        }
        order.removeAll(where:selected.contains)
    }
    func validate() throws {
        guard book.canCorrectPages,book.isZip || book.storesNativeInformation,!order.isEmpty,order.count<=100000,Set(order).count==order.count else {throw ReaderFailure("页面顺序无效。")}
        guard !book.hasUnreadableContents else {throw ReaderFailure("原目录无法完整读取，未修改图书。")}
        if book.isZip,book.pages.contains(where:{$0.pdfPage != nil}) {throw ReaderFailure("多页文本 PDG 请先转为 PDF 再调整页序。")}
        var seen=Set<Int>(),last:PageKey?
        for id in order {
            guard (book.pages.indices.contains(id) || inserts[id] != nil),let k=keys[id],(0...7).contains(k.group),(0...999999).contains(k.number),(!book.isZip || pageKey(k.name).group==k.group) else {throw ReaderFailure("请核对页面类型及页号。压缩包的封面只支持 0、1，其他封面可改为封底。")}
            guard seen.insert(k.group*1000000+k.number).inserted else {throw ReaderFailure("\(PageAddressing.titles[k.group])第 \(k.number) 页重复，请调整冲突页或用移动功能交换位置。")}
            if let last,k<last {throw ReaderFailure("页序与页码不一致，请重新编号。")}
            last=k
        }
    }
    func chapters()->[BookChapter] {
        let positions=map,deleted=removed
        return book.chapters.map { item in
            BookChapter(title:item.title,pageIndex:positions[item.pageIndex] ?? item.pageIndex,level:item.level,path:item.path,unresolvedDAT:item.unresolvedDAT,pdfOutlineIndex:deleted.contains(item.pageIndex) ? nil:item.pdfOutlineIndex)
        }
    }
    func blank(_ insert:Insert) throws -> CGImage {
        let image=try book.pageImage(at:insert.reference)
        return try Self.paper(image.width,image.height,marked:insert.marked)
    }
    static func paper(_ w:Int,_ h:Int,marked:Bool) throws -> CGImage {
        guard w>0,h>0,w<=45_000_000/h,let c=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else {throw ReaderFailure("相邻页尺寸超出插页限制。")}
        let rect=CGRect(x:0,y:0,width:w,height:h)
        c.setFillColor(CGColor(gray:1,alpha:1));c.fill(rect)
        if marked {
            let font=CTFontCreateWithName("PingFangSC-Regular" as CFString,CGFloat(min(w,h))/12,nil)
            let line=CTLineCreateWithAttributedString(NSAttributedString(string:"本页缺",attributes:[.font:font]))
            let box=CTLineGetBoundsWithOptions(line,.useGlyphPathBounds)
            c.setFillColor(CGColor(gray:0,alpha:1));c.textPosition=CGPoint(x:rect.midX-box.midX,y:rect.midY-box.midY)
            CTLineDraw(line,c)
        }
        guard let result=c.makeImage() else {throw ReaderFailure("无法创建空白页。")}
        return result
    }
    private func writeZip(_ target:URL) throws {
        let prefix=book.archiveFolder.isEmpty ? "":book.archiveFolder+"/"
        var renames=[String:String](),extra=[String:Data](),replace=[String:Data]()
        let omit=Set(removed.map{prefix+book.pages[$0].name})
        for id in order {
            let k=keys[id]!,dest=prefix+k.name
            if let item=inserts[id] {
                let image=try blank(item),bytes=NSMutableData()
                guard let output=CGImageDestinationCreateWithData(bytes,UTType.png.identifier as CFString,1,nil) else {throw ReaderFailure("无法创建插页。")}
                CGImageDestinationAddImage(output,image,nil)
                guard CGImageDestinationFinalize(output) else {throw ReaderFailure("无法编码插页。")}
                extra[dest]=bytes as Data
            } else {
                let p=book.pages[id]
                if k.group != p.key.group || k.number != p.number {renames[prefix+p.name]=dest}
            }
        }
        let names=book.entries.filter{!omit.contains($0.name)}.map{renames[$0.name] ?? $0.name}+Array(extra.keys)
        guard Set(names.map{$0.lowercased()}).count==names.count else {throw ReaderFailure("修改后的页面与已有成员重名。")}
        if let data=try book.contentsData(),let name=names.first(where:{$0.lowercased()==(prefix+"bookcontents.dat").lowercased()}) {
            let positions=map
            var lookup=[String:PageKey]()
            for (i,p) in book.pages.enumerated() {
                let address="\(p.key.group+1):\(p.number)"
                if lookup[address]==nil {lookup[address]=keys[order[positions[i]!]]}
            }
            let raw=try BookArchive.contentsText(data)
            let mapped=raw.components(separatedBy:"\n").map { line -> String in
                var fields=line.components(separatedBy:"|")
                guard fields.count>=5,let n=Int(fields[2].trimmingCharacters(in:.whitespaces)),let g=Int(fields[4].trimmingCharacters(in:.whitespacesAndNewlines)),let key=lookup["\(g):\(n)"] else {return line}
                fields[2]=String(key.number);fields[4]=String(key.group+1)
                return fields.joined(separator:"|")
            }.joined(separator:"\n")
            if raw != mapped {replace[name]=Data(mapped.utf8)}
        }
        FileManager.default.createFile(atPath:target.path,contents:nil)
        let stream=try FileHandle(forWritingTo:target);defer{try? stream.close()}
        _=try book.rewrittenArchive(replacements:replace,removed:omit,inserted:extra,renames:renames,stream:stream)
    }
    private func pdfMark(_ size:CGSize) throws ->String {
        let em=min(size.width,size.height)/12
        let font=CTFontCreateWithName("PingFangSC-Regular" as CFString,em,nil)
        var text=Array("本页缺".utf16),glyphs=[CGGlyph](repeating:0,count:3)
        guard CTFontGetGlyphsForCharacters(font,&text,&glyphs,3) else {throw ReaderFailure("未找到缺页提示字体。")}
        var output="0 g\n"
        for (index,glyph) in glyphs.enumerated() {
            var transform=CGAffineTransform(translationX:size.width/2+CGFloat(Double(index)-1.5)*em,y:size.height/2-em*0.36)
            guard let path=CTFontCreatePathForGlyph(font,glyph,&transform) else {throw ReaderFailure("无法绘制缺页提示。")}
            func point(_ p:CGPoint)->String {String(format:"%.3f %.3f",Double(p.x),Double(p.y))}
            var current=CGPoint.zero
            path.applyWithBlock { item in
                let p=item.pointee.points
                switch item.pointee.type {
                case .moveToPoint:output+=point(p[0])+" m\n";current=p[0]
                case .addLineToPoint:output+=point(p[0])+" l\n";current=p[0]
                case .addCurveToPoint:output+=point(p[0])+" "+point(p[1])+" "+point(p[2])+" c\n";current=p[2]
                case .addQuadCurveToPoint:
                    func control(_ a:CGPoint)->CGPoint {CGPoint(x:(a.x+2*p[0].x)/3,y:(a.y+2*p[0].y)/3)}
                    output+=point(control(current))+" "+point(control(p[1]))+" "+point(p[1])+" c\n";current=p[1]
                case .closeSubpath:output+="h\n"
                @unknown default:break
                }
            }
            output+="f\n"
        }
        return output
    }
    private func writePDF(_ target:URL,folder:URL) throws {
        guard let doc=PDFDocument(url:book.url),!doc.isEncrypted,doc.pageCount==book.pages.count else {throw ReaderFailure("PDF 已加密或无法完整读取。")}
        var added=[Int:(CGSize,String)]()
        for (id,insert) in inserts {
            guard let page=doc.page(at:insert.reference) else {throw ReaderFailure("无法读取参照页。")}
            var size=page.bounds(for:.cropBox).size
            if page.rotation%180 != 0 {size=CGSize(width:size.height,height:size.width)}
            guard size.width>=1,size.height>=1,size.width<1_000_000,size.height<1_000_000 else {throw ReaderFailure("PDF 参照页尺寸异常。")}
            added[id]=(size,insert.marked ? try pdfMark(size):"")
        }
        let deleted=removed
        let rewrite=book.chapters.contains {deleted.contains($0.pageIndex)}
        let stage=rewrite ? folder.appendingPathComponent("pages.pdf"):target
        try NativePDFOutline.arrange(order,inserts:added,map:encoded,source:book.url,target:stage)
        if rewrite {
            guard let interim=PDFDocument(url:stage) else {throw ReaderFailure("无法核对中间 PDF。")}
            try NativePDFOutline.write(chapters(),attributes:interim.documentAttributes ?? [:],from:stage,to:target)
        }
    }
    private func writeDjVu(_ target:URL,folder:URL) throws {
        let source=book.url,script=folder.appendingPathComponent("commands")
        let bundled=folder.appendingPathComponent("source.djvu"),output=folder.appendingPathComponent("reordered.djvu")
        let quote=NativeDocumentMetadata.quote
        func run(_ commands:String,_ input:URL) throws {
            try commands.write(to:script,atomically:true,encoding:.utf8)
            _=try DjVuTools.run("djvused",["-u","-f",script.path,input.path],limit:180)
        }
        let original=String(decoding:try DjVuTools.run("djvused",["-u","-e","print-outline",source.path]),as:UTF8.self)
        let count=original.components(separatedBy:"(\"").count-1
        guard count==book.chapters.count else {throw ReaderFailure("DjVu 含未能识别的书签目标，请先核对目录。")}
        try run("save-bundled "+quote(bundled.path)+"\n",source)
        for (id,insert) in inserts {
            try autoreleasepool {
                let ppm=folder.appendingPathComponent("blank.ppm"),dest=folder.appendingPathComponent("insert-\(-id).djvu")
                try PageAdjustmentWriter.writePPM(blank(insert),to:ppm)
                let dpi=Int(try book.exportDPI(at:insert.reference) ?? 300)
                _=try DjVuTools.run("c44",["-slice","97","-dpi",String(dpi),ppm.path,dest.path],limit:120)
            }
        }
        try order.map{String($0<0 ? $0:$0+1)}.joined(separator:"\n").write(to:folder.appendingPathComponent("order.txt"),atomically:true,encoding:.utf8)
        _=try DjVuTools.run("lab-djvu-replace",[bundled.path,folder.path,output.path,"reorder"],limit:180)
        var raw=try NativeDocumentMetadata.djvuRaw(source)
        raw[LooseBook.mapKey]=encoded
        let entries=raw.sorted{$0.key<$1.key}.map{$0.key+"\t"+quote($0.value)}.joined(separator:"\n")
        var commands="select; set-meta\n"+entries+"\n.\n"
        if !book.chapters.isEmpty {
            var text="(bookmarks\n",depth=0
            for chapter in chapters(){
                while depth>chapter.level {text+=")\n";depth-=1}
                text+="("+quote(chapter.title)+" "+quote(chapter.pageIndex<0 ? "":"#\(chapter.pageIndex+1)")+"\n";depth+=1
            }
            let outline=folder.appendingPathComponent("outline")
            try (text+String(repeating:")\n",count:depth)+")\n").write(to:outline,atomically:true,encoding:.utf8)
            commands+="set-outline "+quote(outline.path)+"\n"
        }
        try run(commands+"save-bundled "+quote(target.path)+"\n",output)
        guard try NativeDocumentMetadata.djvuRaw(target)==raw else {throw ReaderFailure("DjVu 原有信息未完整保留。")}
    }
    func save(backup:Bool,preserveDates:Bool) throws -> (BookArchive,[Int:Int]) {
        try validate()
        let fm=FileManager.default,url=book.url,dates=try FileDateRecord(url)
        func verifySource() throws {
            if let loose=book.loose,!loose.storedMetadata.isEmpty {throw ReaderFailure("文档还有旧版外置题录。请先在图书信息窗口保存到文档内，再进行页面调整。")}
            let digest=Data(SHA256.hash(data:try Data(contentsOf:url,options:.mappedIfSafe)))
            guard digest==(book.loose?.nativeDigest ?? book.sourceDigest) else {throw ReaderFailure("原书已被修改，未写入。请重新打开。")}
        }
        try verifySource()
        let folder=url.deletingLastPathComponent().appendingPathComponent(".reader-pages-"+UUID().uuidString)
        try fm.createDirectory(at:folder,withIntermediateDirectories:false)
        defer {try? fm.removeItem(at:folder)}
        let stage=folder.appendingPathComponent("checked."+url.pathExtension)
        if book.isZip {try writeZip(stage)}
        else if url.pathExtension.lowercased()=="pdf" {try writePDF(stage,folder:folder)}
        else {try writeDjVu(stage,folder:folder)}
        let check=try BookArchive(url:stage),expected=chapters()
        guard check.loose?.stalePageMap != true,check.pages.count==order.count,check.metadata==book.metadata,
              zip(check.pages,order).allSatisfy({ $0.key.group==keys[$1]?.group && $0.number==keys[$1]?.number }),
              check.chapters.count==expected.count,zip(check.chapters,expected).allSatisfy({$0.title==$1.title && $0.level==$1.level && ($0.pageIndex==$1.pageIndex || $1.unresolvedDAT != nil)}) else {throw ReaderFailure("页序、目录或图书信息回读不符，原书未替换。")}
        for (i,id) in order.enumerated() where id<0 {
            try autoreleasepool {
                let image=try check.pageImage(at:i),original=try book.pageImage(at:inserts[id]!.reference)
                guard image.width==original.width,image.height==original.height else {throw ReaderFailure("插页尺寸与参照页不一致。")}
            }
        }
        let mode=try fm.attributesOfItem(atPath:url.path)[.posixPermissions]
        if let mode {try fm.setAttributes([.posixPermissions:mode],ofItemAtPath:stage.path)}
        if preserveDates {try dates.restore(to:stage)}
        if backup {try fm.copyItem(at:url,to:BookArchive.backupURL(url))}
        try verifySource()
        guard Darwin.rename(stage.path,url.path)==0 else {throw ReaderFailure("未能替换原书，请检查权限。")}
        return (try BookArchive(url:url),map)
    }
}
