import AppKit
import Vision
import PDFKit

/// The editing format is also the interchange with BookEditor. A title-only
/// node, two destinations on the same page, and an explicit @page all matter.
struct BookmarkDraft {
    struct Row {
        let range:NSRange
        let depth:Int
        let title:String
        let token:String
        let page:Int?
        let issue:String?
    }
    let rows:[Row]
    let issues:[Int]
    // A copied destination cannot be distinguished from a legitimate shared
    // heading by its number alone. Keep this a separate, nonblocking review.
    let parents:[Int]
    static func sharedParents(_ rows:[Row])->[Int] {
        rows.indices.filter { i in
            guard let page=rows[i].page else {return false}
            // A group can intervene between an assigned parent and the
            // first actual destination. Never cross a sibling or bad token.
            var j=i+1
            while j<rows.count,rows[j].depth>rows[i].depth {
                guard rows[j].depth<=rows[j-1].depth+1 else {return false}
                if let child=rows[j].page {return child==page}
                if !rows[j].token.isEmpty {return false}
                j+=1
            }
            return false
        }
    }
    init(_ text:String,book:BookArchive,base:Int) throws {
        guard text.utf8.count<=BookmarkStore.limit,(1...book.pages.count).contains(base) else {
            throw ReaderFailure("请核对正文首页和目录长度。")
        }
        let map=PageAddressing(book,base:base)
        var result=[Row](),problems=[Int]()
        let firstLines=Array(text.split(separator:"\n").prefix(2).map(String.init))
        let preface=BookmarkReview.prefacePage(firstLines,map:map)
        var previousDepth = -1,previousBody=0,offset=0
        for line in text.components(separatedBy:"\n") {
            let range=NSRange(location:offset,length:line.utf16.count)
            offset+=range.length+1
            if line.allSatisfy(\.isWhitespace) {continue}
            guard result.count<10000 else {throw ReaderFailure("目录超过一万项，请分册核对。")}
            let depth=line.prefix(while:{$0=="\t"}).count
            let parts=line.dropFirst(depth).components(separatedBy:"\t")
            let title=parts[0].trimmingCharacters(in:.whitespaces)
            let token=parts.count>1 ? parts[1].trimmingCharacters(in:.whitespaces):""
            var issue:String?,page:Int?
            if title.isEmpty || title.contains("|") || parts.count>2 {issue="标题或分隔符不正确"}
            else if depth>previousDepth+1 || depth>32 {issue="目录层级跳级"}
            else if !token.isEmpty {
                do {
                    let p=try map.resolve(token)
                    page=p
                    if result.isEmpty,let preface {issue="序言与正文同号，核对物理第 \(preface) 页"}
                    if try PageAddressing.address(token).group==5 {
                        if p<previousBody {issue="正文跳页回退"}
                        previousBody=p
                    }
                    if let prior=result.last,prior.title==title,prior.depth==depth,prior.page==page {
                        issue="相邻条目同名、同层、同页"
                    }
                } catch {issue=error.localizedDescription}
            }
            if issue != nil {problems.append(result.count)}
            result.append(Row(range:range,depth:depth,title:title,token:token,page:page,issue:issue))
            previousDepth=depth
        }
        rows=result;issues=problems;parents=Self.sharedParents(result)
    }
    func index(at caret:Int)->Int? {
        guard !rows.isEmpty else {return nil}
        var low=0,high=rows.count
        while low<high {
            let mid=(low+high)/2
            if rows[mid].range.location<=caret {low=mid+1} else {high=mid}
        }
        return max(0,low-1)
    }
    static func format(_ input:String,preserveStructure:Bool=false) throws ->String {
        guard input.utf8.count<=BookmarkStore.limit else {throw ReaderFailure("目录超过 2 MB。")}
        let lines=input.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n")
            .components(separatedBy:"\n").filter{!$0.allSatisfy(\.isWhitespace)}
        guard !lines.isEmpty,lines.count<=10000 else {throw ReaderFailure("请先获取或输入目录，最多支持一万项。")}
        // Preserve native targets and literal numbers in titles. Only explicit
        // leaders followed by a page number can supply a missing delimiter.
        let leader=try NSRegularExpression(pattern:#"^(.+?)[ \u3000]*[.．·•…⋯]{2,}[ \u3000]*([0-9０-９]+)$"#)
        let chapter=try NSRegularExpression(pattern:#"^第[ 　]*[零〇一二三四五六七八九十百千两兩0-9０-９]+[ 　]*([章节節])"#)
        var entries=[(depth:Int,title:String,target:String,marker:String)]()
        var flat=true
        for (i,line) in lines.enumerated() {
            let depth=line.prefix(while:{$0=="\t"}).count
            if depth>0 {flat=false}
            let fields=line.dropFirst(depth).components(separatedBy:"\t").map{$0.trimmingCharacters(in:.whitespaces)}
            var title=fields[0],target=fields.last ?? ""
            guard !title.isEmpty,depth<=32,!title.contains("|"),fields.dropFirst().dropLast().allSatisfy(\.isEmpty)
                else {throw ReaderFailure("第 \(i+1) 项的标题、层级或分隔符需要手工核对。")}
            if fields.count==1 {
                target=""
                let span=NSRange(location:0,length:title.utf16.count)
                if !preserveStructure,let m=leader.firstMatch(in:title,range:span) {
                    target=(title as NSString).substring(with:m.range(at:2))
                    title=(title as NSString).substring(with:m.range(at:1))
                }
            }
            if !target.isEmpty {target=PageAddressing.normalized(target)}
            let m=chapter.firstMatch(in:title,range:NSRange(location:0,length:title.utf16.count))
            let marker=m.map{(title as NSString).substring(with:$0.range(at:1))} ?? ""
            entries.append((depth,title,target,marker))
        }
        // Never infer over a native hierarchy or make an unmarked title a child.
        var inChapter=false
        return entries.map { row in
            var depth=row.depth
            if flat && !preserveStructure {
                if row.marker=="章" {inChapter=true}
                else if row.marker.isEmpty {inChapter=false}
                else if inChapter {depth=1}
            }
            return String(repeating:"\t",count:depth)+row.title+(row.target.isEmpty ? "":"\t"+row.target)
        }.joined(separator:"\n")
    }
}


extension BookmarkDraft {
    /// A display heading may be printed as a chapter number in the upper
    /// centre and an upright vertical title to one side. Both must match.
    static func verticalHeading(_ key:String,image:CGImage)->Bool {
        guard let range=key.range(of:#"^第[零〇一二三四五六七八九十百千两兩0-9]+[章节節卷篇编編部]"#,options:.regularExpression) else {return false}
        let name=String(key[range.upperBound...]),marker=String(key[range])
        guard name.count>=3 else {return false}
        let w=image.width,h=image.height
        func columns(_ source:CGImage)->[CGRect] {
            TextRecognition.verticalColumns(source,forced:true).filter {
                $0.width>=CGFloat(w)*0.023 && $0.height >= 2*$0.width && $0.height < CGFloat(h)*0.7
            }
        }
        let middle=CGRect(x:w/3,y:h/5,width:w/3,height:h/4)
        guard let crop=image.cropping(to:middle),
              columns(crop).prefix(4).contains(where:{ rect in
                  TextRecognition.headingInColumn(crop,column:rect).map(BookmarkReview.key)==marker
              }) else {return false}
        // Keep the physical right-to-left order. A subtitle can wrap onto the
        // next column. Tolerate one missing 的 only after the exact ordinal is
        // independently visible. Never edit the catalog wording.
        let bands=columns(image)
        let indices=Set(bands.indices.prefix(4)).union(bands.indices.suffix(4))
        var preceding:String?,lastIndex = -2
        for i in indices.sorted() {
            guard let title=TextRecognition.headingInColumn(image,column:bands[i]) else {continue}
            let value=BookmarkReview.key(title)
            if titleMatches(value,name) {return true}
            if let preceding,i==lastIndex+1,
               abs(bands[i].minY-bands[i-1].minY)<CGFloat(h)*0.08,
               abs(bands[i].midX-bands[i-1].midX)<CGFloat(w)*0.15,
               titleMatches(preceding+value,name) {return true}
            preceding=value;lastIndex=i
        }
        return false
    }
    static func titleMatches(_ value:String,_ title:String)->Bool {
        if value==title {return true}
        guard title.count>=8,value.count+1==title.count else {return false}
        return title.indices.contains { i in
            title[i]=="的" && title[..<i]+title[title.index(after:i)...]==value
        }
    }
    // Look for the parent's own heading, not the child's location minus one.
    // A second hit (running headers, repeated section names) vetoes a suggestion.
    func parentCandidate(_ index:Int,book:BookArchive)throws -> Int? {
        guard parents.contains(index),let end=rows[index].page,end>1 else {return nil}
        let key=BookmarkReview.key(rows[index].title)
        guard key.count>=3,rows.lazy.filter({BookmarkReview.key($0.title)==key}).prefix(2).count==1 else {return nil}
        let boundary=rows[..<index].reversed().lazy.compactMap(\.page).first(where:{$0 != end}) ?? 1
        let start=max(1,boundary,end-6)
        guard start<end else {return nil}
        func matches(_ lines:[String])->Bool {
            for i in lines.indices {
                if lines[i]==key {return true}
                if i+1<lines.count,lines[i]+lines[i+1]==key {return true}
            }
            return false
        }
        let pdf=book.url.pathExtension.lowercased()=="pdf" ? PDFDocument(url:book.url):nil
        var found:Int?
        for page in (start...end).reversed() {
            try Task.checkCancellation()
            let hit:Bool=try autoreleasepool {
                if let leaf=pdf?.page(at:page-1),let raw=leaf.string {
                    let lines=raw.components(separatedBy:.newlines).map(BookmarkReview.key).filter{!$0.isEmpty}
                    if matches(lines) {
                        if page==end {throw ReaderFailure("原目标页存在上级标题，保留同页跳转。")}
                        return lines.count<=12 && !lines.contains("目录") && !lines.contains("目錄")
                    }
                    if lines.count>=3 {return false}
                }
                let image=try book.pageImage(at:page-1,thumbnailLimit:1550)
                let req=VNRecognizeTextRequest()
                req.recognitionLanguages=["zh-Hans","zh-Hant","en-US"]
                req.recognitionLevel = .accurate
                try VNImageRequestHandler(cgImage:image).perform([req])
                let observations=req.results ?? []
                let labels=observations.compactMap{$0.topCandidates(1).first.map{BookmarkReview.key($0.string)}}
                // A full title on the original page vetoes any suggestion even
                // when Vision assigns a low score to display type.
                let direct=matches(labels)
                if page==end && direct {throw ReaderFailure("原目标页存在上级标题，保留同页跳转。")}
                guard observations.count<=12,!labels.contains("目录"),!labels.contains("目錄") else {return false}
                if direct {
                    let inside=observations.filter{$0.boundingBox.midY>0.16 && $0.boundingBox.midY<0.92}
                    return matches(inside.compactMap{$0.topCandidates(1).first.map{BookmarkReview.key($0.string)}})
                }
                if Self.verticalHeading(key,image:image) {
                    guard page != end else {
                        throw ReaderFailure("原目标页存在竖排上级标题，保留同页跳转。")
                    }
                    return true
                }
                return false
            }
            if hit {
                guard found==nil else {return nil}
                found=page
            }
        }
        return found
    }
}
