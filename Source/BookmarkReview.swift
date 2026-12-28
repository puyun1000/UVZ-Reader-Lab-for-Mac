import Foundation
import Vision

/// A correction is measured in physical leaves, even when the last targets
/// cross from numbered body pages into the appendix.
struct BookmarkReview {
    struct Target {
        let line:Int, title:String, key:String, physical:Int
    }
    let book:BookArchive, base:Int, lines:[String], targets:[Target]
    let reference:[String:Int], summary:String, suggestion:Int?
    static func key(_ title:String)->String {
        title.precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }.map(String.init).joined()
    }
    static func consensus(_ pairs:[(Int,Int)]) -> Int? {
        guard let first=pairs.first,Set(pairs.map{$0.0}).count>=3,
              pairs.allSatisfy({$0.1-$0.0==first.1-first.0}) else{return nil}
        return first.1-first.0
    }
    init(_ source:String,book:BookArchive,base:Int=1) throws {
        guard source.utf8.count<=2_097_152,(1...book.pages.count).contains(base) else {throw ReaderFailure("请检查目录大小及正文基准页。")}
        let lines=source.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n").components(separatedBy:"\n")
        let map=PageAddressing(book,base:base)
        var targets=[Target](),prior = -1,count=0,reverse=0,last=0
        for (i,line) in lines.enumerated() where !line.trimmingCharacters(in:.whitespaces).isEmpty {
            count+=1
            let level=line.prefix(while:{$0=="\t"}).count
            let fields=line.dropFirst(level).components(separatedBy:"\t")
            let title=fields[0].trimmingCharacters(in:.whitespaces)
            guard level<=prior+1,level<=32,!title.isEmpty,!title.contains("|"),fields.count<=2 else {throw ReaderFailure("第 \(i+1) 行的标题、层级或分隔符有误。")}
            prior=level
            guard fields.count==2 else {continue}
            let token=fields[1].trimmingCharacters(in:.whitespaces)
            let physical:Int,address:(group:Int,number:Int)
            do {
                address=try PageAddressing.address(token)
                physical=try map.resolve(token)
            } catch {throw ReaderFailure("第 \(i+1) 行 "+error.localizedDescription)}
            if address.group==5,address.number>0 {
                if physical<last {reverse+=1}
                last=physical
                targets.append(Target(line:i,title:title,key:Self.key(title),physical:physical))
            }
        }
        guard count>0 else {throw ReaderFailure("尚无目录可核对。")}
        var reference=[String:Int](),keys=Set<String>()
        for row in book.chapters where book.pages.indices.contains(row.pageIndex) {
            let k=Self.key(row.title)
            reference[k]=keys.insert(k).inserted ? row.pageIndex+1:0
        }
        let frequency=Dictionary(grouping:targets,by:\.key)
        let pairs=targets.compactMap { target -> (Int,Int)? in
            guard target.key.count>=2,frequency[target.key]?.count==1,let p=reference[target.key],p>0 else {return nil}
            return (target.physical,p)
        }
        let shift=Self.consensus(pairs)
        var message="已检查 \(count) 项 · 正文目标 \(targets.count) 项"
        if reverse>0 {message+=" · \(reverse) 处页序回退"}
        if let shift {
            message+=" · \(pairs.count) 项同名，"+(shift==0 ? "跳页一致":"建议偏移 \(Self.signed(shift)) 页")
        } else if pairs.isEmpty {
            message+=reference.isEmpty ? " · 无原目录可比，请核对原页":" · 未匹配到唯一同名项，请确认册次"
        } else {message+=" · \(pairs.count) 项同名，证据不足或偏移不一致"}
        self.lines=lines;self.book=book;self.base=base;self.targets=targets
        self.reference=reference;self.suggestion=shift;self.summary=message
    }
    static func signed(_ shift:Int)->String {shift>0 ? "+\(shift)":String(shift)}
    func shifted(by delta:Int)throws->String {
        guard !targets.isEmpty,delta > -book.pages.count,delta<book.pages.count else {throw ReaderFailure("没有可移动的正文目标，或偏移超过全书页数。")}
        var edited=lines
        let map=PageAddressing(book,base:base)
        for target in targets {
            let to=target.physical+delta
            guard (1...book.pages.count).contains(to),let tab=lines[target.line].lastIndex(of:"\t") else {
                throw ReaderFailure("第 \(target.line+1) 行修正后超出全书范围，未更改任何条目。")
            }
            let token=map.token(to)
            guard try map.resolve(token)==to else {throw ReaderFailure("第 \(target.line+1) 行无法唯一定位，请手动指定物理页。")}
            edited[target.line]=String(lines[target.line][...tab])+token
        }
        return edited.joined(separator:"\n")
    }
    // Sample visible headings only. Never synthesize missing bookmark text.
    func probe() throws ->(Int,Int) {
        let counts=Dictionary(grouping:targets,by:\.key)
        var seen=Set<Int>()
        let candidates=targets.filter { $0.key.count>=4 && counts[$0.key]?.count==1 && seen.insert($0.physical).inserted }
        guard candidates.count>=3 else {throw ReaderFailure("至少需要三个不同页面的独有标题，每个不少于四个字。可手动核对偏移。")}
        let n=min(6,candidates.count)
        let anchors=(0..<n).map {candidates[$0*(candidates.count-1)/(n-1)]}
        var cache=[Int:[String]]()
        func matches(_ target:Target,_ delta:Int)throws->Bool {
            try Task.checkCancellation()
            let p=target.physical+delta
            guard (1...book.pages.count).contains(p) else {return false}
            if cache[p]==nil {
                cache[p]=autoreleasepool {
                    guard let image=try? book.pageImage(at:p-1,thumbnailLimit:1550) else {return []}
                    let region=CGRect(x:0,y:0,width:image.width,height:Int(Double(image.height)*0.57))
                    guard let top=image.cropping(to:region) else{return []}
                    let req=VNRecognizeTextRequest()
                    req.recognitionLanguages=["zh-Hans","zh-Hant","en-US"]
                    req.recognitionLevel = .accurate
                    do {try VNImageRequestHandler(cgImage:top).perform([req])} catch {return []}
                    return (req.results ?? []).prefix(10).compactMap { $0.topCandidates(1).first.map {Self.key($0.string)} }
                }
            }
            return cache[p]?.contains(where:{$0==target.key || ($0.hasPrefix(target.key) && $0.count<=target.key.count+2)})==true
        }
        var findings=[(Int,Int)]()
        var delta:Int?
        for a in anchors {
            if try matches(a,0) {findings.append((a.physical,a.physical))}
        }
        if findings.isEmpty {
            for a in anchors.prefix(2) {
                var hits=[Int]()
                for d in -12...12 where d != 0 {
                    if try matches(a,d) {hits.append(d)}
                }
                if hits.count==1 {delta=hits[0];break}
            }
            if let delta {
                for a in anchors where try matches(a,delta) {findings.append((a.physical,a.physical+delta))}
            }
        }
        guard let verified=Self.consensus(findings) else {throw ReaderFailure("原页仅匹配 \(findings.count) 个独立标题，无法确认统一偏移。请核对版本、插页或手动填写。")}
        return (verified,findings.count)
    }
}
