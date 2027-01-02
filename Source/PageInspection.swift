import AppKit
import PDFKit
import Vision

struct InspectionTarget: Hashable, Codable {
    let title: String
    let group: Int
    let number: Int
}
struct PageFinding: Codable, Equatable {
    let id: String
    let text: String
    let page: Int? // One-based physical page, when there is image evidence.
    let suggestedGroup: Int?
    let suggestedNumber: Int?
    var referencePage:Int?=nil
    var suggestion: PageCorrection? {
        guard let page, let group = suggestedGroup, let number = suggestedNumber else { return nil }
        return PageCorrection(page:page,group:group,number:number)
    }
}
enum PageInspection {
    static func structural(_ book: BookArchive) -> [PageFinding] {
        if book.loose?.stalePageMap == true {
            return [PageFinding(id:"stale-map",text:"文档的页号表已失效，暂按物理页显示，请重新校对。",page:nil,suggestedGroup:nil,suggestedNumber:nil)]
        }
        guard book.usesPDGNumbering else { return [] }
        var result: [PageFinding] = []
        for group in PageKey.titles.indices where !PageKey.supplements.contains(group) {
            let indices = book.pages.indices.filter { book.pages[$0].key.group == group }
            let grouped = Dictionary(grouping:indices,by:{ book.pages[$0].number })
            let numbers = grouped.keys.sorted()
            for (a,b) in zip(numbers,numbers.dropFirst()) where b > a+1 {
                let gap = b == a+2 ? String(a+1) : "\(a+1)—\(b-1)"
                result.append(PageFinding(id:"gap:\(group):\(gap)",text:"\(PageAddressing.titles[group])页号 \(gap) 断号（相邻 \(a)、\(b)）。可能是缺页或页面归错类型，需查看图像核对。",page:grouped[b]?.first.map{$0+1},suggestedGroup:nil,suggestedNumber:nil))
            }
            for number in numbers where grouped[number]!.count > 1 {
                result.append(PageFinding(id:"duplicate:\(group):\(number)",text:"\(PageAddressing.titles[group])第 \(number) 页对应多个文件，需纠正重号。",page:grouped[number]!.first!+1,suggestedGroup:nil,suggestedNumber:nil))
            }
            if group == PageKey.prefixes.count, let first = indices.first { result.append(PageFinding(id:"unknown",text:"存在无法识别页面类型的文件，可人工核对并改编码。",page:first+1,suggestedGroup:nil,suggestedNumber:nil)) }
        }
        if let notice = book.contentsNotice { result.append(PageFinding(id:"contents-notice",text:notice,page:nil,suggestedGroup:nil,suggestedNumber:nil)) }
        return result
    }
    static func targets(_ book: BookArchive) -> [InspectionTarget] {
        guard let raw = try? book.contentsData(), let text = try? BookArchive.contentsText(raw, pages: book.pages) else { return [] }
        let map = PageAddressing(book)
        return text.components(separatedBy:.newlines).compactMap { line in
            let fields = BookArchive.directoryFields(line,editable:true)
            guard fields.count >= 5, let number = Int(fields[2].trimmingCharacters(in:.whitespaces)), let type = Int(fields[4].trimmingCharacters(in:.whitespaces)), (1...PageKey.prefixes.count).contains(type), number > 0 else { return nil }
            let token = PageAddressing.prefixes[type-1]+String(number)
            guard (try? map.resolve(token)) == nil else { return nil }
            return InspectionTarget(title:fields[0],group:type-1,number:number)
        }
    }
    static func normalized(_ text: String) -> String {
        let value = text.precomposedStringWithCompatibilityMapping.applyingTransform(StringTransform("Traditional-Simplified"),reverse:false) ?? text
        return String(value.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
    struct EvidenceLine { let text: String; var box: CGRect; let confidence: Float; var vertical = false }
    static func lines(_ image: CGImage, marginOnly: Bool = false) throws -> [EvidenceLine] {
        try TextRecognition.lines(image,options:RecognitionOptions(language:"auto",layout:"horizontal")).filter { !marginOnly || $0.box.minY>0.84 || $0.box.maxY<0.15 || $0.box.maxX<0.09 || $0.box.minX>0.91 }
    }
    static func folio(_ raw:String,isolated:Bool=false)->Int? {
        let text=raw.precomposedStringWithCompatibilityMapping
            .trimmingCharacters(in:CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn:"·•—–−-()[]〔〕【】<>〈〉/|")))
        let token="([0-9"+ChinesePageNumber.characters+"]{1,12})"
        let simple=text.filter{!$0.isWhitespace}
        var label=BookMetadata.captures("^第?"+token+"[页頁葉叶]$",simple).first?.first
        let explicit=label != nil
        if label==nil {label=BookMetadata.captures("^"+token+"$",simple).first?.first}
        if label==nil && !isolated {
            // A running title may sit to the left or right of a folio.
            let split=text.components(separatedBy:CharacterSet(charactersIn:"|｜·•—–/\\"))
            if split.count==2 {
                let tokens=split.compactMap{BookMetadata.captures("^"+token+"$",$0.trimmingCharacters(in:.whitespaces)).first?.first}
                if tokens.count==1 {label=tokens[0]}
            }
        }
        if label==nil && !isolated {
            let pieces=text.split(whereSeparator:{$0.isWhitespace})
            if pieces.count>1,let first=pieces.first,let last=pieces.last {
                let ends=[first,last].filter{$0.count<=5 && $0.allSatisfy(\.isNumber)}
                if ends.count==1,text.range(of:#"[一-鿿]"#,options:.regularExpression) != nil {
                    label=String(ends[0])
                }
            }
        }
        guard let label,let digits=ChinesePageNumber.parse(label),let n=Int(digits),n>0,n<1000000 else {return nil}
        if !explicit && !isolated && (1500...2099).contains(n) {return nil}
        return n
    }
    static func printedNumber(_ lines: [EvidenceLine]) -> Int? {
        var candidates=Set<Int>()
        for l in lines {
            let b=l.box
            let edge=b.minY>0.84 || b.maxY<0.15
            let side=(b.maxX<0.09 || b.minX>0.91) && b.width<0.07 && b.height<0.16
            guard edge || side,l.confidence >= (side && !edge ? 0.94:0.84),b.height<=0.16,
                  let n=folio(l.text) else {continue}
            candidates.insert(n)
        }
        return candidates.count==1 ? candidates.first:nil
    }
    // Interpolate only for the comparison caption. Never feed guesses into the gap detector.
    static func implied(_ numbers:[Int?],_ index:Int)->Int? {
        guard numbers.indices.contains(index),numbers[index]==nil else {return nil}
        let left=(1...3).compactMap{d in index>=d ? numbers[index-d].map{$0+d}:nil}
        let right=(1...3).compactMap{d in index+d<numbers.count ? numbers[index+d].map{$0-d}:nil}
        let agreed=Set(left+right)
        guard !left.isEmpty,!right.isEmpty,agreed.count==1,let n=agreed.first,n>0 else {return nil}
        return n
    }
    static func currentPage(_ book: BookArchive, index: Int, image: CGImage, known:Int?=nil) throws -> [PageFinding] {
        guard book.usesPDGNumbering, book.pages[index].key.group == 5,
              let printed = try known ?? printedNumber(lines(image,marginOnly:true)), printed != book.pages[index].number else { return [] }
        return [PageFinding(id:"printed:\(index)",text:"疑似错编：\(book.pages[index].name) 编为正文 \(book.pages[index].number)，页边识别到 \(printed)。请核对原图，识别结果可能有误。",page:index+1,suggestedGroup:5,suggestedNumber:printed)]
    }
    static func titleMatches(_ evidence: [EvidenceLine], targets: [InspectionTarget], page: Int, name: String) -> [PageFinding] {
        // Mentions inside a long preface are not evidence that it is a title page.
        guard evidence.count <= 16 else { return [] }
        let matches = targets.filter { target in
            let title = normalized(target.title)
            guard title.count >= 4 else { return false }
            return evidence.contains { line in line.confidence >= 0.1 && normalized(line.text).contains(title) }
        }
        // A directory list often contains many titles and is not an inferred target image.
        guard matches.count <= 2 else { return [] }
        return matches.map { target in
            PageFinding(id:"title:\(page):\(target.group):\(target.number)",text:"疑似归错类型：\(name) 的识别文字含“\(target.title)”，目录目标为\(PageAddressing.titles[target.group]) \(target.number)。请对照图像确认后再纠正。",page:page,suggestedGroup:target.group,suggestedNumber:target.number)
        }
    }
    static func directoryLines(_ image: CGImage) throws -> [EvidenceLine] {
        var evidence = try lines(image)
        // Dot leaders often make whole-page OCR omit the right-hand page-number column.
        let rect = CGRect(x:CGFloat(image.width)*0.76,y:0,width:CGFloat(image.width)*0.24,height:CGFloat(image.height)).integral
        guard let right = image.cropping(to:rect) else { return evidence }
        let request = VNRecognizeTextRequest(); request.recognitionLevel = .accurate; request.usesLanguageCorrection = false; request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage:right,options:[:]).perform([request])
        for observation in request.results ?? [] {
            guard let text = observation.topCandidates(1).first,
                  text.string.range(of:"^[0-9]{1,6}$",options:.regularExpression) != nil else { continue }
            let box = observation.boundingBox
            let global = CGRect(x:rect.minX/CGFloat(image.width)+box.minX*rect.width/CGFloat(image.width),y:box.minY,width:box.width*rect.width/CGFloat(image.width),height:box.height)
            if !evidence.contains(where:{ normalized($0.text) == normalized(text.string) && abs($0.box.midY-global.midY)<0.01 }) {
                evidence.append(EvidenceLine(text:text.string,box:global,confidence:text.confidence))
            }
        }
        return evidence
    }
    /// Compare successive printed folios, not their offset from the file's first
    /// page. A front matter offset alone is not evidence of missing paper.
    static func discontinuities(_ values:[Int?],physical:[Int]?=nil) -> [PageFinding] {
        func leaf(_ i:Int)->Int {(physical?[i] ?? i)+1}
        var result=[PageFinding](),previous:(Int,Int)?
        // An isolated error surrounded by the same folio offset is not a gap.
        func supported(_ i:Int,_ n:Int,_ direction:Int)->Bool {
            for distance in 1...3 {
                let j=i+distance*direction
                if values.indices.contains(j),let other=values[j] {return other-n==j-i}
            }
            return false
        }
        for (i,value) in values.enumerated() {
            guard let n=value,n>0,n<=999999 else {continue}
            if let (j,old)=previous,i-j<=3,n-old != i-j,
               (1...3).contains(where:{ step in
                let k=i+step
                return values.indices.contains(k) && values[k]==old+k-j && !supported(i,n,1)
               }) {continue}
            defer {previous=(i,n)}
            guard let (j,old)=previous,i-j<=3 else {continue}
            let difference=n-old-(i-j)
            guard difference != 0 else {continue}
            if i-j>1 && n==old+1 {continue} // unnumbered plate between consecutive folios
            let issue:String
            if difference>0 && difference<500 {
                let left=supported(j,old,-1),right=supported(i,n,1)
                guard left && right else {
                    if left || right {
                        result.append(PageFinding(id:"uncertain:\(i)",text:"页码跳变，证据不足 · 物理第 \(leaf(j))、\(leaf(i)) 页读数 \(old)、\(n)，请对照原图。",page:leaf(i),suggestedGroup:nil,suggestedNumber:nil,referencePage:leaf(j)))
                    }
                    continue
                }
                issue=i-j==1 ? "疑似缺页 \(old+1)"+(n>old+2 ? "—\(n-1)":""):"疑似缺 \(difference) 页"
            } else if n==old {issue="疑似重复页"}
            else if supported(j,old,-1) && supported(i,n,1) {issue="疑似错序或重新起算"}
            else {continue}
            result.append(PageFinding(id:"folio:\(i)",text:"\(issue) · 物理第 \(leaf(j))、\(leaf(i)) 页印刷页码为 \(old)、\(n)，请核对原页。",page:leaf(i),suggestedGroup:nil,suggestedNumber:nil,referencePage:leaf(j)))
        }
        return result
    }
    // Some PDFs expose a reversed number at the end of the text stream,
    // with zero-sized character bounds. Use the visible page, never reverse by guess.
    static func unpositionedFolio(_ page:PDFPage)->Bool {
        let count=page.numberOfCharacters
        guard count>0,page.characterBounds(at:count-1).isEmpty,
              let text=page.string as NSString?,text.length==count else {return false}
        var i=count
        while i>0,i>count-12,[9,10,13,32].contains(Int(text.character(at:i-1))) {i-=1}
        let end=i
        while i>0,end-i<6,(48...57).contains(text.character(at:i-1)),page.characterBounds(at:i-1).isEmpty {i-=1}
        return i<end && (i==0 || [10,13].contains(Int(text.character(at:i-1))))
    }
    // With missing glyph bounds accept only a number supported by a run
    // of at least three consecutive, actually present labels (including it).
    static func supportedTail(_ page:PDFPage)->Int? {
        guard let doc=page.document else {return nil}
        let index=doc.index(for:page)
        guard index>=0,index<doc.pageCount else {return nil}
        func read(_ j:Int)->Int? {
            guard j>=0,j<doc.pageCount,let page=doc.page(at:j),unpositionedFolio(page),
                  let label=page.string?.split(whereSeparator:{$0.isNewline}).last else {return nil}
            return folio(String(label))
        }
        guard let n=read(index) else {return nil}
        let left=read(index-1)==n-1,right=read(index+1)==n+1
        return (left && right) || (left && read(index-2)==n-2) || (right && read(index+2)==n+2) ? n:nil
    }
    static func printed(_ book:BookArchive,index:Int) throws ->Int? {
        if let page=try book.vectorPage(at:index) {
            if unpositionedFolio(page) {
                if let value=supportedTail(page) {return value}
                return try printedImage(book.pageImage(at:index))
            }
            let rect=page.bounds(for:.cropBox),height=rect.height*0.12
            var lines=[EvidenceLine]()
            for y in [rect.minY,rect.maxY-height] {
                let area=CGRect(x:rect.minX,y:y,width:rect.width,height:height)
                for line in (page.selection(for:area)?.string ?? "").components(separatedBy:.newlines) {
                    lines.append(EvidenceLine(text:line,box:CGRect(x:0,y:0,width:1,height:0.1),confidence:1))
                }
            }
            if let n=printedNumber(lines) ?? PageTypeRecognition.nativeFolio(page) {return n}
        }
        let image=try book.pageImage(at:index)
        return try printedImage(image)
    }
    static func printedImage(_ image:CGImage,quick:Bool=false) throws ->Int? {
        // Very long digit strings on covers are commonly accession codes.
        guard let n=try marginReading(image,quick:quick),n>0,n<10000 else {return nil}
        return n
    }
    private static func marginReading(_ image:CGImage,quick:Bool) throws ->Int? {
        if let number=FolioVision.vertical(image) {return number}
        let footer=FolioVision.footer(image)
        let h=max(1,Int(Double(image.height)*0.14))
        // Combine both strips in one local pass. The fast Vision recognizer
        // skips isolated one- and two-digit numbers, common on opening pages.
        let width=min(2200,image.width),height=max(1,h*width/image.width)
        guard height<=8192,let context=CGContext(data:nil,width:width,height:height*2+16,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue) else {throw ReaderFailure("页面尺寸异常。")}
        context.setFillColor(gray:1,alpha:1);context.fill(CGRect(x:0,y:0,width:width,height:height*2+16))
        for (i,y) in [image.height-h,0].enumerated() {
            guard let band=image.cropping(to:CGRect(x:0,y:y,width:image.width,height:h)) else {continue}
            context.draw(band,in:CGRect(x:0,y:i*(height+16),width:width,height:height))
        }
        guard let bands=context.makeImage() else {throw ReaderFailure("无法生成页码图像。")}
        let request=VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages=["en-US","zh-Hant","zh-Hans","ja-JP"]
        request.usesLanguageCorrection=false
        request.minimumTextHeight=0.012
        do {try VNImageRequestHandler(cgImage:bands,options:[:]).perform([request])}
        catch {
            // Under memory pressure Vision can fail to start a recognition
            // worker. Retry once before reporting a failed page check.
            Thread.sleep(forTimeInterval:0.15)
            TextRecognition.useCPU(request)
            do {try VNImageRequestHandler(cgImage:bands,options:[:]).perform([request])}
            catch {
                // An isolated footer can still be read without Vision.
                if let isolated=footer ?? FolioVision.header(image) {return isolated}
                throw ReaderFailure("系统文字识别未完成，请重试。")
            }
        }
        let text=(request.results ?? []).compactMap { observation -> EvidenceLine? in
            guard let value=observation.topCandidates(1).first else {return nil}
            let b=observation.boundingBox
            let y=b.midY>0.5 ? 1-(1-b.maxY)*0.29:b.minY*0.29
            return EvidenceLine(text:value.string,box:CGRect(x:b.minX,y:y,width:b.width,height:b.height*0.29),confidence:value.confidence)
        }
        let read=printedNumber(text)
        // Type recognition samples many non-numbered leaves. Avoid the
        // three additional OCR retries used by the dedicated missing-page audit.
        if quick {return read ?? footer}
        if read != footer || read==nil {
            // Re-read an isolated, contrast stretched bottom strip before
            // choosing between conflicting interpretations of a light serif.
            let w=image.width*36/100,h=image.height/12
            if let strip=image.cropping(to:CGRect(x:(image.width-w)/2,y:image.height-h,width:w,height:h)),
               let c=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0) {
                c.draw(strip,in:CGRect(x:0,y:0,width:w,height:h))
                if let bytes=c.data?.assumingMemoryBound(to:UInt8.self) {
                    for i in 0..<(w*h) {bytes[i]=UInt8(clamping:(Int(bytes[i])-145)*2)}
                }
                if let im=c.makeImage(),let lines=try? TextRecognition.request(im,options:.init(language:"en-US",layout:"horizontal"),correction:false),
                   lines.count==1,let value=Int(lines[0].text),value>0,value<=99999,lines[0].confidence>=0.8 {
                    if value==read || value==footer || read==nil || String(value).hasSuffix(String(read ?? -1)) {return value}
                }
            }
        }
        if let footer,let read,read != footer {
            let flipped=String(String(footer).reversed().map{ $0=="6" ? Character("9"):($0=="9" ? Character("6"):$0) })
            if Int(flipped)==read {return footer}
        }
        if let direct=read ?? footer ?? FolioVision.header(image) ?? FolioVision.header(image,bottom:true) {return direct}
        // Read both outer strips only if the normal running head and foot were inconclusive.
        var sideNumbers=Set<Int>()
        let sideWidth=image.width/12
        guard sideWidth>15 else {return nil}
        for x in [0,image.width-sideWidth] {
            guard let strip=image.cropping(to:CGRect(x:x,y:image.height/6,width:sideWidth,height:image.height*2/3)),
                  let rows=try? TextRecognition.request(strip,options:.init(language:"auto",layout:"horizontal"),correction:false),rows.count<=3 else {continue}
            for row in rows where row.confidence>=0.94 && row.box.height<0.15 {
                if let n=folio(row.text) {sideNumbers.insert(n)}
            }
        }
        return sideNumbers.count==1 ? sideNumbers.first:nil
    }
    static func scanDocument(_ book:BookArchive,cancelled:()->Bool,progress:(Int,Int)->Void,readings:([Int?])->Void = {_ in}) -> [PageFinding] {
        var numbers=[Int?](),result=structural(book)
        for i in book.pages.indices {
            if cancelled() {return result}
            progress(i,book.pages.count)
            if book.pages[i].key.isSupplement || (book.usesPDGNumbering && book.pages[i].key.group != 5) {numbers.append(nil);continue}
            do {numbers.append(try autoreleasepool {try printed(book,index:i)})}
            catch {
                numbers.append(nil)
                result.append(PageFinding(id:"unreadable:\(i)",text:"第 \(i+1) 页未能核对，\(error.localizedDescription)",page:i+1,suggestedGroup:nil,suggestedNumber:nil))
            }
        }
        // Only reinforce an independent reading when at least three printed
        // numbers advance together. An unreadable leaf never becomes a guess.
        if numbers.count>=3,!cancelled() {
            let initial=numbers
            func eligible(_ i:Int)->Bool {
                book.pages.indices.contains(i) && !book.pages[i].key.isSupplement &&
                (!book.usesPDGNumbering || book.pages[i].key.group==5)
            }
            var candidates=[Set<Int>](repeating:[],count:numbers.count)
            var separate=candidates
            for i in numbers.indices where eligible(i) {
                if cancelled() {return result}
                if let n=initial[i] {
                    candidates[i].insert(n)
                    if i>=2,i+2<initial.count,(-2...2).allSatisfy({initial[i+$0]==n+$0}) {continue}
                }
                let extra:Set<Int>=autoreleasepool {
                    guard let page=try? book.pageImage(at:i,thumbnailLimit:2200) else {return []}
                    return FolioVision.isolatedNumbers(page)
                }
                separate[i]=extra; candidates[i].formUnion(extra)
            }
            for i in numbers.indices where eligible(i) {
                let supported=candidates[i].filter { n in
                    func present(_ d:Int)->Bool {candidates.indices.contains(i+d) && candidates[i+d].contains(n+d)}
                    let l=present(-1),r=present(1)
                    if (l && r) || (l && present(-2)) || (r && present(2)) {return true}
                    // One missing reading next to an otherwise measured pair.
                    // Do not invent a value at the unreadable position.
                    return [-1,1].contains { d in
                        guard present(3*d),eligible(i+d),eligible(i+2*d) else {return false}
                        return (initial[i+d]==nil && present(2*d)) ||
                               (initial[i+2*d]==nil && present(d))
                    }
                }
                if supported.count==1 {numbers[i]=supported.first}
                else if supported.count>1 {
                    let consistent=supported.filter { n in
                        func observed(_ d:Int)->Bool {separate.indices.contains(i+d) && separate[i+d].contains(n+d)}
                        return observed(0) && ((observed(-1) && observed(1)) ||
                            (observed(-1) && observed(-2)) || (observed(1) && observed(2)))
                    }
                    if consistent.count==1 {numbers[i]=consistent.first}
                }
            }
        }
        readings(numbers)
        progress(numbers.count,numbers.count)
        if CommandLine.arguments.contains("--readings") {
            result.append(PageFinding(id:"readings",text:numbers.map{$0.map(String.init) ?? "-"}.joined(separator:","),page:nil,suggestedGroup:nil,suggestedNumber:nil))
        }
        let found=numbers.compactMap{$0}.count
        let physical=numbers.indices.filter{!book.pages[$0].key.isSupplement && (!book.usesPDGNumbering || book.pages[$0].key.group==5)}
        let logical=physical.map{numbers[$0]}
        if found*2<logical.count {
            result.insert(PageFinding(id:"low-coverage",text:"页码证据不足 · 不足半数页面有读数，未提示缺页也不能认定完整。",page:nil,suggestedGroup:nil,suggestedNumber:nil),at:0)
        }
        result+=discontinuities(logical,physical:physical)
        let inferred=logical.indices.filter{implied(logical,$0) != nil}.count
        if inferred>0 {
            result.append(PageFinding(id:"unprinted",text:"有 \(inferred) 页未读到页码，但前后读数连续。可能是扉页、章首页或插图，没有据此判定缺页。",page:nil,suggestedGroup:nil,suggestedNumber:nil))
        }
        result.append(PageFinding(id:"coverage",text:"已检查 \(numbers.count) 页，识别到 \(numbers.compactMap{$0}.count) 个明确页码。未识别、跨分卷或重新起算处请核对，无法据此排除所有缺页。",page:nil,suggestedGroup:nil,suggestedNumber:nil))
        return result
    }
    static func scan(_ book: BookArchive, extra: [InspectionTarget] = [], limit: Int = 64, cancelled: () -> Bool = { false }, progress: (Int,Int) -> Void = { _,_ in }) throws -> [PageFinding] {
        if book.storesNativeInformation {return scanDocument(book,cancelled:cancelled,progress:progress)}
        guard book.usesPDGNumbering else { return [] }
        var targets = Array(Set(Self.targets(book)+extra)), result = structural(book)
        let map = PageAddressing(book)
        let directories = Array(book.pages.indices.filter { book.pages[$0].key.group == 4 }.prefix(12))
        let candidates = Array(book.pages.indices.filter { [1,3,6,8,9,PageKey.prefixes.count].contains(book.pages[$0].key.group) }.prefix(max(0,limit)))
        let total = directories.count + candidates.count
        for (offset,index) in directories.enumerated() {
            if cancelled() { return result }; progress(offset,total)
            guard let evidence = try? directoryLines(book.pageImage(at:index)) else { result.append(PageFinding(id:"unreadable:\(index)",text:"\(book.pages[index].name) 未能完成文字核对，请人工查看。",page:index+1,suggestedGroup:nil,suggestedNumber:nil)); continue }
            let text = ContentsOCRText.prepare(ContentsRegionRecognizer.assemble(evidence.map { .init(text:$0.text,box:$0.box) }))
            for line in text.components(separatedBy:.newlines) {
                let fields = line.components(separatedBy:"\t")
                guard fields.count >= 2, let number = Int(fields.last!.trimmingCharacters(in:.whitespaces)), number > 0,
                      (try? map.resolve(String(number))) == nil else { continue }
                let target = InspectionTarget(title:fields.dropLast().joined(separator:" ").trimmingCharacters(in:.whitespaces),group:5,number:number)
                if !targets.contains(target) { targets.append(target) }
            }
        }
        for (offset,index) in candidates.enumerated() {
            if cancelled() { return result }; progress(directories.count+offset,total)
            guard let evidence = try? lines(book.pageImage(at:index)) else { result.append(PageFinding(id:"unreadable:\(index)",text:"\(book.pages[index].name) 未能完成文字核对，请人工查看。",page:index+1,suggestedGroup:nil,suggestedNumber:nil)); continue }
            result.append(contentsOf:titleMatches(evidence,targets:targets,page:index+1,name:book.pages[index].name))
        }
        progress(total,total)
        if book.pages.filter({ [1,3,6,8,9,PageKey.prefixes.count].contains($0.key.group) }).count > candidates.count {
            result.append(PageFinding(id:"scan-limit",text:"本次检查了前 \(candidates.count) 张候选页面；其余页面尚未作内容核对。",page:nil,suggestedGroup:nil,suggestedNumber:nil))
        }
        var seen = Set<String>()
        return result.filter { seen.insert($0.id).inserted }.enumerated().sorted { a,b in
            let first = a.element.suggestion != nil, second = b.element.suggestion != nil
            return first != second ? first : a.offset < b.offset
        }.map(\.element)
    }
}
