import Foundation
import Vision

/// A correction is measured in physical leaves, even when the last targets
/// cross from numbered body pages into the appendix.
struct BookmarkReview {
    struct Target {
        let line:Int, title:String, key:String, physical:Int
    }
    let book:BookArchive, base:Int, lines:[String], targets:[Target]
    let sharedLines:Set<Int>
    let reference:[String:Int], summary:String, suggestion:Int?
    let orderedMatches:Int
    let differentBook:Bool
    /// A printed "1" can refer to a preface and again to the start of the body.
    /// An explicit type, a child entry, or an existing body target wins.
    static func prefacePage(_ lines:[String],map:PageAddressing)->Int? {
        guard map.book.usesPDGNumbering else {return nil}
        let pair=Array(lines.lazy.filter{!$0.trimmingCharacters(in:.whitespaces).isEmpty}.prefix(2))
        guard pair.count==2,pair.allSatisfy({!$0.hasPrefix("\t")}) else {return nil}
        let fields=pair.map{$0.components(separatedBy:"\t")}
        guard fields.allSatisfy({$0.count==2}),
              let n=Int(fields[0][1]),n>0,Int(fields[1][1])==n,
              let current=try? map.resolve(String(n)),let page=try? map.resolve("前言\(n)"),page<current,
              map.book.chapters.first?.pageIndex != current-1,
              fields[0][0].range(of:#"(?:序言|前言|自序|代序|译序|譯序|序)(?:[一二三四五六七八九十0-9]+|[ &　][\p{Han}·]{2,8})?$"#,options:.regularExpression) != nil else {return nil}
        return page
    }
    /// Disjoint title sets warrant a warning, never a claim of a wrong edition.
    /// Compare both scripts and disregard punctuation, whitespace and repeated titles.
    private static func disjoint(_ local:Set<String>,_ received:Set<String>)->Bool {
        guard local.count>=5,received.count>=5,local.isDisjoint(with:received) else {return false}
        let transform=StringTransform("Traditional-Simplified")
        func simplify(_ key:String)->String {key.applyingTransform(transform,reverse:false) ?? key}
        let names=Set(local.map(simplify))
        return !received.contains(where:{names.contains(simplify($0))})
    }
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
        var matches=0,scriptMatches=0,difference:Int?
        var shared=Set<Int>(),previous:(line:Int,depth:Int,page:Int)?
        for (i,line) in lines.enumerated() where !line.trimmingCharacters(in:.whitespaces).isEmpty {
            count+=1
            let level=line.prefix(while:{$0=="\t"}).count
            let fields=line.dropFirst(level).components(separatedBy:"\t")
            let title=fields[0].trimmingCharacters(in:.whitespaces)
            guard level<=prior+1,level<=32,!title.isEmpty,!title.contains("|"),fields.count<=2 else {throw ReaderFailure("第 \(i+1) 行的标题、层级或分隔符有误。")}
            let parent=previous
            prior=level
            previous=nil
            guard fields.count==2 else {
                if count<=book.chapters.count {
                    let row=book.chapters[count-1]
                    if row.pageIndex<0,row.unresolvedDAT==nil,row.level==level,row.title==title {
                        matches+=1;continue
                    }
                }
                if difference==nil {difference=i+1}
                continue
            }
            let token=fields[1].trimmingCharacters(in:.whitespaces)
            let physical:Int,address:(group:Int,number:Int)
            do {
                address=try PageAddressing.address(token)
                physical=try map.resolve(token)
            } catch {throw ReaderFailure("第 \(i+1) 行 "+error.localizedDescription)}
            // Compare in order. Do not fold duplicate titles, equal-page
            // parents and children, or different punctuation into one row.
            if count<=book.chapters.count {
                let row=book.chapters[count-1]
                let original=row.title.trimmingCharacters(in:.whitespacesAndNewlines)
                let sameTarget=row.pageIndex+1==physical && row.level==level
                let transform=StringTransform("Traditional-Simplified")
                if sameTarget,original==title {
                    matches+=1
                } else if sameTarget,let simplified=original.applyingTransform(transform,reverse:false),
                          simplified==title.applyingTransform(transform,reverse:false) {
                    scriptMatches+=1
                } else if difference==nil {difference=i+1}
            } else if difference==nil {difference=i+1}
            if let parent,level==parent.depth+1,physical==parent.page {shared.insert(parent.line)}
            previous=(i,level,physical)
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
        sharedLines=shared
        let frequency=Dictionary(grouping:targets,by:\.key)
        let pairs=targets.compactMap { target -> (Int,Int)? in
            guard !shared.contains(target.line),target.key.count>=2,frequency[target.key]?.count==1,let p=reference[target.key],p>0 else {return nil}
            return (target.physical,p)
        }
        let opening=Self.prefacePage(lines,map:map)
        let mismatch=Self.disjoint(Set(keys.filter{$0.count>=2}),Set(frequency.keys.filter{$0.count>=2}))
        self.differentBook=mismatch
        let shift=opening==nil && !mismatch ? Self.consensus(pairs):nil
        var message="已检查 \(count) 项 · 正文目标 \(targets.count) 项"
        if reverse>0 {message+=" · \(reverse) 处页序回退"}
        if mismatch {
            message="与本书原目录未找到相同标题，请核对是否同册。"+message
        } else if let page=opening {
            message="序言与正文同号，请核对序言是否应跳到物理第 \(page) 页。"+message
        } else if let shift {
            message+=" · \(pairs.count) 项同名，"+(shift==0 ? "跳页一致":"建议偏移 \(Self.signed(shift)) 页")
        } else if !targets.isEmpty && pairs.isEmpty {
            message+=reference.isEmpty ? " · 无原目录可比，请核对原页":" · 未匹配到唯一同名项，请确认册次"
        } else if !pairs.isEmpty {message+=" · \(pairs.count) 项同名，证据不足或偏移不一致"}
        self.orderedMatches=matches
        if !book.chapters.isEmpty {
            if scriptMatches>0 {message+=" · \(scriptMatches) 项繁简转换后同名、同层、同页"}
            if count != book.chapters.count {
                message+=" · 原目录 \(book.chapters.count) 项，条数不同，请核对册次及缺项"
            } else if let difference {
                message+=" · 逐项一致 \(matches)/\(count)，请从第 \(difference) 行核对题名、层级和跳页"
            } else if scriptMatches==0 {
                message+=" · 题名、层级、跳页逐项一致"
            }
        }
        if !shared.isEmpty {message+=" · 父子同页 \(shared.count) 项，建议核对上级标题"}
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
        let candidates=targets.filter { !sharedLines.contains($0.line) && $0.key.count>=4 && counts[$0.key]?.count==1 && seen.insert($0.physical).inserted }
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

/// Compare a downloaded outline with the open volume. Never infer that a
/// missing leaf within the numbered run belongs to a different volume.
struct VolumeReview {
    let text:String, details:[String], corrected:Int, outside:Int, structural:Int
    var summary:String { "跳页建议 \(corrected) 项 · 册外候选 \(outside) 项 · 层级差异 \(structural) 项" }
    init(_ source:String,book:BookArchive,base:Int=1) throws {
        guard !source.isEmpty,source.utf8.count<=2_097_152,(1...book.pages.count).contains(base) else {
            throw ReaderFailure("请核对目录及正文基准页。")
        }
        let map=PageAddressing(book,base:base)
        let numbers=book.usesPDGNumbering ? map.pages(in:5).map{book.pages[$0].number}:[]
        let low=numbers.min() ?? 1,high=numbers.max() ?? 0
        func folded(_ title:String)->String {
            // Converting a simplified context and its traditional spelling can
            // otherwise produce different forms of the same 著 in 论著.
            let transform=StringTransform("Traditional-Simplified")
            let first=title.applyingTransform(transform,reverse:false) ?? title
            return BookmarkReview.key(first.applyingTransform(transform,reverse:false) ?? first)
        }
        let originals=Dictionary(grouping:book.chapters,by:{folded($0.title)})
        let resolvedKeys=Set(originals.compactMap { key,entries in
            entries.contains(where:{$0.unresolvedDAT==nil && book.pages.indices.contains($0.pageIndex)}) ? key:nil
        })
        struct Row {
            let level:Int, title:String, key:String, token:String, line:String
        }
        var rows=[Row](),last = -1
        for line in source.components(separatedBy:.newlines) where !line.trimmingCharacters(in:.whitespaces).isEmpty {
            let depth=line.prefix(while:{$0=="\t"}).count
            let parts=line.dropFirst(depth).components(separatedBy:"\t")
            let name=parts[0].trimmingCharacters(in:.whitespaces)
            guard depth<=32,depth<=last+1,!name.isEmpty,!name.contains("|"),parts.count<=2,rows.count<10000 else {
                throw ReaderFailure("请先核对第 \(rows.count+1) 项标题和层级。")
            }
            rows.append(Row(level:depth,title:name,key:folded(name),token:parts.count==2 ? parts[1]:"",line:line))
            last=depth
        }
        let counts=Dictionary(grouping:rows.indices,by:{rows[$0].key})
        var matches=[Int:BookChapter](),anchors=Set<Int>()
        for (i,r) in rows.enumerated() {
            guard r.key.count>=2,counts[r.key]?.count==1,let group=originals[r.key],group.count==1,
                  let c=group.first,c.unresolvedDAT==nil,book.pages.indices.contains(c.pageIndex) else {continue}
            matches[i]=c
            if i+1<rows.count,rows[i+1].level==r.level+1,let page=try? map.resolve(r.token),
               (try? map.resolve(rows[i+1].token))==page {continue}
            if let n=Int(r.token),n>0,(try? map.resolve(r.token))==c.pageIndex+1 {anchors.insert(c.pageIndex)}
        }
        var edited=rows.map(\.line),removed=Set<Int>(),notes=[String](),fixes=0,diffs=0,inside=Set<Int>()
        let opening=BookmarkReview.prefacePage(edited,map:map)
        let frontLabels=["前言页":3,"目录页":4,"版权页":2,"书名页":1]
        var front=true
        for (i,row) in rows.enumerated() {
            let label=front ? frontLabels[row.key]:nil
            if label==nil {front=false}
            if let c=matches[i],row.level != c.level {
                diffs+=1
                notes.append("第 \(i+1) 项　\(row.title)　层级 \(row.level+1)／本书 \(c.level+1)，保留来稿层级")
            }
            guard let n=Int(row.token),n>0 else {continue}
            if low>1,n>=low,n<=high,(try? map.resolve(row.token)) != nil {inside.insert(n)}
            if let c=matches[i],anchors.count>=3 {
                let target=c.pageIndex+1
                if (try? map.resolve(row.token)) != target {
                    let token=map.token(target)
                    guard try map.resolve(token)==target else {throw ReaderFailure("同名目标不能唯一定位。")}
                    edited[i]=String(repeating:"\t",count:row.level)+row.title+"\t"+token
                    fixes+=1
                    notes.append("第 \(i+1) 项　\(row.title)　\(row.token) → \(token)（物理第 \(target) 页）")
                }
            } else if i==0,let target=opening,book.chapters.isEmpty || anchors.count>=3,
                      !resolvedKeys.contains(row.key),counts[row.key]?.count==1 {
                let token=map.token(target)
                guard try map.resolve(token)==target else {throw ReaderFailure("序言页无法唯一定位。")}
                edited[i]=row.title+"\t"+token
                fixes+=1
                notes.append("第 1 项　\(row.title)　\(row.token) → \(token)（物理第 \(target) 页，序言与正文同号，请核对原页）")
            } else if book.usesPDGNumbering,let group=label,anchors.count>=3,
                      !resolvedKeys.contains(row.key),counts[row.key]?.count==1,n==1,
                      let target=try? map.resolve(PageAddressing.targetToken(group:group,number:1)),
                      let firstBody=map.pages(in:5).first,target<=firstBody {
                let token=map.token(target)
                guard try map.resolve(token)==target else {throw ReaderFailure("附属页目标不唯一。")}
                edited[i]=String(repeating:"\t",count:row.level)+row.title+"\t"+token
                fixes+=1
                notes.append("第 \(i+1) 项　\(row.title)　\(row.token) → \(token)（物理第 \(target) 页，按页类推测）")
            } else if low>1,n<low,!resolvedKeys.contains(row.key) {
                removed.insert(i)
            }
        }
        // Only propose dropping a leading block preceding a non-first volume.
        // Preserve the ancestors of every surviving entry as untargeted groups.
        if inside.count<3 {removed.removeAll()}
        var seenBody=false,parents=[Int](),groups=Set<Int>()
        for (i,row) in rows.enumerated() {
            while parents.count>row.level {parents.removeLast()}
            if seenBody {removed.remove(i)}
            if let n=Int(row.token),n>=low,n<=high {seenBody=true}
            if !removed.contains(i) {
                for p in parents where removed.contains(p) {groups.insert(p)}
            }
            parents.append(i)
        }
        for i in removed.sorted() {
            let r=rows[i]
            let action=groups.contains(i) ? "保留上级标题，移除目标":"暂不纳入本册"
            notes.append("第 \(i+1) 项　\(r.title)　\(r.token) < 正文起页 \(low)，\(action)")
            if groups.contains(i) {edited[i]=String(repeating:"\t",count:r.level)+r.title}
        }
        let output=edited.indices.filter{!removed.contains($0) || groups.contains($0)}.map{edited[$0]}.joined(separator:"\n")
        if fixes>0 || !removed.isEmpty {_=try BookmarkReview(output,book:book,base:base)}
        text=output;details=notes;corrected=fixes;outside=removed.count;structural=diffs
    }
}

/// Explicit review action. Only a complete, ordered set of anchors can supply
/// levels. An ambiguous or repeated title never picks a target by position.
struct BookmarkReconciliation {
    let text:String
    let levels:Int
    let auxiliary:Int
    let offsets:Int,sections:Int
    let samples:[String]
    init(_ input:String,book:BookArchive,base:Int) throws {
        guard input.utf8.count<=2_097_152 else {throw ReaderFailure("目录超过 2 MB。")}
        let map=PageAddressing(book,base:base)
        let raw=input.components(separatedBy:.newlines).filter{!$0.trimmingCharacters(in:.whitespaces).isEmpty}
        guard !raw.isEmpty,raw.count<=10000 else {throw ReaderFailure("请先载入目录，最多支持一万条。")}
        struct Entry {let title:String,number:String,key:String,level:Int}
        func key(_ title:String)->String {
            let s=BookmarkReview.key(title)
            return s.applyingTransform(StringTransform("Traditional-Simplified"),reverse:false) ?? s
        }
        let rows=try raw.map { s -> Entry in
            let indent=s.prefix(while:{$0=="\t"}).count
            let fields=s.dropFirst(indent).components(separatedBy:"\t")
            guard fields.count<=2,indent<=32,!fields[0].isEmpty else {throw ReaderFailure("标题或分隔符有误，请先校对。")}
            return Entry(title:fields[0],number:fields.count==2 ? fields[1]:"",key:key(fields[0]),level:indent)
        }
        let chapters=book.chapters
        let byTitle=Dictionary(grouping:chapters.indices,by:{key(chapters[$0].title)})
        let frequencies=Dictionary(grouping:rows,by:\.key)
        let opening=BookmarkReview.prefacePage(raw,map:map)
        // Only supplement a missing type at the corresponding end of
        // the book when the physical section is present and unambiguous.
        let front=["封面":0,"封面页":0,"书名页":1,"扉页":1,"版权页":2,"前言页":3,"目录页":4,"前折页":8,"文前辅文":14]
        let back=["封底":7,"封底页":7,"后折页":9,"文后辅文":15,"附录页":6]
        let frontEnd=rows.firstIndex(where:{front[$0.key]==nil}) ?? 0
        let backStart=rows.lastIndex(where:{back[$0.key]==nil}).map{$0+1} ?? rows.count
        let body=map.pages(in:5)
        var tokens=rows.map(\.number),resolved=[Int](),examples=[String](),changed=0
        for (i,row) in rows.enumerated() {
            let token=row.number
            guard let n=Int(token),n>0,token.allSatisfy(\.isNumber),book.usesPDGNumbering else {continue}
            var candidate:Int?
            if let ids=byTitle[row.key],ids.count==1,frequencies[row.key]?.count==1 {
                let index=chapters[ids[0]].pageIndex
                if book.pages.indices.contains(index),book.pages[index].number==n {candidate=index+1}
            } else if i==0,byTitle[row.key]==nil,let opening {candidate=opening}
            else if byTitle[row.key]==nil,frequencies[row.key]?.count==1,row.level==0,
                    let group=i<frontEnd ? front[row.key] : (i>=backStart ? back[row.key]:nil),
                    let start=body.first,let end=body.last {
                let leaves=map.pages(in:group)
                let matches=leaves.filter{book.pages[$0].number==n}
                if matches.count==1,let index=matches.first,(i<frontEnd ? index<start:index>end) {
                    candidate=index+1
                }
            }
            guard let page=candidate,book.pages[page-1].key.group != 5 else {continue}
            let explicit=map.token(page)
            guard !explicit.hasPrefix("@"),(try? map.resolve(explicit))==page else {continue}
            tokens[i]=explicit;changed+=1
            if examples.count<5 {examples.append("第 \(i+1) 条 · \(row.title.prefix(23))　\(token) → \(explicit)（物理第 \(page) 页）")}
        }
        // Distinct offsets may occur across inserted plates and different
        // sections. Never extrapolate an offset onto an unmatched title.
        var corrected=0,ranges=0
        var run=[(index:Int,source:Int,destination:Int,reference:Int)]()
        func finishRun() {
            defer {run.removeAll(keepingCapacity:true)}
            guard let first=run.first,let last=run.last,first.source != first.destination,
                  Set(run.map(\.destination)).count>=3 else {return}
            let replacements=run.map {map.token($0.destination)}
            guard zip(run,replacements).allSatisfy({ pair in
                !pair.1.hasPrefix("@") && (try? map.resolve(pair.1))==pair.0.destination
            }) else {return}
            for (entry,replacement) in zip(run,replacements) {tokens[entry.index]=replacement}
            corrected+=run.count;ranges+=1
            if examples.count<6 {
                examples.append("第 \(first.index+1)—\(last.index+1) 项 · 物理页偏移 \(BookmarkReview.signed(first.destination-first.source))，按本书同名目标核对")
            }
        }
        if !book.hasUnreadableContents {
            for i in rows.indices {
                let row=rows[i]
                guard row.key.count>=2,frequencies[row.key]?.count==1,let ids=byTitle[row.key],ids.count==1,
                      let r=ids.first,chapters[r].unresolvedDAT==nil,let n=Int(tokens[i]),n>0,
                      tokens[i].utf8.allSatisfy({(48...57).contains($0)}),
                      let source=try? map.resolve(tokens[i]),book.pages.indices.contains(chapters[r].pageIndex) else {
                    finishRun();continue
                }
                if i+1<rows.count,rows[i+1].level==row.level+1,
                   (try? map.resolve(tokens[i+1]))==source {
                    finishRun();continue
                }
                let dest=chapters[r].pageIndex+1
                guard book.usesPDGNumbering ? book.pages[dest-1].key.group==5 : dest>=base else {
                    finishRun();continue
                }
                if let prior=run.last,prior.reference+1 != r || prior.source>source || dest-source != prior.destination-prior.source {
                    finishRun()
                }
                run.append((i,source,dest,r))
            }
            finishRun()
        }
        for token in tokens {resolved.append(token.isEmpty ? -1:((try? map.resolve(token)).map{$0-1} ?? -2))}
        // Repeated headings are safe only if the full ordered targets disambiguate them.
        let links=Set(rows.indices.map { rows[$0].key+"#"+String(resolved[$0]) })
        let useTree=links.count==rows.count && chapters.count==rows.count && !book.hasUnreadableContents && rows.indices.allSatisfy { i in
            let row=rows[i]
            return !row.key.isEmpty && key(chapters[i].title)==row.key && chapters[i].unresolvedDAT==nil &&
                resolved[i] == chapters[i].pageIndex && resolved[i] >= -1
        }
        var adjusted=0
        let draft=rows.enumerated().map { i,row -> String in
            let indent=useTree ? chapters[i].level:row.level
            if indent != row.level {adjusted+=1}
            return String(repeating:"\t",count:indent)+row.title+(tokens[i].isEmpty ? "":"\t"+tokens[i])
        }.joined(separator:"\n")
        if changed+adjusted+corrected>0 { _=try BookmarkReview(draft,book:book,base:base) }
        text=draft;levels=adjusted;auxiliary=changed;offsets=corrected;sections=ranges;samples=examples
    }
}
