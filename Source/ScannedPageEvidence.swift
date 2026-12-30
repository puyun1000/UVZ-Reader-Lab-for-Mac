import AppKit
import Vision

/// Measurements are keyed by physical page, independent of any proposed label.
/// Keep only scalar results, never a book's worth of page images.
struct ScannedPageEvidence {
    struct Layout {
        var aspect:Double
        var picture:Bool
        var illustrated:Bool=false
        var blank:Bool
        var colorFraction:Double=0
        var uniformTint=false
        var barcode:Bool
        init(aspect:Double,picture:Bool=false,blank:Bool=false,barcode:Bool=false) {
            self.aspect=aspect;self.picture=picture;self.blank=blank;self.barcode=barcode
        }
        init(_ image:CGImage,checkCover:Bool) {
            self.init(aspect:Double(image.width)/Double(image.height))
            if let (w,h,p)=TextRecognition.pixels(image,maxSide:360),w>=40,h>=40 {
                // Continuous dark areas distinguish a photograph from spaced lines of print.
                var dense=0,ink=0
                let width=w*8/10
                for y in h/10..<h*9/10 {
                    var row=0
                    for x in w/10..<(w/10+width) where p[y*w+x]<175 {row+=1}
                    if row*10>width*4 {dense+=1}
                    ink+=row
                }
                picture=dense*5>h
                illustrated=ink*10>w*h || picture
                blank=ink*800<w*h
            }
            // Color area helps separate full-bleed jackets and illustrated
            // front matter from the ordinary paper and small colored titles.
            if let c=CGContext(data:nil,width:48,height:64,bitsPerComponent:8,bytesPerRow:192,
                               space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue),
               let data=c.data?.assumingMemoryBound(to:UInt8.self) {
                c.draw(image,in:CGRect(x:0,y:0,width:48,height:64))
                var colored=0,tones=[Int]()
                for i in stride(from:0,to:48*64*4,by:4) {
                    let r=data[i],g=data[i+1],b=data[i+2]
                    tones.append((Int(r)+Int(g)+Int(b))/3)
                    if max(r,g,b)-min(r,g,b)>26 {colored+=1}
                }
                colorFraction=Double(colored)/3072
                if colorFraction>0.9 {
                    tones.sort()
                    let trim=tones.count/20
                    uniformTint=tones[tones.count-1-trim]-tones[trim]<=24
                }
            }
            if checkCover {
                let request=VNDetectBarcodesRequest()
                request.symbologies=[.ean13]
                try? VNImageRequestHandler(cgImage:image,options:[:]).perform([request])
                barcode=request.results?.contains { code in
                    guard let s=code.payloadStringValue else {return false}
                    return s.hasPrefix("978") || s.hasPrefix("979")
                } == true
            }
        }
    }
    var layout=[Int:Layout]()
    var folios=[Int:Int]()
    var attempts=Set<Int>()
    var typical:Double? {
        let ratios=layout.values.map(\.aspect).sorted()
        return ratios.count>=5 ? ratios[ratios.count/2]:nil
    }
    func narrow(_ i:Int)->Bool {
        guard let width=typical,(0.48...0.9).contains(width),let a=layout[i]?.aspect else {return false}
        return a/width<0.74 && a/width>0.23
    }
    // Group by physical offset. A short independently numbered preface or
    // table of contents must not beat a sustained sequence in the body.
    static func bodyStart(_ readings:[Int:Int],after:Int,count:Int)->Int? {
        let byOffset=Dictionary(grouping:readings.keys.filter{$0>after}){$0+1-readings[$0]!}
        let starts=byOffset.keys.filter { start in
            guard start>after,start>=0,start<=min(160,count/2),
                  let rows=byOffset[start],rows.count>=4,let first=rows.min(),let last=rows.max() else {return false}
            return (first-start<=18 || (rows.count>=8 && first-start<=50)) && last-first>=5 && (last-start>=12 || rows.count>=6 || count<24)
        }
        let dominant=starts.sorted { a,b in
            let x=byOffset[a]!.count,y=byOffset[b]!.count
            return x==y ? a<b:x>y
        }.first
        guard let main=dominant,let first=byOffset[main]?.min() else {return nil}
        // An insert early in the book makes the later offset more frequent.
        // Recover the original start only where the two runs genuinely join.
        let earlier=starts.filter { offset in
            guard offset<main,let last=byOffset[offset]?.max(),last<first else {return false}
            let delta=first-last-(main-offset)
            return last>=main && (delta==1 || (2...6).contains(delta) &&
                byOffset[offset]!.count>=6 && last-offset>=6)
        }
        if let earlier=earlier.min() {return earlier}
        // A scan may omit a leaf near the beginning. In that case the
        // longer later run must not absorb the last page of the contents.
        let leading=byOffset.keys.filter { offset in
            guard offset>main,offset<=main+8,offset>after,let rows=byOffset[offset],rows.count>=4,
                  let a=rows.min(),let b=rows.max(),a-offset<12,b-a>=3 else {return false}
            // Ignore at most one early outlier that contradicts the preceding run.
            let dominantRows=byOffset[main]!
            guard dominantRows.filter({$0<=b}).count<=1,
                  let next=dominantRows.filter({$0>b}).min(),next-b<=5 else {return false}
            return next>offset
        }
        return leading.max() ?? main
    }
    // Only accept shifts corroborated on both sides. A page with no visible
    // number (including a full-page illustration) can still occupy a folio.
    static func stable(_ readings:[Int:Int])->[Int:Int] {
        let counts=Dictionary(grouping:readings.keys){$0-readings[$0]!}
        return readings.filter { i,n in
            guard n>0,n<10000 else {return false}
            if let run=counts[i-n],run.count>=6,let a=run.min(),let b=run.max(),b-a>=24 {return true}
            return (1...4).contains { d in readings[i-d]==n-d || readings[i+d]==n+d }
        }
    }
    func protected(_ i:Int)->Bool {
        guard let n=folios[i] else {return false}
        return (1...4).contains { d in folios[i-d]==n-d || folios[i+d]==n+d }
    }
    func continuousBody(at i:Int,start:Int)->Bool {
        guard i>=start else {return false}
        let matches=(max(start,i-5)...(i+5)).filter { folios[$0]==$0+1-start }
        return matches.count>=3 && (matches.contains(i) ||
            matches.contains(where:{$0<i}) && matches.contains(where:{$0>i}))
    }
    mutating func sample(_ book:BookArchive,_ i:Int,cancelled:()->Bool,progress:(Int)->Void) throws {
        if cancelled(){throw CancellationError()}
        guard book.pages.indices.contains(i),!attempts.contains(i) else {return}
        attempts.insert(i)
        progress(i+1)
        autoreleasepool {
            guard let im=try? book.pageImage(at:i,thumbnailLimit:1900) else {return}
            layout[i]=Layout(im,checkCover:i<3 || i>=book.pages.count-8)
            if let n=FolioVision.footer(im) ?? FolioVision.header(im) ?? FolioVision.header(im,bottom:true),n<10000 {folios[i]=n}
            if folios[i]==nil,let n=try? PageInspection.printedImage(im,quick:true) {folios[i]=n}
        }
    }
    mutating func collect(_ book:BookArchive,cancelled:()->Bool,progress:(Int)->Void) throws {
        let count=book.pages.count
        // Sample pairs across the book and read both ends more densely.
        // Bound the work for large collections and very long multivolume scans.
        let step=max(26,count/36)
        for i in 0..<count where i<min(36,count) || i>=count-15 || i%step<3 {
            try sample(book,i,cancelled:cancelled,progress:progress)
        }
        // Separators in a running head can touch the digits. When few
        // reads agree, try the header alone, with a Chinese-first model.
        let stable=Self.stable(folios)
        if stable.count<max(10,attempts.count/4) {
            var retry=[Int:Int]()
            for i in attempts.sorted() where i<40 || i>=count-8 || i%step<2 {
                if cancelled(){throw CancellationError()}
                progress(i+1)
                autoreleasepool {
                    guard let image=try? book.pageImage(at:i,thumbnailLimit:2000),
                          let band=image.cropping(to:CGRect(x:0,y:0,width:image.width,height:image.height*135/1000)),
                          let rows=try? TextRecognition.request(band,options:.init(language:"zh-Hans",layout:"horizontal"),correction:false) else {return}
                    let values=Set(rows.filter{$0.box.midY>0.13}.compactMap{PageInspection.folio($0.text)})
                    if values.count==1,let n=values.first,n<10000 {retry[i]=n}
                }
            }
            for (i,n) in Self.stable(retry) {folios[i]=n}
        }
        let anchors=Self.stable(folios).keys.sorted()
        var budget=180
        for (a,b) in zip(anchors,anchors.dropFirst()) where b>a+1 && b-a<=max(64,step*3) {
            let span=folios[b]!-folios[a]!
            guard span>0,span != b-a,abs(span-(b-a))<=48 else {continue}
            for i in (a+1)..<b where !attempts.contains(i) && budget>0 {
                try sample(book,i,cancelled:cancelled,progress:progress)
                budget-=1
            }
        }
    }
    static func matter(_ text:String,front:Bool)->Bool {
        let s=text.components(separatedBy:.newlines).prefix(6).joined().filter{!$0.isWhitespace}
        let keywords=front ? ["国家社会科学基金","國家社會科學基金","学术指导委员会","學術指導委員會","编纂人员","編纂人員","编撰人员","編撰人員","编纂出版委员会","編纂出版委員會","内容提要","內容提要","作者简介","作者簡介","作者介绍","作者介紹","译者简介","譯者簡介","内容简介","內容簡介","本书简介","本書簡介","编委会","編委會","编审委员会","編審委員會","编辑委员会","編輯委員會","出版资助","出版資助","出版基金","编写人员","編寫人員"] :
            ["丛书书目","叢書書目","系列书目","系列書目","已出版书目","已出版書目","出版社简介","出版社簡介","出版社介绍","出版社介紹","本社新书","本社新書","新书推荐","新書推薦","本社图书","本社圖書","推荐书目","推薦書目","更多好书","更多好書","相关图书","相關圖書","读者服务","讀者服務","本丛书已出版","本叢書已出版","本套丛书","本套叢書","同系列图书","同系列圖書"]
        if !front,s.localizedCaseInsensitiveContains("documentgenerated"),text.contains("pdf_") {return true}
        if keywords.contains(where:{s.prefix(50).contains($0)}) {return true}
        let head=String(s.prefix(65))
        let pattern=front ?
            #"^(?:.{0,24}(?:编纂委员会|編纂委員會|学术委员会|學術委員會|编写组成员|編寫組成員|出版委员会|出版委員會|编委名单|編委名單|編輯顧問|编辑顾问|资助出版|資助出版|资助项目|資助項目|规划项目|規劃項目|出版专项资金|出版專項資金|基金资助|基金資助)|献给|獻給|謹以此書|谨以此书|著者简介|著者簡介|主编简介|主編簡介|本书获誉|本書獲譽|内容摘要|內容摘要)"# :
            #"^(?:.{0,24}(?:丛书目录|叢書目錄|出版书目|出版書目|系列图书|系列圖書|丛书已出|叢書已出|图书推荐|圖書推薦|出版广告|出版廣告)|读者反馈|讀者反饋|征订启事|徵訂啟事|作者简介|作者簡介|著者简介|著者簡介|本社推荐|本社推薦)"#
        return head.range(of:pattern,options:.regularExpression) != nil
    }
    static func imprint(_ text:String)->Bool {
        let s=text.filter{!$0.isWhitespace}
        let fields=["责任编辑","責任編輯","印刷","印张","印張","定价","定價","开本","開本","字数","字數","印次","经销","經銷"]
        return fields.filter{s.contains($0)}.count>=3 && (s.contains("出版") || s.localizedCaseInsensitiveContains("ISBN"))
    }
}

extension ScannedPageEvidence {
    func align(body:[Int],observations:[Int:Int])->PageTypeRecognition.BodyAlignment {
        var result=PageTypeRecognition.BodyAlignment()
        let readings=Self.stable(observations)
        let offsets=Dictionary(grouping:readings.keys){$0+1-readings[$0]!}
        let supported=readings.keys.filter{(offsets[$0+1-readings[$0]!]?.count ?? 0)>=3}.sorted()
        // A repeated misread near a change in digit count can look like
        // several extra leaves. Require a persistent change of offset.
        var anchors=[Int]()
        var current=0
        for i in supported {
            let offset=i+1-readings[i]!
            if offset != current {
                if let next=offsets[current]?.filter({$0>i}).min(),next-i<=120 {continue}
                guard let run=offsets[offset],let last=run.max(),last-i>=5 || run.count>=5 else {continue}
                current=offset
            }
            anchors.append(i)
        }
        guard anchors.count>=4,let first=anchors.first,first<=50,readings[first]==first+1 else {return result}
        var prev = -1,number=0
        for i in anchors {
            let n=readings[i]!,distance=i-prev,span=n-number
            guard span>0 else {result.review.insert(i);continue}
            if span != distance {
                let between=Array(prev+1..<i)
                let extra=distance-span
                // If OCR missed more than one possible leaf, never pick an
                // arbitrary page merely to make the arithmetic work.
                let photos=between.filter { j in
                    guard let l=layout[body[j]] else {return false}
                    return (l.picture || l.aspect>1.05) && !protected(body[j])
                }
                let run=extra==between.count && photos.count*2>=extra && between.allSatisfy{layout[body[$0]]?.illustrated==true || photos.contains($0)}
                if extra>0 && distance<=65 && (run || extra==photos.count) {
                    result.inserts.formUnion(run ? between:photos)
                    result.review.formUnion(between)
                } else if extra<0 && extra >= -16 {
                    result.review.insert(i)
                    if distance>1 {result.review.insert(prev+1)}
                } else {
                    // The offset changes but the break cannot be located safely.
                    // Preserve the unresolved range and make the conflict visible.
                    result.numbered.removeAll();result.inserts.removeAll()
                    result.review.formUnion([prev+1,i])
                    return result
                }
            }
            for j in (prev+1)..<i where !result.inserts.contains(j) {
                number+=1;result.numbered[j]=number
            }
            prev=i;number=n;result.numbered[i]=n
        }
        if prev+1<body.count {
            result.review.insert(prev+1)
            for j in prev+1..<body.count {result.numbered[j]=number+j-prev}
        }
        return result
    }
}
