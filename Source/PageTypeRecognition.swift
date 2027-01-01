import AppKit
import PDFKit

struct PageTypeRecognition {
    var keys:[Int:PageKey]
    var findings:[PageFinding]
    var changed:Int
    static func plate(_ text:String)->(Int,Int)? {
        let number="([0-9"+ChinesePageNumber.characters+"]{1,12})"
        // Captions at the head of the page; never match references to a plate in prose.
        let lines=text.components(separatedBy:.newlines).prefix(4)
        for line in lines {
            let compact=line.filter{!$0.isWhitespace}
            guard let hit=BookMetadata.captures("^(彩色[图圖]版|彩版|彩插|[图圖]版)第?"+number+"(?:$|[：:、.（(]|[^0-9"+ChinesePageNumber.characters+"])",compact).first,
                  let n=ChinesePageNumber.parse(hit[1]).flatMap(Int.init),n>0,n<10000 else {continue}
            return (hit[0].hasPrefix("彩") ? 16:17,n)
        }
        return nil
    }
    static func heading(_ text:String)->Int? {
        let lines=text.components(separatedBy:.newlines).prefix(6).map{$0.filter{!$0.isWhitespace}}
        let opening=String(text.filter{!$0.isWhitespace}.prefix(3000))
        if opening.contains("图书在版编目") || opening.contains("圖書在版編目") || opening.contains("CIP）数据") || opening.contains("CIP)数据") {return 2}
        if zip(lines,lines.dropFirst()).contains(where:{["目录","目錄","目次"].contains($0+$1)}) {return 4}
        if zip(lines,lines.dropFirst()).contains(where:{["前言","序言","弁言","总序","總序"].contains($0+$1)}) {return 3}
        if lines.prefix(2).contains(where:{$0.hasSuffix("总序") || $0.hasSuffix("總序") || $0=="编辑前言" || $0=="編輯前言"}) {return 3}
        if lines.prefix(3).contains(where:{$0.count<=42 && $0.hasSuffix("序言") &&
            ($0.hasPrefix("—") || $0.hasSuffix("编序言") || $0.hasSuffix("編序言"))}) {return 3}
        for line in lines {
            if ["目录","目錄","目次","CONTENTS","Contents"].contains(line) {return 4}
            if ["前言","序","序言","总序","總序","弁言","自序","译者序","譯者序","译者前言","譯者前言","编者的话","編者的話","出版说明","出版說明","凡例","译序","譯序","引言"].contains(line) ||
                line.range(of:"^(序|译序|譯序)[一二三四五六七八九十0-9]+(?:$|[：:—])",options:.regularExpression) != nil {return 3}
            if ["编辑委员会","編輯委員會","编委会","編委會","出版资助","出版資助"].contains(line) {return 14}
            if ["出版社简介","出版社簡介","新书推荐","新書推薦","本社新书","本社新書","丛书书目","叢書書目","相关书目","相關書目"].contains(line) {return 15}
        }
        let leaders=text.components(separatedBy:.newlines).filter { line in
            line.range(of:#"[.…⋯·•・]{3,}"#,options:.regularExpression) != nil
        }
        let rowCount=text.components(separatedBy:.newlines).filter{$0.count<8 && PageInspection.folio($0,isolated:true) != nil}.count
        if leaders.count>=4 || ((leaders.count>=2 || rowCount>=3 || text.components(separatedBy:.newlines).count>=18) && lines.prefix(3).contains(where:{["目永","日录","日錄","日永"].contains($0)})) {return 4}
        return nil
    }
    /// Read only the narrow printed folio margins. Running titles may contain
    /// numerals; require consecutive supporting reads before using a value.
    static func nativeFolio(_ page:PDFPage)->Int? {
        if PageInspection.unpositionedFolio(page) {return PageInspection.supportedTail(page)}
        let r=page.bounds(for:.cropBox),h=r.height*0.09
        guard h>0 else {return nil}
        let bands=[CGRect(x:r.minX,y:r.minY,width:r.width,height:h),CGRect(x:r.minX,y:r.maxY-h,width:r.width,height:h)]
        let nums=Set(bands.flatMap { band in
            (page.selection(for:band)?.string ?? "").components(separatedBy:.newlines).compactMap{PageInspection.folio($0)}
        })
        if nums.count==1 {return nums.first}
        // Vertical running titles sometimes carry an isolated number midway
        // down the outer margin. Exclude single Han characters from the title.
        let width=r.width*0.125
        var side=Set<Int>()
        for x in [r.minX,r.maxX-width] {
            let band=CGRect(x:x,y:r.minY,width:width,height:r.height)
            let lines=(page.selection(for:band)?.string ?? "").components(separatedBy:.newlines)
            for line in lines {
                let token=line.precomposedStringWithCompatibilityMapping.trimmingCharacters(in:.whitespaces)
                guard token.count<=8,token.utf8.contains(where:{(48...57).contains($0)}),
                      let n=PageInspection.folio(token,isolated:true),n<10000 else {continue}
                side.insert(n)
            }
        }
        if side.count==1 && (nums.isEmpty || nums.isSuperset(of:side)) {return side.first}
        guard side.isEmpty,nums.isEmpty else {return nil}
        // Some running heads sit below the usual trim margin. Only accept
        // an isolated number here, never an incidental number inside a title.
        let edge=r.height*0.13
        let extended=Set([r.minY,r.maxY-edge].flatMap { y in
            let rect=CGRect(x:r.minX,y:y,width:r.width,height:edge)
            return (page.selection(for:rect)?.string ?? "").components(separatedBy:.newlines).compactMap { line -> Int? in
                let token=line.precomposedStringWithCompatibilityMapping.trimmingCharacters(in:.whitespaces)
                guard !token.isEmpty,token.count<=4,token.utf8.allSatisfy({(48...57).contains($0)}) else {return nil}
                return PageInspection.folio(token,isolated:true)
            }
        })
        return extended.count==1 ? extended.first:nil
    }
    struct BodyAlignment {
        var numbered=[Int:Int]()
        var inserts=Set<Int>()
        var review=Set<Int>()
    }
    static func alignBody(count:Int,observations:[Int:Int])->BodyAlignment {
        var result=BodyAlignment()
        guard count>0 else {return result}
        let supported=observations.keys.sorted().filter { i in
            guard let n=observations[i],n>0,n<10000 else {return false}
            return [-3,-2,-1,1,2,3].contains { delta in
                guard let other=observations[i+delta] else {return false}
                let step=(other-n)*(delta>0 ? 1:-1)
                return step>0 && step<=abs(delta)
            }
        }
        guard supported.count>=4,let first=supported.first,first<=5,
              let firstNumber=observations[first],firstNumber<=first+1 else {return result}
        var anchors=[(-1,0)]
        for i in supported {
            let n=observations[i]!,last=anchors.last!
            if n>last.1,n-last.1<=i-last.0+24 {anchors.append((i,n))}
        }
        guard anchors.count>=5 else {return result}
        for (left,right) in zip(anchors,anchors.dropFirst()) {
            let distance=right.0-left.0,span=right.1-left.1
            let interior=Array((left.0+1)..<right.0)
            var extras=Set<Int>()
            if span<distance {
                let candidates=interior.sorted { a,b in
                    let ea=observations[a]==nil,eb=observations[b]==nil
                    return ea==eb ? a<b:ea
                }
                extras=Set(candidates.prefix(distance-span))
                result.inserts.formUnion(extras)
                result.review.formUnion(interior)
            } else if span>distance {
                result.review.insert(right.0);result.review.formUnion(interior)
            } else if distance>12 {
                result.review.insert(left.0+1)
            }
            var n=left.1
            for i in interior where !extras.contains(i) {n+=1;result.numbered[i]=n}
            result.numbered[right.0]=right.1
        }
        if let last=anchors.last,last.0+1<count {
            result.review.insert(last.0+1)
            for i in last.0+1..<count {result.numbered[i]=last.1+i-last.0}
        }
        return result
    }
    static func scan(_ book:BookArchive,cancelled:()->Bool={false},progress:(Int)->Void={_ in}) throws -> Self {
        let count=book.pages.count
        var groups=book.pages.map{$0.key.group},numbers=book.pages.map(\.number)
        // Saving or merging a PDF can leave an identity map with no categories.
        let originallyTyped=book.usesPDGNumbering && (!(book.isZip || book.loose?.kind=="pdf") ||
            book.pages.enumerated().contains(where:{$0.element.key.group != 5 || $0.element.number != $0.offset+1}))
        var scan=ScannedPageEvidence()
        let raster=(book.isZip || book.loose?.kind=="pdf") && count>=6 &&
            [count/4,count/2,count*3/4].filter { i in
                ((try? book.vectorPage(at:i))?.string?.filter(\.isLetter).count ?? 0)<8
            }.count>=2
        let needsEvidence=raster && (!originallyTyped || book.isZip)
        var text=[Int:String](),findings=[PageFinding](),uncertain=[Int:String](),reasons=[Int:String](),explicit=Set<Int>()
        func read(_ i:Int,ocr:Bool) throws -> String {
            if cancelled(){throw CancellationError()}
            if let saved=text[i],!saved.isEmpty || !ocr {return saved}
            progress(i+1)
            let native=(try? book.vectorPage(at:i))?.string ?? ""
            var value=native
            if ocr && native.filter(\.isLetter).count<8,
               let image=try? book.pageImage(at:i,thumbnailLimit:1800),
               let lines=try? TextRecognition.request(image,options:.init(language:"auto",layout:"horizontal")) {
                if needsEvidence {
                    if scan.layout[i]==nil {scan.layout[i] = .init(image,checkCover:i<3 || i>=count-3)}
                    if scan.folios[i]==nil,let n=PageInspection.printedNumber(lines) {scan.folios[i]=n}
                }
                value=lines.filter{$0.confidence >= (needsEvidence ? 0.25:0.75)}.sorted{$0.box.midY>$1.box.midY}.map(\.text).joined(separator:"\n")
            }
            text[i]=value
            return value
        }
        func assign(_ i:Int,_ g:Int,_ reason:String,_ review:Bool=false) {
            groups[i]=g;reasons[i]=reason
            if review {uncertain[i]=reason}
        }
        // A partial publisher map may contain Roman or alphabetic labels.
        // Preserve recognized explicit labels in the review draft and flag the rest.
        if !originallyTyped,book.loose?.kind=="pdf" {
            let labels=try (0..<count).map { i -> String in
                if cancelled(){throw CancellationError()}
                return (try? book.vectorPage(at:i))?.label ?? ""
            }
            let parsed=PublisherPageLabels.classified(labels)
            if parsed.contains(where:{$0.map{$0.0 != 5} ?? false}) {
                for (i,label) in parsed.enumerated() {
                    if let (g,n)=label {
                        if g != 5 {assign(i,g,"出版方页面标签")}
                        if let n {numbers[i]=n;explicit.insert(i)}
                    } else {uncertain[i]="原页面标签无法直接归类，请核对"}
                }
            }
        }
        if needsEvidence,explicit.isEmpty {
            try scan.collect(book,cancelled:cancelled,progress:progress)
        }
        // A text layer in the body says nothing about jacket artwork or title
        // fonts. Sample just the edges, not a second full scan of a vector PDF.
        let vectorEdges=book.loose?.kind=="pdf" && count>=6 && !raster && !originallyTyped
        if vectorEdges {
            // Long preliminary sections often restart numbering several times.
            // Read text margins only, without rendering the entire document.
            let edges=Set(0..<min(128,count)).union(max(0,count-15)..<count)
            for i in edges.sorted() {
                if cancelled(){throw CancellationError()}
                autoreleasepool {
                    if let page=try? book.vectorPage(at:i) {scan.folios[i]=nativeFolio(page)}
                    if (i<6 || i>=count-3),!explicit.contains(i),
                       let image=try? book.pageImage(at:i,thumbnailLimit:1200) {
                        scan.layout[i] = .init(image,checkCover:i==0 || i>=count-2)
                    }
                }
            }
        }
        // Exact structural outline entries can establish page type, not the extent of the section.
        for chapter in book.chapters where chapter.level<=2 && (0..<count).contains(chapter.pageIndex) {
            let label=String(chapter.title.unicodeScalars.filter{!CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0)})
            let known: Int? = {
                if vectorEdges,!scan.protected(chapter.pageIndex) {
                    switch label.lowercased() {
                    case "frontcover","cover":if chapter.pageIndex==0 {return 0}
                    case "titlepage","title","half-title","halftitle":if chapter.pageIndex<10 {return 1}
                    case "copyright","copyrightpage":if chapter.pageIndex<10 || chapter.pageIndex>=count-5 {return 2}
                    case "backcover":if chapter.pageIndex==count-1 {return 7}
                    default:break
                    }
                }
                if ["插图目录","插圖目錄","图版目录","圖版目錄","彩版目录","彩版目錄","表格目录","表格目錄","Contents","CONTENTS"].contains(label) {return 4}
                if ["本书获誉","本書獲譽","作者简介","作者簡介","译者简介","譯者簡介"].contains(label) {return chapter.pageIndex>count/2 ? 15:14}
                if ["插图","插圖","插页","插頁","卷首插图","卷首插圖"].contains(label),chapter.pageIndex<min(count/2,22),!scan.protected(chapter.pageIndex) {return 10}
                if chapter.pageIndex>count/2 && (["出版社简介","出版社簡介","新书推荐","新書推薦","丛书书目","叢書書目"].contains(label) ||
                    label.hasSuffix("已出版书目") || label.hasSuffix("已出版書目")) {return 15}
                if label.hasSuffix("编辑委员会") || label.hasSuffix("編輯委員會") {return 14}
                if label=="自序" || label.hasSuffix("丛书序") || label.hasSuffix("總序") || label.hasSuffix("总序") || label.hasSuffix("谢辞") || label.hasSuffix("謝辭") {return 3}
                if label.range(of:"^(序|前言|译序|譯序)[一二三四五六七八九十0-9]+(?:$|[：:—])",options:.regularExpression) != nil {return 3}
                if let (g,n)=PublisherPageLabels.parse(label),n==nil,![5,10,16,17].contains(g),
                   label.unicodeScalars.contains(where:{$0.value>127}) {return g}
                return nil
            }()
            if let g=known,(!originallyTyped || groups[chapter.pageIndex]==5 || ([18,19].contains(g) && groups[chapter.pageIndex]==10)),!explicit.contains(chapter.pageIndex) {
                if g==6 && groups[chapter.pageIndex]==5 {
                    uncertain[chapter.pageIndex]="原目录为附录，须核对是否沿用正文页号"
                } else {
                    assign(chapter.pageIndex,g,"原目录明确标注类型")
                }
            } else if !originallyTyped {
                if label=="正文" {reasons[chapter.pageIndex]="原目录正文"}
                else if ["前编","上编","第一编","第一篇"].contains(label) {reasons[chapter.pageIndex]="正文篇章候选"}
                else if label.range(of:"^(第[一二三四五六七八九十百0-9]+[章编編篇]|绪言|緒言|绪论|緒論|序章|导论|導論|引论|引論|导言|導言|楔子|概述|[1-9][0-9]{0,2}[一-鿿])",options:.regularExpression) != nil {
                    reasons[chapter.pageIndex]="正文篇章候选"
                }
            }
        }
        let sectionStarts=Array(Set(book.chapters.filter{$0.level==0 && (0..<count).contains($0.pageIndex)}.map(\.pageIndex))).sorted()
        for (start,end) in zip(sectionStarts,sectionStarts.dropFirst()) where end-start<=128 && start<min(100,count/2+1) {
            let group=groups[start]
            if [18,19].contains(group),reasons[start]=="原目录明确标注类型" {
                for i in start+1..<end where [5,10].contains(groups[i]) && !explicit.contains(i) {
                    assign(i,group,"文前独立图版目录段落范围",true)
                }
            }
            if !originallyTyped,[8,14].contains(group),reasons[start]=="原目录明确标注类型",end-start<=12 {
                for i in start+1..<end where groups[i]==5 && !explicit.contains(i) {
                    if group==8 && !scan.narrow(i) {
                        // A flap bookmark marks one leaf, not all pages up to the title.
                        continue
                    }
                    assign(i,group,"原目录前折页或辅文段落范围",true)
                }
            }
        }
        let preliminary=(needsEvidence || vectorEdges) ? ScannedPageEvidence.bodyStart(scan.folios,after:-1,count:count):nil
        // A run confined to a preface is insufficient evidence for a long book.
        let vectorStart=vectorEdges && explicit.isEmpty ? preliminary.flatMap { start -> Int? in
            let rows=scan.folios.filter{$0.key+1-$0.value==start}
            guard let end=rows.keys.max(),end-start>=min(18,count/3),
                  rows.count>=6 || count<24 else {return nil}
            return start
        } : nil
        let provisional=needsEvidence ? preliminary:vectorStart
        // A chapter called “前言” or “目录” can itself be printed within
        // the numbered text. Check the local sequence before excluding it.
        if let start=provisional,!originallyTyped,explicit.isEmpty {
            var remaining=48
            for i in start..<count where [3,4,14].contains(groups[i]) && reasons[i]=="原目录明确标注类型" {
                for j in max(start,i-5)...min(count-1,i+5) where remaining>0 && !scan.attempts.contains(j) {
                    try scan.sample(book,j,cancelled:cancelled,progress:progress)
                    remaining-=1
                }
                if scan.continuousBody(at:i,start:start) {
                    assign(i,5,"目录标题与连续印刷页号有冲突，暂保留正文编号",true)
                }
            }
        }
        let front=Array(0..<min(count,max(22,vectorStart ?? 0)))
        for i in front {
            let readFront = i<min(provisional ?? 22,22) || (originallyTyped && groups[i] != 5)
            let value=try autoreleasepool {try read(i,ocr:needsEvidence ? readFront : i<12)}
            if needsEvidence,groups[i]==5 {
                if originallyTyped,scan.protected(i),scan.folios[i]==numbers[i] {continue}
                if !originallyTyped,let provisional,i>=provisional {continue}
            }
            if vectorEdges,groups[i]==5 {
                if let start=vectorStart,i>=start {continue}
                if scan.protected(i),vectorStart==nil {continue}
            }
            if reasons[i] != "原目录明确标注类型",let g=heading(value),[2,3,4,14].contains(g),
               (!originallyTyped || groups[i]==5 || (g==14 && groups[i]==3)),!explicit.contains(i) {
                assign(i,g,"页首文字识别",g != 2)
            }
        }
        let firstBody=book.chapters.filter{reasons[$0.pageIndex]=="原目录正文" || reasons[$0.pageIndex]=="正文篇章候选"}.map(\.pageIndex).min()
        let limit=min(provisional ?? count,firstBody ?? count,count/2+1)
        func printed(_ i:Int)->Bool {
            scan.protected(i) || (book.loose?.kind=="pdf" && (try? book.vectorPage(at:i)).flatMap{nativeFolio($0)} != nil)
        }
        for i in front where i<limit && [3,5].contains(groups[i]) && !explicit.contains(i) && reasons[i]==nil {
                guard !printed(i) else {continue}
                let value=text[i] ?? ""
                if groups[i]==5,i<10,ScannedPageEvidence.imprint(value) {assign(i,2,"出版印刷信息",true)}
                else if ScannedPageEvidence.matter(value,front:true) {assign(i,14,"作者介绍、编委或资助信息",true)}
        }
        if needsEvidence,explicit.isEmpty {
            for i in [1,count-1,count-2] where groups[i]==5 && scan.layout[i]?.barcode==true && !scan.protected(i) {
                if !groups.contains(7) {assign(i,7,"识别到图书条码，疑似封底",true)}
            }
        }
        if vectorEdges {
            // An unnumbered first leaf immediately before the imprint is
            // often a title page in a print PDF with no jacket.
            if count>2,groups[1]==2,groups[0]==5,!groups.contains(1),
               !explicit.contains(0),!scan.protected(0),limit>0,
               let layout=scan.layout[0],!layout.blank,!layout.picture,layout.colorFraction<0.08,
               (text[0] ?? "").count<220 {
                assign(0,1,"版权页之前的独立短题名页，须核对是否另有封面",true)
            }
            // Prefer the inner title, even when only the cover text matches
            // the filename exactly. An embedded font can return garbled text.
            func available(_ i:Int)->Bool {
                i<limit && !explicit.contains(i) && groups[i]==5 && reasons[i]==nil &&
                !scan.protected(i) && scan.layout[i]?.blank==false
            }
            if let c=groups.firstIndex(of:2),c>1,c<=6,c<limit {
                let inner=c-1
                let t=(text[inner] ?? "").filter{!$0.isWhitespace}
                let short=(3...180).contains(t.count) && !scan.narrow(inner)
                let publisher=["出版社","書局","书局","書店","书店","印書館","印书馆"].contains{t.contains($0)}
                if !groups.contains(1),available(inner),short,
                   publisher || (c==2 && (available(0) || groups[0]==0 || (text[0] ?? "").count<200 && scan.layout[0]?.blank==false)) {
                    assign(inner,1,"版权页前的短题名页，须核对扉页",true)
                }
            }
        }
        if !originallyTyped,!groups.contains(1),let copyright=groups.firstIndex(of:2),copyright<14 {
            let name=book.metadata["书名"] ?? BatchNaming.filenameValues(book.url)["书名"] ?? ""
            let title=PageInspection.normalized(name)
            if title.count>=4 {
                let candidates=(0..<copyright).filter { i in
                    let value=PageInspection.normalized(text[i] ?? "")
                    return value.contains(title) && groups[i]==5 && !explicit.contains(i) && (!vectorEdges || (i<limit && !scan.protected(i) && value.count<380))
                }
                if let last=candidates.last,last>0 || (!needsEvidence && (!vectorEdges || copyright==1)) {
                    assign(last,1,"版权页之前的题名",true)
                    if candidates.count>=2,candidates.first==0,last>0 {
                        assign(0,0,"首页与扉页题名重复",true)
                    }
                }
            }
        }
        // A repeated short title and author before a confirmed imprint can
        // outweigh a running head numbered as part of the preliminary section.
        if vectorEdges,count>=4,groups[2]==2,groups[1]==5,!groups.contains(1),
           !explicit.contains(1),reasons[1]==nil,!scan.narrow(1),
           let start=vectorStart,start>2 {
            let jacket=PageInspection.normalized(text[0] ?? "")
            let inner=PageInspection.normalized(text[1] ?? "")
            if (6...150).contains(jacket.count),(6...180).contains(inner.count),
               inner.contains(String(jacket.prefix(6))) {
                assign(1,1,"封面与版权页之间的重复题名，疑似扉页",true)
            }
        }
        // A secondary index sometimes has a placeholder destination on page one.
        // Require independent inner title and copyright evidence before distrusting it.
        if vectorEdges,groups[0]==4,reasons[0]=="原目录明确标注类型",!explicit.contains(0),
           !scan.protected(0),!groups.contains(0),scan.layout[0]?.blank==false,
           let title=groups.firstIndex(of:1),title>0,title<min(6,count-1),groups[title+1]==2,
           let first=text[0],heading(first)==nil,first.count<220,
           let inner=text[title],PageInspection.normalized(first).count>=6 {
            let a=PageInspection.normalized(first),b=PageInspection.normalized(inner)
            if b.contains(String(a.prefix(6))) {
                assign(0,0,"首页题名与扉页一致，但原目录项跳至首页，疑似封面",true)
            }
        }
        if vectorEdges,groups[0]==5,!groups.contains(0),!explicit.contains(0),
           !scan.protected(0),reasons[0]==nil,limit>0,let l=scan.layout[0],!l.blank {
            let short=(text[0] ?? "").filter{!$0.isWhitespace}.count<220
            let inner=groups.dropFirst().prefix(6)
            if short && (inner.contains(1) || (inner.contains(2) && (l.picture || l.colorFraction>0.2))) {
                assign(0,0,"首页版式与内页扉页或版权信息相符，疑似封面",true)
            }
        }
        if needsEvidence,explicit.isEmpty {
            let copyright=groups.firstIndex(of:2)
            if !originallyTyped,let c=copyright,c>1,c<12,!groups.contains(1),groups[c-1]==5,
               !scan.narrow(c-1),scan.layout[c-1] != nil {
                let t=text[c-1] ?? ""
                if t.count<380 && ((!scan.protected(c-1) && (c==2 || (groups[c-2]==14 && t.count<100))) || t.contains("出版") || t.contains("書局") || t.contains("书局") || t.contains("印书馆") || t.contains("印書館") || t.contains("書店") || t.contains("书店")) {
                    assign(c-1,1,"版权页前的短题名和出版单位",true)
                }
            }
            if !originallyTyped,groups[0]==5,let start=provisional,start>=3,
               (scan.layout[0]?.colorFraction ?? 0)>0.2 || scan.layout[0]?.picture==true,
               groups.prefix(start).contains(4) {
                assign(0,0,"目录前的整幅书衣图像，疑似封面",true)
                if (scan.layout[1]?.colorFraction ?? 0)>0.75,groups[1]==5,!groups.contains(7) {
                    assign(1,7,"封面后紧邻的整幅彩色书衣，疑似封底",true)
                }
            }
            if !originallyTyped,copyright==1,groups[2]==5,!groups.contains(1),scan.layout[2]?.picture != true,let t=text[2],t.count<150,t.count>2 {
                assign(2,1,"版权页后的短题名，疑似书名页",true)
            }
            if !originallyTyped,!groups.contains(1),groups[1]==7,groups[2]==5,let t=text[2],t.count<180,t.count>4,!scan.protected(2) {
                assign(2,1,"成对封面封底后的短题名",true)
            }
            if !originallyTyped,groups[0]==5,
               !scan.protected(0),scan.layout[0]?.blank==false,
               (groups.prefix(10).contains(2) || groups.prefix(8).contains(1) || groups[1]==7) {
                assign(0,0,"首页与内页出版信息相互印证，疑似封面",true)
            }
            // Some older archives use cov000/cov001 and bac001/cov002
            // for the two covers and the matching inner flaps.
            let last=count-1
            if book.isZip,groups[0]==0,groups[1]==0,groups[2]==1,
               groups[last]==7,groups[last-1]==7,numbers[0]==0,numbers[1]==1,
               numbers[last-1]==1,numbers[last]==2,scan.layout[last]?.barcode==true {
                assign(1,8,"成对内外封面编码，疑似前折页",true)
                assign(last-1,9,"成对内外封面编码，疑似后折页",true)
            }
            // Some scans include a short separate leaflet after the back cover.
            // A barcode alone cannot displace numbered pages or a copyright leaf.
            if !originallyTyped,groups[0]==0,!groups.contains(7),count>20,
               let cover=(count-8..<last-1).last(where:{scan.layout[$0]?.barcode==true}),
               groups[cover]==5,(scan.layout[cover]?.colorFraction ?? 0)>0.25,
               (cover...last).allSatisfy({groups[$0]==5 && !scan.protected($0)}),
               (cover+1...last).contains(where:{(scan.layout[$0]?.aspect ?? 0)>(scan.typical ?? 1)*1.55}) {
                assign(cover,7,"彩色书衣与图书条码，后有附送资料，疑似封底",true)
                for j in cover+1...last {
                    assign(j,15,"封底后附送的未编号资料，宽幅页请核对是否需切分",true)
                }
            }
            if !originallyTyped,groups[0]==0,groups[last]==5,!groups.contains(7),
               !scan.protected(last),let l=scan.layout[last],l.colorFraction>0.52,
               (text[last] ?? "").count<160 {
                assign(last,7,"书末整幅彩色书衣，疑似封底",true)
            }
            if groups[0]==0,[5,14].contains(groups[1]),scan.narrow(1),!scan.protected(1),scan.layout[1]?.blank==false {
                assign(1,8,"封面后紧邻的窄幅页，疑似前折页",true)
            }
        }
        // If the publisher identifies the title page, unclassified pages between
        // the front flap and title belong to the group requiring review.
        if let title=groups.firstIndex(of:1),title<22 {
            let flap=groups[..<title].lastIndex(of:8) ?? groups[..<title].lastIndex(of:0) ?? -1
            if flap>=0 && flap+1<title {
                for i in (flap+1)..<title where (groups[i]==5 || groups[i]==3) && !explicit.contains(i) && !scan.protected(i) {
                    assign(i,14,"前折页或封面与扉页之间",true)
                }
            }
        }
        // A short front illustration may stand alone, with or without a
        // contents page. Bound visual inference by a known front section and
        // inspect only the opening pages. Never classify from sparse text alone.
        let boundary=front.first { [3,4].contains(groups[$0]) && reasons[$0] != nil && $0>1 }
        let stop=min(22,limit,groups.firstIndex(of:4) ?? count)
        var run=[Int]()
        func finishRun() {
            defer {run.removeAll()}
            guard !run.isEmpty else {return}
            let color=run.filter{(scan.layout[$0]?.colorFraction ?? 0)>0.08}.count
            let section=run.count>=2 && (color>=2 || run.contains{scan.layout[$0]?.picture==true})
            for j in run {
                let caption=(text[j] ?? "").filter{!$0.isWhitespace}
                if let (g,_)=plate(text[j] ?? "") {
                    assign(j,g==16 ? 18:19,"文前独立图版题注，请核对编号",true)
                } else if section {
                    assign(j,color*2>=run.count ? 18:19,"文前连续图像和短题注，疑似彩插或图版",true)
                } else if scan.layout[j]?.picture==true || caption.range(of:#"^(插[图圖页頁]|卷首[图圖]|[图圖][一二三四五六七八九十0-9])|[画畫肖]像$|复原图|復原圖"#,options:.regularExpression) != nil {
                    assign(j,10,"文前单幅插图，须核对是否占页号",true)
                }
            }
        }
        if stop>1 {
            for i in 1..<stop {
                let value=text[i] ?? ""
                let artCaption=value.range(of:#"复原图|復原圖|复原绘图|复原示意图|卷首[图圖]|肖像|[画畫]像|插[图圖]|[圖图]版"#,options:.regularExpression) != nil
                guard [3,5,14].contains(groups[i]),!explicit.contains(i),
                      reasons[i]==nil || reasons[i]=="前折页或封面与扉页之间",
                      value.count<(artCaption ? 210:95),!scan.narrow(i),(!printed(i) || (artCaption && !scan.protected(i) && groups.prefix(i).contains(2))),
                      boundary.map({i<$0})==true || provisional != nil || firstBody != nil ||
                      (originallyTyped && groups[i] != 5) || plate(value) != nil else {finishRun();continue}
                if scan.layout[i]==nil,let image=try? book.pageImage(at:i,thumbnailLimit:480) {
                    scan.layout[i] = .init(image,checkCover:false)
                }
                // A single-colour flyleaf between jacket and title often has
                // a small series logo. Colour coverage alone is not a plate.
                if reasons[i]=="前折页或封面与扉页之间",scan.layout[i]?.uniformTint==true,
                   !artCaption,plate(value)==nil,value.filter({$0.isLetter}).count<20 {
                    finishRun();continue
                }
                if scan.layout[i]?.illustrated==true || (scan.layout[i]?.colorFraction ?? 0)>0.08 ||
                    artCaption || plate(value) != nil ||
                    value.range(of:#"^\s*(?:卷首插[图圖]|插[图圖页頁])\s*$"#,options:.regularExpression) != nil {
                    run.append(i)
                } else {finishRun()}
            }
            finishRun()
        }
        // Locate a consecutive run of independent plate captions at the end.
        // For scanned books read the end first, then continue backwards only
        // when a plate run is detected. No bulk OCR of the numbered body.
        var plates=[Int:(Int,Int)](),misses=0,found=false
        let lower=max(needsEvidence ? count/2:0,count-max(24,min(500,count/2)))
        for i in (lower..<count).reversed() {
            let original=groups[i]
            if original==7 || original==9 {continue}
            if needsEvidence,!found,count-i>5,scan.protected(i),scan.protected(i+1) {break}
            let value=try autoreleasepool {try read(i,ocr:count-i<=20 || (found && count-i<=180))}
            let printedBody = scan.protected(i) || (originallyTyped && original==5 && (try? book.vectorPage(at:i)).flatMap{nativeFolio($0)}==numbers[i])
            if let entry=plate(value),!printedBody {plates[i]=entry;found=true;misses=0}
            else {
                misses+=1
                if i>=count/2,!printedBody,groups[i]==5,!explicit.contains(i),reasons[i]==nil,
                   heading(value)==15 || ScannedPageEvidence.matter(value,front:false),
                   heading(value) != 2,!printed(i) {assign(i,15,"文后书目、广告或作者及出版社介绍",true)}
                if found && misses>=4 {break}
                if !found && count-i>=24 {break}
            }
        }
        // Require two adjacent captions with the same sequence. Isolated
        // plates, missing numbers and ambiguous tails are queued for review.
        let observed=plates.keys.sorted()
        var inferred=Set<Int>()
        for (a,b) in zip(observed,observed.dropFirst()) where b>a+1 && b-a<=14 {
            let left=plates[a]!,right=plates[b]!
            if left.0==right.0,right.1-left.1==b-a,
               (a+1..<b).allSatisfy({[5,10,left.0].contains(groups[$0])}) {
                for i in (a+1)..<b {plates[i]=(left.0,left.1+i-a);inferred.insert(i)}
            }
        }
        let ordered=plates.keys.sorted()
        let duplicate=Dictionary(grouping:ordered,by:{ i in plates[i]!.0*10000+plates[i]!.1 })
        for i in ordered {
            let (g,n)=plates[i]!
            let adjacent = [i-1,i+1].contains { j in
                guard let p=plates[j] else {return false}
                return p.0==g && p.1==n+j-i
            }
            if adjacent && !explicit.contains(i) && !scan.protected(i) && duplicate[g*10000+n]?.count==1 && [5,10,16,17].contains(groups[i]) {
                assign(i,g,inferred.contains(i) ? "由前后连续图版序号推定":"独立文后图版序号",inferred.contains(i));numbers[i]=n
            } else {uncertain[i]="独立图版序号不连续，建议核对原页"}
        }
        if count>1,!originallyTyped {
            let last=count-1,lastText=try read(last,ocr:true).filter{!$0.isWhitespace}
            if vectorEdges,groups[last]==5,!explicit.contains(last),!groups.contains(7),
               !scan.protected(last),reasons[last]==nil,heading(lastText) != 2,
               !ScannedPageEvidence.imprint(lastText),let l=scan.layout[last],!l.blank {
                let contact=["www.","@","电话","電話","销售","銷售"].contains{lastText.localizedCaseInsensitiveContains($0)}
                let price=lastText.range(of:#"[价價][:：]?[￥¥]?[0-9]+(?:[.．][0-9]+)?元"#,options:.regularExpression) != nil
                let jacket=groups[0]==0 && l.colorFraction>0.52 && lastText.count<160 && !printed(last)
                if l.barcode || (price && contact && lastText.count<460) || jacket {
                    assign(last,7,"末页条码、定价与联系方式或彩色书衣，疑似封底",true)
                }
            }
            if groups[last]==5,!explicit.contains(last),!scan.protected(last),lastText.localizedCaseInsensitiveContains("ISBN"),
               (lastText.contains("定价") || lastText.contains("定價") || lastText.contains("扫一扫")),
               !lastText.contains("在版编目") {
                assign(last,7,"末页书号、定价或扫码信息，疑似封底",true)
            }
            if groups[last]==7,last>0,groups[last-1]==5,!explicit.contains(last-1),!scan.protected(last-1) {
                let value=try read(last-1,ocr:true)
                let name=book.metadata["丛书名"] ?? BatchNaming.filenameValues(book.url)["丛书名"] ?? ""
                let first=value.components(separatedBy:.newlines).prefix(2).joined().filter{!$0.isWhitespace}
                let hasSeries = !name.isEmpty && first.contains(name.filter{!$0.isWhitespace})
                let catalogue = value.contains("出版社简介") || value.contains("新书推荐") ||
                    value.contains("更多新书") || value.contains("新書推薦") || (hasSeries && value.contains("本社"))
                let edges=Array(value.components(separatedBy:.newlines).prefix(2))+Array(value.components(separatedBy:.newlines).suffix(2))
                if (catalogue || hasSeries),!edges.contains(where:{PageInspection.folio($0,isolated:true) != nil}) {
                    assign(last-1,15,"封底前的丛书书目或出版社信息",true)
                }
            }
        }
        if count>2,!originallyTyped,groups[count-1]==5,!explicit.contains(count-1),
           [16,17].contains(groups[count-2]),(try? book.vectorPage(at:count-1)).flatMap({nativeFolio($0)})==nil {
            assign(count-1,7,"连续文后图版后的无正文页号末页，疑似封底",true)
        }
        if (needsEvidence || vectorEdges),explicit.isEmpty {
            if groups[count-1]==7,[5,15].contains(groups[count-2]),scan.narrow(count-2),
               !scan.protected(count-2),scan.layout[count-2]?.blank==false {
                assign(count-2,9,"封底前紧邻的窄幅页，疑似后折页",true)
            }
            for i in max(count/2,count-12)..<count where groups[i]==5 && !scan.protected(i) {
                let value=text[i] ?? ""
                if heading(value)==2 || ScannedPageEvidence.imprint(value) {
                    assign(i,2,"书末的在版编目或出版印刷信息",true)
                } else if ScannedPageEvidence.matter(value,front:false) {
                    assign(i,15,"书末的书目推荐或出版机构介绍",true)
                }
            }
        }
        // Old UVZ files often have structural prefixes but only a serial
        // number for every body image. Keep deliberate gaps, non-1 starts
        // and prior insert labels intact. Only propose a new sequence for
        // contiguous placeholders with a confirmed, visually supported break.
        if originallyTyped,needsEvidence,!groups.contains(where:PageKey.supplements.contains) {
            let body=groups.indices.filter{groups[$0]==5}
            if body.enumerated().allSatisfy({numbers[$0.element]==$0.offset+1}) {
                var readings=[Int:Int]()
                for (j,i) in body.enumerated() {readings[j]=scan.folios[i]}
                let alignment=scan.align(body:body,observations:readings)
                if !alignment.inserts.isEmpty,alignment.numbered.count+alignment.inserts.count==body.count,
                   alignment.numbered.values.max()==alignment.numbered.count {
                    for (j,n) in alignment.numbered {numbers[body[j]]=n}
                    for j in alignment.inserts {
                        let i=body[j],wide=(scan.layout[i]?.aspect ?? 0)>(scan.typical ?? 1)*1.55
                        assign(i,wide ? 11:10,"原文件连续编号中发现不占号图页，后续页码将随草稿调整",true)
                    }
                } else {
                    for j in alignment.review where j<body.count-1 && alignment.numbered.isEmpty {
                        uncertain[body[j]]="原编号与印刷页号变化不一致，请核对是否夹有插图"
                    }
                }
            }
        }
        // Preserve existing explicit labels and non-contiguous original sequences.
        // For untyped sources require an explicit body start or two adjacent
        // early printed folios and enough front-matter evidence.
        if !originallyTyped && explicit.isEmpty {
            let start=groups.indices.first{reasons[$0]=="原目录正文"}
            let firstContents=groups.firstIndex(of:4)
            let outlineStart=groups.indices.first { i in
                reasons[i]=="正文篇章候选" && i<min(90,count/2+1) &&
                    firstContents.map{i>$0}==true
            }
            let lastFront=front.last { [0,1,2,3,4,8,14].contains(groups[$0]) } ?? -1
            let detected=needsEvidence ? ScannedPageEvidence.bodyStart(scan.folios,after:lastFront,count:count):vectorStart
            var anchor=start ?? detected ?? outlineStart
            if vectorEdges,let a=anchor,a>0 {
                // Independent preliminary numbering may restart after editorial
                // matter. Do not carry the previous chapter type across the reset.
                for i in 1..<a where groups[i]==5 && reasons[i]==nil {
                    if let t=text[i],ScannedPageEvidence.matter(t,front:true),!scan.protected(i) {
                        assign(i,14,"编纂、资助或出版信息",true)
                    } else if (text[i] ?? "").count>150,
                              groups[i-1]==14 || (i>1 && groups[i-2]==14 && (text[i-1] ?? "").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty),
                              scan.folios[i+1]==2,scan.folios[i+2]==3,
                              i+2<a,groups[i+1] != 4,groups[i+2] != 4 {
                        assign(i,3,"正文前独立起号的长文，疑似序言",true)
                    }
                }
            }
            if needsEvidence,let a=anchor,a>1,groups[0]==0,groups[1]==5,!groups.contains(1),
               (text[1] ?? "").count<120,!scan.narrow(1),!scan.protected(1),scan.layout[1]?.picture==false {
                assign(1,1,"封面后短题名页，须核对是否为扉页",true)
            }
            if anchor==nil,let last=front.last(where:{groups[$0] != 5}) {
                let candidates=front.filter{$0>last}
                var previous:(Int,Int)?
                for i in candidates {
                    let lines=(text[i] ?? "").components(separatedBy:.newlines)
                    let nums=Set((Array(lines.prefix(2))+Array(lines.suffix(2))).compactMap{PageInspection.folio($0,isolated:true)})
                    if nums.count==1,let n=nums.first {
                        if let (j,m)=previous,i==j+1,n==m+1,m<=4,j-m+1>last {anchor=j-m+1;break}
                        previous=(i,n)
                    }
                }
            }
            if let anchor,anchor>0 || detected==0 {
                if detected==anchor {uncertain[anchor]="根据多处连续印刷页码推算正文起页，请核对"}
                if needsEvidence,anchor>18 {
                    for i in 18..<min(anchor,90) where groups[i]==5 {
                        let value=try autoreleasepool {try read(i,ocr:true)}
                        if let g=heading(value),[3,4,14].contains(g) {assign(i,g,"正文前页首文字",true)}
                    }
                }
                var prior=14
                if outlineStart==anchor,start==nil {uncertain[anchor]="根据目录首个正文篇章推定正文第1页；正文夹页和未印页码须核对"}
                for i in 0..<anchor {
                    if vectorEdges,prior==3,i+1<anchor,groups[i]==5,groups[i+1]==4,
                       scan.folios[i]==nil,(text[i] ?? "").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                       let image=try? book.pageImage(at:i,thumbnailLimit:480),
                       ScannedPageEvidence.Layout(image,checkCover:false).blank {
                        assign(i,14,"前言与目录之间的空白隔页",true)
                    }
                    if groups[i]==5 {assign(i,prior,"文前段落范围推测",true)}
                    else if [3,4,14].contains(groups[i]) {prior=groups[i]}
                    else if [1,2,18,19].contains(groups[i]) {prior=14}
                }
                let body=Array((anchor..<count).filter{groups[$0]==5})
                var observations=[Int:Int]()
                for (j,i) in body.enumerated() {
                    if cancelled(){throw CancellationError()}
                    if j%16==0 {progress(i+1)}
                    if let n=scan.folios[i] {observations[j]=n;continue}
                    guard let page=try? book.vectorPage(at:i) else {continue}
                    if let n=autoreleasepool(invoking:{nativeFolio(page)}) {observations[j]=n}
                }
                let alignment:BodyAlignment
                if needsEvidence {
                    alignment=scan.align(body:body,observations:observations)
                } else {
                    alignment=alignBody(count:body.count,observations:observations)
                }
                if alignment.numbered.isEmpty {
                    for j in alignment.review {uncertain[body[j]]="正文页号变化位置不明确，须核对插图或缺页"}
                    uncertain[anchor]="正文起点已推定，但未获得足够连续印刷页码；保留原编号，须核对正文起号。"
                } else {
                    for (j,n) in alignment.numbered {numbers[body[j]]=n}
                    for j in alignment.inserts {
                        let wide=(scan.layout[body[j]]?.aspect ?? 0) > (scan.typical ?? 1)*1.55
                        assign(body[j],wide ? 11:10,wide ? "两端印刷页码连续，中间为宽幅拉页候选":"两端印刷页码连续，中间为不占号插图候选",true)
                    }
                    for j in alignment.review where uncertain[body[j]]==nil {
                        uncertain[body[j]]="印刷页号间隔异常或缺少直接读数，请核对该段"
                    }
                }
            } else if count>1 {
                uncertain[0]="未确认正文起页；正文暂保留原物理页号。请核对扉页、封面及前后辅文。"
            }
            if groups[0]==5,uncertain[0]==nil {uncertain[0]="可能为封面或扉页；正文起号须核对"}
            if groups[count-1]==5,!scan.protected(count-1) {uncertain[count-1]="可能为封底、文后辅文或正文末页"}
        }
        if cancelled(){throw CancellationError()}
        // Allocate independent numbers for inferred categories, retaining
        // original values and explicit caption numbers where possible.
        var used=[Int:Set<Int>]()
        for i in groups.indices where groups[i]==book.pages[i].key.group || groups[i]==16 || groups[i]==17 || explicit.contains(i) {
            if !used[groups[i],default:[]].insert(numbers[i]).inserted {uncertain[i]="该类型原页码重复，须人工编号"}
        }
        var next=[Int:Int](),keys=[Int:PageKey](),changed=0
        for i in groups.indices {
            let g=groups[i]
            if g != book.pages[i].key.group && ![16,17].contains(g) && !explicit.contains(i) {
                var n=next[g] ?? (g==7 ? 2:1)
                while used[g,default:[]].contains(n) {n+=1}
                used[g,default:[]].insert(n);next[g]=n+1;numbers[i]=n
            }
            let old=book.pages[i]
            let different=g != old.key.group || numbers[i] != old.number
            keys[i]=different ? PageSequence.key(g,numbers[i]):old.key
            if different {changed+=1}
            if let note=uncertain[i] {
                findings.append(PageFinding(id:"type-review:\(i)",text:"待核对 · 物理第 \(i+1) 页 · \(note)"+(different ? " → "+PageKey.titles[g]+" \(numbers[i])":""),page:i+1,suggestedGroup:nil,suggestedNumber:nil))
            }
        }
        // A missing front/back classification is deliberately flagged even if
        // no keys were changed. Apply remains disabled until there is a valid draft.
        return Self(keys:keys,findings:findings,changed:changed)
    }
}
