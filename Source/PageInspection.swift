import AppKit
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
        for group in PageKey.titles.indices {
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
        guard let raw = try? book.contentsData(), let text = try? BookArchive.contentsText(raw) else { return [] }
        let map = PageAddressing(book)
        return text.components(separatedBy:.newlines).compactMap { line in
            let fields = line.components(separatedBy:"|")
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
        try TextRecognition.lines(image,options:RecognitionOptions(language:"auto",layout:"horizontal")).filter { !marginOnly || $0.box.minY>0.84 || $0.box.maxY<0.15 }
    }
    static func printedNumber(_ lines: [EvidenceLine]) -> Int? {
        let pattern = try! NSRegularExpression(pattern:#"^[·•—–\-\s（(]*([0-9]{1,6})[·•—–\-\s）)]*(?:[ \t｜|]+[^0-9].*)?$"#)
        let candidates = lines.compactMap { line -> Int? in
            guard line.confidence >= 0.9, line.box.minY > 0.84 || line.box.maxY < 0.15 else { return nil }
            let text = line.text.precomposedStringWithCompatibilityMapping.trimmingCharacters(in:.whitespaces)
            guard let match = pattern.firstMatch(in:text,range:NSRange(location:0,length:(text as NSString).length)) else { return nil }
            return Int((text as NSString).substring(with:match.range(at:1)))
        }
        let values = Set(candidates.filter { $0 > 0 })
        return values.count == 1 ? values.first : nil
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
    static func discontinuities(_ values:[Int?]) -> [PageFinding] {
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
            let issue:String
            if difference>0 && difference<500 {
                let left=supported(j,old,-1),right=supported(i,n,1)
                guard left && right else {
                    if left || right {
                        result.append(PageFinding(id:"uncertain:\(i)",text:"页码跳变，证据不足 · 物理第 \(j+1)、\(i+1) 页读数 \(old)、\(n)，请对照原图。",page:i+1,suggestedGroup:nil,suggestedNumber:nil,referencePage:j+1))
                    }
                    continue
                }
                issue=i-j==1 ? "疑似缺页 \(old+1)"+(n>old+2 ? "—\(n-1)":""):"疑似缺 \(difference) 页"
            } else if n==old {issue="疑似重复页"}
            else if supported(j,old,-1) && supported(i,n,1) {issue="疑似错序或重新起算"}
            else {continue}
            result.append(PageFinding(id:"folio:\(i)",text:"\(issue) · 物理第 \(j+1)、\(i+1) 页印刷页码为 \(old)、\(n)，请核对原页。",page:i+1,suggestedGroup:nil,suggestedNumber:nil,referencePage:j+1))
        }
        return result
    }
    static func printed(_ book:BookArchive,index:Int) throws ->Int? {
        if let page=try book.vectorPage(at:index) {
            let rect=page.bounds(for:.cropBox),height=rect.height*0.12
            var lines=[EvidenceLine]()
            for y in [rect.minY,rect.maxY-height] {
                let area=CGRect(x:rect.minX,y:y,width:rect.width,height:height)
                for line in (page.selection(for:area)?.string ?? "").components(separatedBy:.newlines) {
                    lines.append(EvidenceLine(text:line,box:CGRect(x:0,y:0,width:1,height:0.1),confidence:1))
                }
            }
            if let n=printedNumber(lines) {return n}
        }
        let image=try book.pageImage(at:index)
        return try printedImage(image)
    }
    static func printedImage(_ image:CGImage) throws ->Int? {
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
        request.recognitionLanguages=["en-US"]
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
            return EvidenceLine(text:value.string,box:CGRect(x:0,y:0,width:1,height:0.1),confidence:value.confidence)
        }
        let read=printedNumber(text)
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
        return read ?? footer ?? FolioVision.header(image)
    }
    private static func scanDocument(_ book:BookArchive,cancelled:()->Bool,progress:(Int,Int)->Void) -> [PageFinding] {
        var numbers=[Int?](),result=structural(book)
        for i in book.pages.indices {
            if cancelled() {return result}
            progress(i,book.pages.count)
            do {numbers.append(try autoreleasepool {try printed(book,index:i)})}
            catch {
                numbers.append(nil)
                result.append(PageFinding(id:"unreadable:\(i)",text:"第 \(i+1) 页未能核对，\(error.localizedDescription)",page:i+1,suggestedGroup:nil,suggestedNumber:nil))
            }
        }
        progress(numbers.count,numbers.count)
        if CommandLine.arguments.contains("--readings") {
            result.append(PageFinding(id:"readings",text:numbers.map{$0.map(String.init) ?? "-"}.joined(separator:","),page:nil,suggestedGroup:nil,suggestedNumber:nil))
        }
        let found=numbers.compactMap{$0}.count
        if found*2<numbers.count {
            result.insert(PageFinding(id:"low-coverage",text:"页码证据不足 · 不足半数页面有读数，未提示缺页也不能认定完整。",page:nil,suggestedGroup:nil,suggestedNumber:nil),at:0)
        }
        result+=discontinuities(numbers)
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
