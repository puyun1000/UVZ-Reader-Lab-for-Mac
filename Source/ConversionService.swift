import AppKit
import PDFKit
import CryptoKit
import Darwin

struct ConversionOptions: Codable,Equatable {
    var naming = "source"
    var style = NamingPreferences.automatic
    var outputDirectory: String? = nil
    var writeMetadata = true
    var writeBookmarks = true
    var skipBadPages = false
    var optimize=true
    var confirmed=Set<Int>()
    var reviewedHash:String?
    var partitions=false
    var fallbackDPI: Double = 300
}
struct ConversionProgress { let phase: String,completed: Int,total: Int }
struct ConversionResult: Codable {
    let sourceHash:String
    let output: String
    let sourcePages: Int,outputPages: Int,jpegPassThrough: Int,losslessPages: Int,fallbackDPIPages: Int
    let skipped: [Int]
    let notes: [String]
    let elapsedSeconds: Double
    var partial: Bool { !skipped.isEmpty }
}
struct ConversionCancelled: Error {}

enum ExportNaming {
    static func stem(_ source: URL,metadata: [String:String],options: ConversionOptions) throws -> String {
        let folder = (try? source.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) == true
        let sourceName = folder ? source.lastPathComponent : source.deletingPathExtension().lastPathComponent
        switch options.naming {
        case "source":return sourceName
        case "template":return try FilenameTemplate.render(NamingPreferences.pattern(options.style,metadata:metadata),metadata:metadata)
        case "title":return FilenameDraft.clean(metadata["书名",default:sourceName])
        default:throw ReaderFailure("未知输出命名方式。")
        }
    }
    static func destination(_ source: URL,stem: String,options: ConversionOptions,partial: Bool = false) throws -> URL {
        let stem = stem.trimmingCharacters(in:.whitespacesAndNewlines),name = stem+(partial ? ".partial" : "")+".pdf"
        guard !stem.isEmpty,stem != ".",stem != "..",!stem.contains("/"),!stem.contains(":"),stem.rangeOfCharacter(from:.controlCharacters) == nil,name.lengthOfBytes(using:.utf8)<=255 else {throw ReaderFailure("目标名称为空、过长或包含非法字符。")}
        let folder = options.outputDirectory.map {URL(fileURLWithPath:$0,isDirectory:true)} ?? source.deletingLastPathComponent()
        let target = folder.appendingPathComponent(name)
        guard BatchNaming.pathKey(target) != BatchNaming.pathKey(source) else {throw ReaderFailure("PDF来源与目标相同；请选其他输出目录或修改目标名。")}
        return target
    }
}
enum ConversionService {
    static func preflight(_ source: URL,stem: String,options: ConversionOptions) throws -> URL {
        guard options.fallbackDPI.isFinite,(36...1200).contains(options.fallbackDPI) else {throw ReaderFailure("回退DPI应在36—1200之间。")}
        let target = try ExportNaming.destination(source,stem:stem,options:options),folder = target.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath:folder.path),FileManager.default.isWritableFile(atPath:folder.path) else {throw ReaderFailure("输出文件夹不存在或不可写。")}
        let files = try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)
        for partial in options.skipBadPages ? [false,true] : [false] {
            let candidate = try ExportNaming.destination(source,stem:stem,options:options,partial:partial)
            guard !files.contains(where:{BatchNaming.pathKey($0) == BatchNaming.pathKey(candidate)}) else {throw ReaderFailure("目标已存在，未覆盖："+candidate.lastPathComponent)}
        }
        return target
    }
    static func convert(_ source: URL,stem: String,options: ConversionOptions,cancelled: () -> Bool = {false},progress: (ConversionProgress) -> Void = {_ in}) throws -> ConversionResult {
        let began = Date(),target = try preflight(source,stem:stem,options:options),fm = FileManager.default
        func check() throws { if cancelled() {throw ConversionCancelled()} }
        try check();progress(.init(phase:"检查来源",completed:0,total:0))
        let fingerprint = try BatchNaming.fingerprint(source),book = try BookArchive(url:source)
        let metadata = FilenameDraft(book:book).values
        let stage = target.deletingLastPathComponent().appendingPathComponent(".uvz-convert-"+UUID().uuidString+".pdf")
        defer {try? fm.removeItem(at:stage)}
        var map: [Int:Int] = [:],skipped: [Int] = [],notes: [String] = [],jpeg = 0,lossless = 0,fallback = 0
        var review=ConversionReview(book)
        notes += review.findings
        if let hash=options.reviewedHash,hash != fingerprint {throw ReaderFailure("来源已变更，请重新体检。")}
        if !options.confirmed.isEmpty && (options.reviewedHash == nil || book.exportNeedsPDFContext) {
            if book.usesPDGNumbering {_=try review.plan(options.confirmed)}
            let fresh=try ConversionReview.deep(source,cancelled:cancelled) { i,n in
                progress(.init(phase:"核对断号",completed:i,total:n))
            }
            guard fresh.signature==fingerprint else {throw ReaderFailure("体检期间来源变化，请重试。")}
            review=fresh
        }
        let insertions=try review.plan(options.confirmed)
        var labels=[PageKey](),chapters=options.writeBookmarks ? book.chapters : []
        var codecs=[String:Int]()
        var computedCount:Int {map.count+options.confirmed.count}
        if !options.confirmed.isEmpty {notes.append("已确认补入原书缺页："+options.confirmed.sorted().map(String.init).joined(separator:"、"))}
        if source.pathExtension.lowercased() == "pdf" {
            try check();progress(.init(phase:"保留PDF原文",completed:0,total:book.pages.count))
            if options.writeMetadata || options.writeBookmarks,PDFDocument(url:source)?.isEncrypted == true {throw ReaderFailure("加密PDF暂不支持改写信息或书签。来源不会修改。")}
            try fm.copyItem(at:source,to:stage)
            map = Dictionary(uniqueKeysWithValues:book.pages.indices.map {($0,$0)})
            let chapters=options.writeBookmarks && book.hasExportContentsOverride ? book.chapters : nil
            if options.writeMetadata || chapters != nil {try finishNative(stage,metadata:options.writeMetadata ? metadata : nil,chapters:chapters,map:map)}
            if !insertions.isEmpty {
                map=try insertPDF(stage,book:book,plan:insertions,native:true)
            }
        } else if book.exportNeedsPDFContext {
            // Keep the original font resources and ToUnicode tables. Drawing
            // the page again can remap glyph codes despite identical pixels.
            var textHashes=[Int:Data]()
            try StudioEngine.withEngine {
                guard let merged=FPDF_CreateNewDocument() else {throw ReaderFailure("无法建立 PDF。")}
                defer {FPDF_CloseDocument(merged)}
                var index=0
                while index<book.pages.count {
                    try check()
                    let item=book.pages[index]
                    var end=index+1
                    if item.pdfPage != nil {
                        while end<book.pages.count && book.pages[end].entry==item.entry && book.pages[end].pdfPage==end-index {end+=1}
                    }
                    do {
                        try autoreleasepool {
                            let bytes:Data
                            if item.pdfPage != nil {
                                guard let data=try book.exportData(at:index),item.pdfPage==0 else {throw ReaderFailure("原分段无法完整读取。")}
                                bytes=data
                            } else {
                                let image=try ExportImage.page(book,index,dpi:options.fallbackDPI,optimize:options.optimize)
                                let temp=stage.deletingLastPathComponent().appendingPathComponent(".uvz-leaf-"+UUID().uuidString+".pdf")
                                defer {try? fm.removeItem(at:temp)}
                                let out=try PDFExportWriter(temp)
                                try out.append(image)
                                try out.finish(metadata:[:],chapters:[],map:[:])
                                bytes=try Data(contentsOf:temp)
                                if image.jpeg {jpeg+=1} else {lossless+=1}
                                if image.usedFallbackDPI {fallback+=1}
                            }
                            try bytes.withUnsafeBytes { data in
                                guard let input=FPDF_LoadMemDocument64(data.baseAddress,data.count,nil) else {throw ReaderFailure("分段无法打开。")}
                                defer {FPDF_CloseDocument(input)}
                                guard FPDF_GetPageCount(input)==Int32(end-index) else {throw ReaderFailure("原分段实际页数与预检不符。")}
                                if item.pdfPage != nil {
                                    for j in index..<end {
                                        try check()
                                        textHashes[j]=try pdfTextDigest(input,j-index)
                                    }
                                }
                                guard FPDF_ImportPages(merged,input,nil,Int32(map.count)) != 0,
                                      FPDF_GetPageCount(merged)==Int32(map.count+end-index) else {
                                    throw ReaderFailure("合并 PDF 页失败。")
                                }
                            }
                        }
                        for j in index..<end {map[j]=map.count}
                    } catch {
                        try check()
                        guard options.skipBadPages,insertions.isEmpty,item.pdfPage==nil,FPDF_GetPageCount(merged)==Int32(map.count) else {
                            throw ReaderFailure("物理第\(index+1)页（\(item.name)）："+error.localizedDescription)
                        }
                        skipped.append(index+1);notes.append("跳过物理第\(index+1)页："+error.localizedDescription)
                    }
                    index=end
                    progress(.init(phase:"保留文字与页面",completed:index,total:book.pages.count))
                }
                guard !map.isEmpty,labPDFSave(merged,stage.path) != 0 else {throw ReaderFailure("无法合并文本页。")}
            }
            guard !map.isEmpty else {throw ReaderFailure("没有可输出的页面。")}
            if !insertions.isEmpty {
                map=try insertPDF(stage,book:book,plan:insertions,native:false)
                var targets=map
                for (i,nums) in insertions {
                    guard let next=map[i] else {throw ReaderFailure("缺页锚点消失。")}
                    for (j,n) in nums.enumerated() {targets[-n-2]=next-nums.count+j}
                }
                chapters=chapters.map { c in
                    guard let dat=c.unresolvedDAT,dat.type==6,options.confirmed.contains(dat.number) else {return c}
                    return BookChapter(title:c.title,pageIndex:-dat.number-2,level:c.level,path:c.path)
                }
                try finishNative(stage,metadata:options.writeMetadata ? metadata : nil,chapters:options.writeBookmarks ? chapters:nil,map:targets)
                try verifyPDFLabels(stage,book:book,plan:insertions,map:map)
            } else {
                try finishNative(stage,metadata:options.writeMetadata ? metadata : nil,chapters:options.writeBookmarks ? chapters:nil,map:map)
            }
            try StudioEngine.withEngine {
                guard let verified=FPDF_LoadDocument(stage.path,nil) else {throw ReaderFailure("无法回读文字页。")}
                defer {FPDF_CloseDocument(verified)}
                for i in textHashes.keys.sorted() {
                    try check()
                    guard let dest=map[i],try pdfTextDigest(verified,dest)==textHashes[i] else {
                        throw ReaderFailure("第 \(i+1) 页文字层回读不符，未提交输出。")
                    }
                }
            }
            notes.append("文本 PDG 保留原页并核对文字层；混合图像按单页无损编码。")
        } else {
            let writer = try PDFExportWriter(stage)
            for index in book.pages.indices {
                try check()
                let decoded = Result {try autoreleasepool {
                    try ExportImage.page(book,index,dpi:options.fallbackDPI,optimize:options.optimize)
                }}
                switch decoded {
                case .success(let image):
                    // Disk/write failures must abort, even when bad source pages may be skipped.
                    for n in insertions[index] ?? [] {
                        try check()
                        try writer.placeholder(image.pageSize)
                        labels.append(PageSequence.key(5,n))
                    }
                    map[index]=writer.pages.count
                    try writer.append(image)
                    labels.append(book.pages[index].key)
                    codecs[image.codec,default:0]+=1
                    if image.jpeg {jpeg += 1} else {lossless += 1};if image.usedFallbackDPI {fallback += 1}
                case .failure(let error):
                    if !options.skipBadPages || !insertions.isEmpty {throw ReaderFailure("物理第\(index+1)页（\(book.pages[index].name)）："+error.localizedDescription)}
                    skipped.append(index+1);notes.append("跳过物理第\(index+1)页（\(book.pages[index].name)）："+error.localizedDescription)
                }
                progress(.init(phase:"处理页面",completed:index+1,total:book.pages.count))
            }
            try check();progress(.init(phase:"写入目录与信息",completed:book.pages.count,total:book.pages.count))
            notes.append(codecs.keys.sorted().map{"\($0) \(codecs[$0]!) 页"}.joined(separator:" · "))
            let body=Dictionary(uniqueKeysWithValues:labels.indices.filter {
                labels[$0].group==5 && options.confirmed.contains(labels[$0].number)
            }.map{(labels[$0].number,$0)})
            var unresolved=0
            chapters=chapters.map { chapter in
                guard let dat=chapter.unresolvedDAT else {return chapter}
                if dat.type==6,let index=body[dat.number] {
                    notes.append("书签“\(chapter.title)”指向正文 \(dat.number) 的缺页提示。")
                    return BookChapter(title:chapter.title,pageIndex:-(index+2),level:chapter.level,path:chapter.path)
                }
                unresolved+=1
                return chapter
            }
            if unresolved>0 {notes.append("\(unresolved) 条未定位书签仅保留标题。")}
            var targets=map
            for idx in body.values {targets[-(idx+2)]=idx}
            if options.partitions && options.writeBookmarks && book.usesPDGNumbering {
                var seen=Set<Int>()
                let occupied=Set(chapters.map(\.pageIndex))
                let groups=book.pages.indices.compactMap {i -> BookChapter? in
                    let g=book.pages[i].key.group
                    guard g != 5,PageKey.prefixes.indices.contains(g),!PageKey.supplements.contains(g),
                        map[i] != nil,seen.insert(g).inserted,!occupied.contains(i) else {return nil}
                    return BookChapter(title:PageKey.titles[g],pageIndex:i,level:0,path:nil)
                }
                let first=book.pages.firstIndex{$0.key.group==5} ?? book.pages.count
                chapters=groups.filter{$0.pageIndex<first}+chapters+groups.filter{$0.pageIndex>=first}
            }
            try writer.finish(metadata:options.writeMetadata ? metadata : [:],chapters:chapters,map:targets,labels:book.usesPDGNumbering ? labels:[])
            try autoreleasepool {
                guard let pdf=PDFDocument(url:stage) else {throw ReaderFailure("无法核对输出目录。")}
                try ConversionCheck.outlines(pdf,chapters:chapters,map:targets)
                for (n,i) in body where pdf.page(at:i)?.label != String(n) {
                    throw ReaderFailure("缺页提示页号校验失败。")
                }
            }
        }
        try check();progress(.init(phase:"校验PDF",completed:book.pages.count,total:book.pages.count))
        try autoreleasepool {
            guard let pdf = PDFDocument(url:stage),!pdf.isLocked,pdf.pageCount == computedCount else {throw ReaderFailure("PDF页数回读校验失败，未提交输出。")}
            if options.writeMetadata {let values = NativeDocumentMetadata.pdfValues(pdf);guard metadata.allSatisfy({values[$0.key] == $0.value}) else {throw ReaderFailure("PDF书目信息回读校验失败。")}}
        }
        if options.writeBookmarks {
            let missing = book.chapters.filter {$0.pageIndex>=0 && map[$0.pageIndex] == nil}
            if !missing.isEmpty {notes.append("\(missing.count)条目录的页面被跳过，保留标题但不写入错误跳转。")}
        }
        if fallback>0 {notes.append("\(fallback)页没有可用DPI，按\(Int(options.fallbackDPI))DPI确定纸张尺寸；图像像素不缩放。")}
        try check();guard try BatchNaming.fingerprint(source) == fingerprint else {throw ReaderFailure("来源在转换期间发生变化，未提交输出。")}
        let destination = try ExportNaming.destination(source,stem:stem,options:options,partial:!skipped.isEmpty)
        guard Darwin.renamex_np(stage.path,destination.path,UInt32(RENAME_EXCL)) == 0 else {throw ReaderFailure("无法提交PDF（不会覆盖已有文件）："+String(cString:strerror(errno)))}
        progress(.init(phase:skipped.isEmpty ? "完成" : "部分完成",completed:book.pages.count,total:book.pages.count))
        return .init(sourceHash:fingerprint,output:destination.path,sourcePages:book.pages.count,outputPages:computedCount,jpegPassThrough:jpeg,losslessPages:lossless,fallbackDPIPages:fallback,skipped:skipped,notes:notes,elapsedSeconds:Date().timeIntervalSince(began))
    }
    private static func pdfTextDigest(_ doc:UnsafeMutableRawPointer,_ index:Int)throws ->Data {
        guard let page=FPDF_LoadPage(doc,Int32(index)) else {throw ReaderFailure("无法核对文字页。")}
        defer {FPDF_ClosePage(page)}
        guard let text=FPDFText_LoadPage(page) else {throw ReaderFailure("文字层无法读取。")}
        defer {FPDFText_ClosePage(text)}
        let count=FPDFText_CountChars(text)
        guard count>=0,count<=5_000_000 else {throw ReaderFailure("文字层长度异常。")}
        var buffer=[UInt16](repeating:0,count:Int(count)+1)
        let read=count==0 ? 0:FPDFText_GetText(text,0,count,&buffer)
        guard count==0 || read>0 else {throw ReaderFailure("文字提取失败。")}
        return buffer.withUnsafeBytes {Data(SHA256.hash(data:Data($0)))}
    }
    // Insert as new page objects. Keep all existing /Page references and action dictionaries.
    private static func insertPDF(_ stage:URL,book:BookArchive,plan:[Int:[Int]],native:Bool)throws ->[Int:Int] {
        guard let doc=PDFDocument(url:stage),doc.pageCount==book.pages.count,
              !doc.isEncrypted,doc.allowsDocumentAssembly,doc.allowsDocumentChanges else {throw ReaderFailure("PDF 不允许补页。")}
        var order=[Int](),added=[Int:(CGSize,String)](),mapping=[Int:Int](),keys=[PageKey](),labels=[String]()
        for i in book.pages.indices {
            guard let page=doc.page(at:i) else {throw ReaderFailure("读取补页参考页失败。")}
            var size=page.bounds(for:.cropBox).size
            if page.rotation%180 != 0 {size=CGSize(width:size.height,height:size.width)}
            guard size.width>=1,size.height>=1,size.width<1_000_000,size.height<1_000_000 else {throw ReaderFailure("参考页尺寸异常。")}
            for n in plan[i] ?? [] {
                let id = -1-added.count
                added[id]=(size,try PageSequence.pdfMark(size));order.append(id)
                keys.append(PageSequence.key(5,n));labels.append(String(n))
            }
            mapping[i]=order.count;order.append(i)
            let original=book.pages[i]
            keys.append(PageSequence.key(original.key.group,original.number))
            labels.append(page.label ?? String(i+1))
        }
        guard order.count<=100000 else {throw ReaderFailure("补入后超过文档页数限制。")}
        var runs=[String](),pos=0
        if book.usesPDGNumbering {
            while pos<keys.count {
                let k=keys[pos]
                guard PageKey.prefixes.indices.contains(k.group) else {throw ReaderFailure("页面类型无法准确映射。")}
                var end=pos+1
                while end<keys.count,keys[end].group==k.group,keys[end].number==k.number+end-pos {end+=1}
                runs.append("\(k.group),\(k.number),\(end-pos)");pos=end
            }
        }
        let target=stage.deletingLastPathComponent().appendingPathComponent(".uvz-pages-"+UUID().uuidString+".pdf")
        defer {try? FileManager.default.removeItem(at:target)}
        // Plain physical numbers must not be used as a newly inferred body map.
        let preserve=native && (doc.documentRef?.catalog.flatMap {catalog -> Bool? in
            var object:CGPDFObjectRef?
            return CGPDFDictionaryGetObject(catalog,"PageLabels",&object)
        } == true)
        try NativePDFOutline.arrange(order,inserts:added,map:runs.joined(separator:";"),source:stage,target:target,originalLabels:preserve ? labels:nil)
        guard let out=PDFDocument(url:target),out.pageCount==order.count else {throw ReaderFailure("补页后页数不符。")}
        try ConversionCheck.unchanged(doc,out,remap:mapping)
        for (i,j) in mapping {
            guard let a=doc.page(at:i),let b=out.page(at:j),a.rotation==b.rotation,
                  a.bounds(for:.cropBox)==b.bounds(for:.cropBox),a.bounds(for:.mediaBox)==b.bounds(for:.mediaBox),
                  !preserve || a.label==b.label else {throw ReaderFailure("补页后原页标签、尺寸或旋转发生变化。")}
        }
        if book.usesPDGNumbering || preserve {try verifyPDFLabels(target,book:book,plan:plan,map:mapping)}
        guard Darwin.rename(target.path,stage.path)==0 else {throw ReaderFailure("无法提交补页中间文件。")}
        return mapping
    }
    private static func verifyPDFLabels(_ file:URL,book:BookArchive,plan:[Int:[Int]],map:[Int:Int])throws {
        guard let doc=PDFDocument(url:file) else {throw ReaderFailure("补页后无法回读。")}
        for (i,nums) in plan {
            guard let next=map[i] else {throw ReaderFailure("补页锚点丢失。")}
            for (j,n) in nums.enumerated() where doc.page(at:next-nums.count+j)?.label != String(n) {
                throw ReaderFailure("补页后正文标签不一致，未提交。")
            }
        }
    }
    private static func finishNative(_ url: URL,metadata: [String:String]?,chapters: [BookChapter]?,map: [Int:Int]) throws {
        guard var pdf = PDFDocument(url:url) else {throw ReaderFailure("PDF无法回读。")}
        var attributes = pdf.documentAttributes ?? [:]
        if let metadata {
            for (key,name) in NativeDocumentMetadata.mapping {if let value=metadata[key] {attributes[PDFDocumentAttribute(rawValue:name)]=value}}
            attributes[PDFDocumentAttribute(rawValue:NativeDocumentMetadata.key)] = String(decoding:try JSONEncoder().encode(metadata),as:UTF8.self)
        }
        let outlined=url.deletingLastPathComponent().appendingPathComponent(".uvz-outline-"+UUID().uuidString+".pdf")
        defer {try? FileManager.default.removeItem(at:outlined)}
        if let chapters {
            // PDFKit's page rewrite can drop PageLabels. Append an outline revision
            // so mixed text pages, labels, destinations and annotations keep their objects.
            let mapped=chapters.map { c in
                BookChapter(title:c.title,pageIndex:map[c.pageIndex] ?? -1,level:c.level,path:c.path,
                            pdfOutlineIndex:c.pdfOutlineIndex)
            }
            try NativePDFOutline.write(mapped,attributes:attributes,from:url,to:outlined)
            guard let reopened=PDFDocument(url:outlined) else {throw ReaderFailure("PDF目录写入失败。")}
            pdf=reopened
        }
        let staged = url.deletingLastPathComponent().appendingPathComponent(".uvz-native-"+UUID().uuidString+".pdf");defer {try? FileManager.default.removeItem(at:staged)}
        try NativeDocumentMetadata.savePDF(pdf,attributes:attributes,from:chapters == nil ? url : outlined,to:staged,expected:metadata)
        guard let check=PDFDocument(url:staged) else {throw ReaderFailure("PDF 无法重新打开。")}
        if let chapters {
            try ConversionCheck.outlines(check,chapters:chapters,map:map)
        } else {
            guard let original=PDFDocument(url:url) else {throw ReaderFailure("原目录无法回读。")}
            try ConversionCheck.unchanged(original,check)
        }
        guard Darwin.rename(staged.path,url.path) == 0 else {throw ReaderFailure("PDF信息与书签提交失败。")}
    }
}
