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
        for line in lines {
            if ["目录","目錄","目次","CONTENTS","Contents"].contains(line) {return 4}
            if ["前言","序","序言","出版说明","出版說明","凡例","译序","譯序","引言"].contains(line) ||
                line.range(of:"^(序|译序|譯序)[一二三四五六七八九十0-9]+(?:$|[：:—])",options:.regularExpression) != nil {return 3}
            if ["编辑委员会","編輯委員會","编委会","編委會","出版资助","出版資助"].contains(line) {return 14}
            if ["出版社简介","出版社簡介","新书推荐","新書推薦","本社新书","本社新書","丛书书目","叢書書目","相关书目","相關書目"].contains(line) {return 15}
        }
        return nil
    }
    /// Read only the narrow printed folio margins. Running titles may contain
    /// numerals; require consecutive supporting reads before using a value.
    private static func nativeFolio(_ page:PDFPage)->Int? {
        let r=page.bounds(for:.cropBox),h=r.height*0.09
        guard h>0 else {return nil}
        let bands=[CGRect(x:r.minX,y:r.minY,width:r.width,height:h),CGRect(x:r.minX,y:r.maxY-h,width:r.width,height:h)]
        let nums=Set(bands.flatMap { band in
            (page.selection(for:band)?.string ?? "").components(separatedBy:.newlines).compactMap{PageInspection.folio($0)}
        })
        return nums.count==1 ? nums.first:nil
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
        let originallyTyped=book.usesPDGNumbering && (!book.isZip ||
            book.pages.enumerated().contains(where:{$0.element.key.group != 5 || $0.element.number != $0.offset+1}))
        var text=[Int:String](),findings=[PageFinding](),uncertain=[Int:String](),reasons=[Int:String](),explicit=Set<Int>()
        func read(_ i:Int,ocr:Bool) throws -> String {
            if cancelled(){throw CancellationError()}
            if let saved=text[i] {return saved}
            progress(i+1)
            let native=(try? book.vectorPage(at:i))?.string ?? ""
            var value=native
            if ocr && native.filter(\.isLetter).count<8,
               let image=try? book.pageImage(at:i,thumbnailLimit:1800),
               let lines=try? PageInspection.lines(image) {
                value=lines.filter{$0.confidence>=0.75}.sorted{$0.box.midY>$1.box.midY}.map(\.text).joined(separator:"\n")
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
        // Exact structural outline entries can establish page type, not the extent of the section.
        for chapter in book.chapters where chapter.level<=2 && (0..<count).contains(chapter.pageIndex) {
            let label=String(chapter.title.unicodeScalars.filter{!CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0)})
            let known: Int? = {
                if ["插图目录","插圖目錄","图版目录","圖版目錄","彩版目录","彩版目錄","表格目录","表格目錄","Contents","CONTENTS"].contains(label) {return 4}
                if ["本书获誉","本書獲譽","作者简介","作者簡介","译者简介","譯者簡介"].contains(label) {return 14}
                if chapter.pageIndex>count/2 && (["出版社简介","出版社簡介","新书推荐","新書推薦","丛书书目","叢書書目"].contains(label) ||
                    label.hasSuffix("已出版书目") || label.hasSuffix("已出版書目")) {return 15}
                if label.hasSuffix("编辑委员会") || label.hasSuffix("編輯委員會") {return 14}
                if label.hasSuffix("丛书序") || label.hasSuffix("總序") || label.hasSuffix("总序") || label.hasSuffix("谢辞") || label.hasSuffix("謝辭") {return 3}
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
                    assign(i,group,"原目录前折页或辅文段落范围",true)
                }
            }
        }
        let front=Array(0..<min(22,count))
        for i in front {
            let value=try read(i,ocr:i<12)
            if let g=heading(value),[2,3,4,14].contains(g),
               (!originallyTyped || groups[i]==5 || (g==14 && groups[i]==3)),!explicit.contains(i) {
                assign(i,g,"页首文字识别",g != 2)
            }
        }
        if !originallyTyped,!groups.contains(1),let copyright=groups.firstIndex(of:2),copyright<14 {
            let name=book.metadata["书名"] ?? BatchNaming.filenameValues(book.url)["书名"] ?? ""
            let title=PageInspection.normalized(name)
            if title.count>=4 {
                let candidates=(0..<copyright).filter { i in
                    let value=PageInspection.normalized(text[i] ?? "")
                    return value.contains(title) && !explicit.contains(i)
                }
                if let last=candidates.last {
                    assign(last,1,"版权页之前的题名",true)
                    if candidates.count>=2,candidates.first==0,last>0 {
                        assign(0,0,"首页与扉页题名重复",true)
                    }
                }
            }
        }
        // If the publisher identifies the title page, unclassified pages between
        // the front flap and title belong to the group requiring review.
        if let title=groups.firstIndex(of:1),title<22 {
            let flap=groups[..<title].lastIndex(of:8) ?? groups[..<title].lastIndex(of:0) ?? -1
            if flap>=0 && flap+1<title {
                for i in (flap+1)..<title where groups[i]==5 || groups[i]==3 {
                    assign(i,14,"前折页或封面与扉页之间",true)
                }
            }
        }
        // Locate a consecutive run of independent plate captions at the end.
        // For scanned books read the end first, then continue backwards only
        // when a plate run is detected. No bulk OCR of the numbered body.
        var plates=[Int:(Int,Int)](),misses=0,found=false
        let lower=max(0,count-max(24,min(500,count/2)))
        for i in (lower..<count).reversed() {
            let original=groups[i]
            if original==7 || original==9 {continue}
            let value=try read(i,ocr:count-i<=20 || (found && count-i<=180))
            let printedBody = originallyTyped && original==5 && (try? book.vectorPage(at:i)).flatMap{nativeFolio($0)}==numbers[i]
            if let entry=plate(value),!printedBody {plates[i]=entry;found=true;misses=0}
            else {
                misses+=1
                if let g=heading(value),g==15,(!originallyTyped || groups[i]==5),!explicit.contains(i) {assign(i,g,"文后书目或出版社介绍",true)}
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
            if adjacent && duplicate[g*10000+n]?.count==1 && [5,10,16,17].contains(groups[i]) {
                assign(i,g,inferred.contains(i) ? "由前后连续图版序号推定":"独立文后图版序号",inferred.contains(i));numbers[i]=n
            } else {uncertain[i]="独立图版序号不连续，建议核对原页"}
        }
        if count>1,!originallyTyped {
            let last=count-1,lastText=try read(last,ocr:true).filter{!$0.isWhitespace}
            if groups[last]==5,!explicit.contains(last),lastText.localizedCaseInsensitiveContains("ISBN"),
               (lastText.contains("定价") || lastText.contains("定價") || lastText.contains("扫一扫")),
               !lastText.contains("在版编目") {
                assign(last,7,"末页书号、定价或扫码信息，疑似封底",true)
            }
            if groups[last]==7,last>0,groups[last-1]==5,!explicit.contains(last-1) {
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
        // Existing typed body folios are never renumbered automatically.
        // For untyped sources require an explicit body start or two adjacent
        // early printed folios and enough front-matter evidence.
        if !originallyTyped && explicit.isEmpty {
            let start=groups.indices.first{reasons[$0]=="原目录正文"}
            let firstContents=groups.firstIndex(of:4)
            let outlineStart=groups.indices.first { i in
                reasons[i]=="正文篇章候选" && i<min(90,count/2+1) &&
                    firstContents.map{i>$0}==true
            }
            var anchor=start ?? outlineStart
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
            if let anchor,anchor>0 {
                var prior=14
                if outlineStart==anchor,start==nil {uncertain[anchor]="根据目录首个正文篇章推定正文第1页；正文夹页和未印页码须核对"}
                for i in 0..<anchor {
                    if groups[i]==5 {assign(i,prior,"文前段落范围推测",true)}
                    else if [3,4,14].contains(groups[i]) {prior=groups[i]}
                    else if [1,2,18,19].contains(groups[i]) {prior=14}
                }
                let body=Array((anchor..<count).filter{groups[$0]==5})
                var observations=[Int:Int]()
                for (j,i) in body.enumerated() {
                    if cancelled(){throw CancellationError()}
                    if j%16==0 {progress(i+1)}
                    guard let page=try? book.vectorPage(at:i) else {continue}
                    if let n=autoreleasepool(invoking:{nativeFolio(page)}) {observations[j]=n}
                }
                let alignment=alignBody(count:body.count,observations:observations)
                if alignment.numbered.isEmpty {
                    uncertain[anchor]="正文起点已推定，但未获得足够连续印刷页码；保留原编号，须核对正文起号。"
                } else {
                    for (j,n) in alignment.numbered {numbers[body[j]]=n}
                    for j in alignment.inserts {
                        assign(body[j],10,"相邻印刷页码连续，疑似不占正文页码的插图或拉页",true)
                    }
                    for j in alignment.review where uncertain[body[j]]==nil {
                        uncertain[body[j]]="印刷页号间隔异常或缺少直接读数，请核对该段"
                    }
                }
            } else if count>1 {
                uncertain[0]="未确认正文起页；正文暂保留原物理页号。请核对扉页、封面及前后辅文。"
            }
            if groups[0]==5,uncertain[0]==nil {uncertain[0]="可能为封面或扉页；正文起号须核对"}
            if groups[count-1]==5 {uncertain[count-1]="可能为封底、文后辅文或正文末页"}
        }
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
