import AppKit

/// Determine reading order before the generic OCR engine reflows the text.
enum ContentsLayout {
    typealias Line=PageInspection.EvidenceLine
    static let leaders=#"[.．·•…⋯。｡∙⋅‧・･●○◦◉◎◌◍◯∘°﹒﹍﹎⋮︙‥﹅﹆▪]"#
    static func rows(_ lines:[Line])->[[Line]] {
        var groups=[[Line]]()
        for line in lines.sorted(by:{$0.box.midY>$1.box.midY}) {
            if let ref=groups.last?.first,abs(ref.box.midY-line.box.midY)<0.53*max(line.box.height,ref.box.height) {
                groups[groups.count-1].append(line)
            } else {groups.append([line])}
        }
        return groups.map{$0.sorted{$0.box.minX<$1.box.minX}}
    }
    /// A wide gap alone is not a column boundary. Require several rows
    /// that have actual headings (not just folios) on both sides.
    static func split(_ lines:[Line])->CGFloat? {
        let words=lines.filter{$0.text.filter(\.isLetter).count>=3}
        guard rows(lines).filter({$0.count>1 && Int($0[0].text) != nil}).count<3,words.count>=6 else {return nil}
        for i in [50,48,52,46,54,44,56,42,58] {
            let x=CGFloat(i)/100
            let l=words.filter{$0.box.maxX<x},r=words.filter{$0.box.minX>x}
            let leftNumbers=lines.filter{$0.box.maxX<x && $0.text.last?.isNumber==true}
            if leftNumbers.count>=2,l.count>=3,r.count>=3,words.count-l.count-r.count<=1,
               l.filter({a in r.contains{b in abs(a.box.midY-b.box.midY)<max(a.box.height,b.box.height)}}).count>=3 {
                return x
            }
        }
        return nil
    }
    static func verticalSections(_ image:CGImage,_ options:RecognitionOptions)throws->String? {
        guard options.layout != "horizontal",options.language != "en-US",
              let plane=FolioVision.Plane(image,limit:1600) else {return nil}
        let bands=TextRecognition.runs(plane.rows(0..<plane.w,0..<plane.h),threshold:max(3,plane.w/250),gap:max(4,plane.h/30))
        let sections=bands.filter{$0.count>plane.h/8}
        guard sections.count>=2,sections.count<=5 else {return nil}
        var output=[String]()
        let pageLines=try TextRecognition.request(image,options:.init(language:"zh-Hans",layout:"horizontal"),correction:false)
        for band in sections {
            let scale=CGFloat(image.height)/CGFloat(plane.h)
            let rect=CGRect(x:0,y:CGFloat(band.lowerBound)*scale-5,width:CGFloat(image.width),height:CGFloat(band.count)*scale+10).integral
            guard let piece=image.cropping(to:rect) else {return nil}
            var body=piece,numbers=[(CGFloat,String)]()
            // Some columns end in a horizontal row of three-digit numbers.
            let footer=try TextRecognition.request(piece,options:.init(language:"en-US",layout:"horizontal"),correction:false)
                .filter{$0.box.midY<0.21 && $0.text.range(of:#"^\d{2,4}(?:\s+\d{2,4})*$"#,options:.regularExpression) != nil}
            let bottom=CGFloat(band.upperBound)/CGFloat(plane.h)
            let extra=pageLines.filter { abs((1-$0.box.midY)-bottom)<0.057 && $0.text.range(of:#"^\d{2,4}(?:\s+\d{2,4})*$"#,options:.regularExpression) != nil }
            let labels=extra.map{$0.text.count}.reduce(0,+)>footer.map{$0.text.count}.reduce(0,+) ? extra:footer
            for line in labels {
                let items=line.text.split(whereSeparator:{$0.isWhitespace})
                for (i,item) in items.enumerated() {
                    numbers.append((line.box.minX+line.box.width*(CGFloat(i)+0.5)/CGFloat(items.count),String(item)))
                }
            }
            if numbers.count>=3,let edge=footer.map({$0.box.maxY}).max(),
               let trimmed=piece.cropping(to:CGRect(x:0,y:0,width:CGFloat(piece.width),height:CGFloat(piece.height)*(1-edge-0.01))) {body=trimmed}
            else if numbers.count<3 {numbers=[]}
            let cols=TextRecognition.verticalColumns(body,forced:!numbers.isEmpty)
            guard cols.filter({$0.height>$0.width*3}).count>=3 else {return nil}
            let lines=try TextRecognition.lines(body,options:.init(language:options.language,layout:"vertical"))
            let columns=lines.filter(\.vertical)
            guard columns.count>=3 else {return nil}
            var emitted=[(CGFloat,String)]()
            for line in columns.sorted(by:{$0.box.midX>$1.box.midX}) {
                var text=line.text
                if let i=numbers.indices.min(by:{abs(numbers[$0].0-line.box.midX)<abs(numbers[$1].0-line.box.midX)}),
                   abs(numbers[i].0-line.box.midX)<line.box.width*0.8 {
                    text+="……"+numbers.remove(at:i).1
                }
                emitted.append((line.box.midX,text))
            }
            // Never discard a detached folio because its title was illegible.
            for (x,value) in numbers {emitted.append((x,"〔标题待核〕……"+value))}
            output+=emitted.sorted{$0.0>$1.0}.map{$0.1}
        }
        guard output.filter({$0.contains("……") && $0.last?.isNumber==true}).count>=2 else {return nil}
        return output.joined(separator:"\n")
    }
    // Read tabular numerals as upright cells. A solitary OCR line can be
    // rotated by the system when the rest of its column is blank.
    static func alignedNumber(_ plane:FolioVision.Plane,_ xs:Range<Int>,_ ys:Range<Int>,count:Int)->(String,Float)? {
        let row=plane.rows(xs,ys,cut:204),col=plane.cols(xs,ys,cut:204)
        guard count>0,let a=row.firstIndex(where:{$0>1}),let b=row.lastIndex(where:{$0>1}),
              let l=col.firstIndex(where:{$0>0}),let r=col.lastIndex(where:{$0>0}) else {return nil}
        let width=r-l+1
        var result="",total:Float=0
        guard width>=count,Double(width)/Double(count*(b-a+1))<1.55 else {return nil}
        let pieces=(0...max(2,(b-a)/7)).lazy.map {TextRecognition.runs(col,threshold:1,gap:$0)}.first{$0.count==count}
        for i in 0..<count {
            let cell=pieces?[i] ?? ((l+i*width/count)..<(l+(i+1)*width/count))
            if cell.count*10<(b-a+1)*4,pieces != nil {result+="1";total+=0.75;continue}
            guard let (n,c)=plane.digit(cell,a..<(b+1),han:false),c>=0.56 else {return nil}
            result+=String(n);total+=c
        }
        return total>=0.68*Float(count) ? (result,total/Float(count)):nil
    }
    /// Recover only detached folios near an established right margin.
    /// The second pass cannot replace a number already read in a full row.
    static func recoverMargin(_ lines:[Line],in image:CGImage)->[Line] {
        let ends=lines.filter{$0.text.range(of:leaders,options:.regularExpression) != nil && $0.text.last?.isNumber==true}.map{$0.box.maxX}.sorted()
        guard ends.count>=3 else {return lines}
        let edge=ends[ends.count/2]
        guard edge>0.65,ends.filter({abs($0-edge)<0.012}).count>=3 else {return lines}
        let w=CGFloat(image.width),h=CGFloat(image.height)
        let rect=CGRect(x:(edge-0.044)*w,y:0,width:w*0.068,height:h).integral
        guard let crop=image.cropping(to:rect),
              let ctx=CGContext(data:nil,width:crop.width,height:crop.height,bitsPerComponent:8,bytesPerRow:crop.width,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0) else {return lines}
        ctx.draw(crop,in:CGRect(x:0,y:0,width:crop.width,height:crop.height))
        guard let pixels=ctx.data?.assumingMemoryBound(to:UInt8.self) else {return lines}
        for i in 0..<(crop.width*crop.height) {pixels[i]=UInt8(clamping:(Int(pixels[i])-200)*255/49)}
        guard let contrast=ctx.makeImage(),let plane=FolioVision.Plane(contrast,limit:3600) else {return lines}
        let col=(plane.w*37/100)..<(plane.w*76/100)
        let bands=TextRecognition.runs(plane.rows(col,0..<plane.h),threshold:1,gap:max(2,plane.h/370))
        var output=lines
        for band in bands where band.count>plane.h/160 && band.count<plane.h/22 {
            guard let (digits,confidence)=FolioVision.decimal(plane,col,band,minimum:0.79),
                  digits.count<=3,let n=Int(digits),n>0 else {continue}
            let box=CGRect(x:edge-0.02,y:1-CGFloat(band.upperBound)/CGFloat(plane.h),width:0.02,height:CGFloat(band.count)/CGFloat(plane.h))
            let near=output.filter{abs($0.box.midY-box.midY)<max($0.box.height,box.height)*0.7}
            guard !near.contains(where:{$0.box.maxX>edge-0.03}),
                  near.contains(where:{$0.text.range(of:leaders,options:.regularExpression) != nil}) ||
                  (near.isEmpty && output.contains(where:{$0.text.count>10 && $0.box.midY>box.midY && $0.box.midY-box.midY<$0.box.height*2.5 && $0.text.last?.isNumber != true})) else {continue}
            output.append(Line(text:digits,box:box,confidence:confidence))
        }
        return output
    }
    static func read(_ image:CGImage,options:RecognitionOptions)throws->String? {
        if let sections=try verticalSections(image,options) {return sections}
        guard options.layout != "vertical",options.language != "en-US" else {return nil}
        var chinese=RecognitionOptions(language:options.language=="auto" ? "zh-Hans":options.language,layout:"horizontal")
        var lines=try TextRecognition.request(image,options:chinese,correction:false)
        let hant=options.language=="zh-Hant" || (options.language=="auto" && TitleReading.traditional(lines.map(\.text).joined()))
        if hant {chinese.language="zh-Hant"}
        // Measure the interior. Dark tabs and page frames otherwise mask a
        // faded printing surface in the global histogram.
        var faint=false
        if let plane=FolioVision.Plane(image,limit:1600) {
            var dark=0,medium=0
            for y in (plane.h/9)..<(plane.h*9/10) {
                for x in (plane.w/7)..<(plane.w*6/7) {
                    let v=plane.p[y*plane.w+x]
                    if v<110 {dark+=1}
                    if v<218 {medium+=1}
                }
            }
            faint=medium>200 && dark*8<medium
        }
        let originalLines=lines
        var secondary=[Line]()
        if (hant || faint),let adjusted=TitleReading.contrasted(image,low:188,high:246),
           let extra=try? TextRecognition.request(adjusted,options:chinese,correction:false) {
            func pairs(_ rows:[Line])->Int {rows.filter{$0.text.last?.isNumber==true}.count}
            if !faint {secondary=extra}
            else if pairs(extra)>pairs(lines),extra.count>=lines.count {
                let original=lines
                lines=extra
                for line in original where !lines.contains(where:{abs($0.box.midY-line.box.midY)<line.box.height*0.7 && $0.box.intersects(line.box)}) {
                    lines.append(line)
                }
            }
            else {
                for line in extra where line.text.contains(where:\.isLetter) && line.box.minX<0.5 {
                    if !lines.contains(where:{abs($0.box.midY-line.box.midY)<line.box.height*0.7 && $0.box.minX<0.55}) {lines.append(line)}
                }
            }
        }
        guard lines.filter({$0.text.range(of:#"\p{Han}"#,options:.regularExpression) != nil}).count>=3 else {return nil}
        let parts:[[Line]]
        if let x=split(lines) {parts=[lines.filter{$0.box.midX<x},lines.filter{$0.box.midX>=x}]}
        else {parts=[recoverMargin(lines,in:image)]}
        guard let plane=FolioVision.Plane(image,limit:3600) else {return nil}
        // Sparse, single-column selections benefit from the dedicated
        // leader-removal pass, particularly parenthesized folios.
        if parts.count==1,rows(lines).count<=4,lines.contains(where:{$0.text.contains("）") || $0.text.contains(")")}) {return nil}
        var output=[String]()
        for part in parts {
            let groups=rows(part)
            let leading=groups.filter{$0.count>1 && Int($0[0].text) != nil}.count>=3
            let separate=groups.filter{$0.count>1 && $0.last!.text.range(of:#"[0-9]{1,5}$"#,options:.regularExpression) != nil}.count>=3
            let slash=part.filter{$0.text.range(of:#"[/／\\＼]\s*[0-9]+$"#,options:.regularExpression) != nil}.count>=3
            let dotted=part.filter({$0.text.range(of:leaders,options:.regularExpression) != nil}).count>=3
            let pipe=part.filter{$0.text.contains("｜") || $0.text.contains("|")}.count>=3
            var section=[String]()
            for group in groups {
                let sorted=group.sorted{$0.box.minX<$1.box.minX}
                guard let head=sorted.first,let end=sorted.last else {continue}
                var fragments=sorted.map(\.text)
                if section.count<48 {
                    for (i,item) in sorted.enumerated() where item.text.count>=3 {
                        if hant || faint {
                            let alternatives=(faint ? originalLines:secondary).filter {
                                abs($0.box.midY-item.box.midY)<item.box.height*0.48 && abs($0.box.minX-item.box.minX)<0.018
                            }
                            let second=alternatives.count==1 ? alternatives[0].text:nil
                            fragments[i]=TitleReading.reread(item,in:image,options:chinese,low:faint ? 182:106,second:second)
                            continue
                        }
                        if let longer=ContentsRegionRecognizer.rereadTitle(item,in:image,options:chinese) {fragments[i]=longer}
                    }
                }
                if leading,sorted.count>1,let n=Int(head.text),n<1000 || n>2100 {
                    fragments.removeFirst();fragments.append(String(n))
                } else if separate,sorted.count>1,end.text.count<=6,end.text.range(of:#"^[0-9OILST]+$"#,options:.regularExpression) != nil {
                    let r=end.box,w=CGFloat(plane.w),h=CGFloat(plane.h)
                    let x0=max(0,Int(r.minX*w)-4),x1=min(plane.w,Int(r.maxX*w)+4)
                    let y0=max(0,Int((1-r.maxY)*h)-4),y1=min(plane.h,Int((1-r.minY)*h)+4)
                    if x0<x1,y0<y1,let (digits,_)=alignedNumber(plane,x0..<x1,y0..<y1,count:end.text.count),
                       digits.count==end.text.count,(Int(end.text)==nil || digits.first=="0" || Int(end.text)==0) {
                        fragments[fragments.count-1]=digits
                    }
                }
                if faint && dotted && sorted.count>1 && end.text.last?.isNumber==true {
                    // A single remnant of a leader can survive at either
                    // edge of a detached author or title. Keep internal dots.
                    for i in fragments.indices {
                        fragments[i]=fragments[i].replacingOccurrences(of:#"^[⋯…•]+|[⋯…•]+$"#,with:"",options:.regularExpression)
                    }
                }
                var text=fragments.joined(separator:" ")
                if leading,sorted.count==1 {
                    text=text.replacingOccurrences(of:#"^(\d{1,3})(\p{Han}.+)$"#,with:"$2\t$1",options:.regularExpression)
                    if !section.isEmpty,!text.contains("\t"),head.box.minX>0.32,
                       section.last!.contains("\t"),let tab=section.last!.lastIndex(of:"\t") {
                        section[section.count-1].insert(contentsOf:text,at:tab);continue
                    }
                }
                if slash {
                    text=text.replacingOccurrences(of:#"([\p{Han}”》])1(0\d{2}|\d{1,2})$"#,with:"$1\t$2",options:.regularExpression)
                }
                if pipe {
                    // A missed divider can be reported as 一. Require an
                    // actual vertical rule in the matching column.
                    if text.count>=3,head.text.dropLast().last=="一",let last=text.last,ChinesePageNumber.parse(String(last)) != nil {
                        let w=CGFloat(plane.w),h=CGFloat(plane.h)
                        let start=max(0,Int(head.box.minX*w)),stop=min(plane.w,Int(head.box.maxX*w))
                        let a=max(0,Int((1-head.box.maxY)*h)),b=min(plane.h,Int((1-head.box.minY)*h))
                        if start<stop,a<b {
                            let pitch=(stop-start)/text.count,mid=stop-3*pitch/2
                            let xs=max(start,mid-pitch/3)..<min(stop,mid+pitch/3)
                            if plane.cols(xs,a..<b,cut:209).max() ?? 0 > (b-a)*2/3 {
                                text=String(text.dropLast(2))+"｜"+String(last)
                            }
                        }
                    }
                    text=text.replacingOccurrences(of:#"([｜|])[\-ー－]"#,with:"$1一",options:.regularExpression)
                }
                let dots="(?:"+leaders + #"\s*){2,}"#
                text=text.replacingOccurrences(of:dots,with:" ",options:.regularExpression).trimmingCharacters(in:.whitespaces)
                if text.isEmpty {continue}
                // A folio printed on the contents page itself is not a chapter.
                if sorted.count==1,Int(text) != nil,head.box.maxY<0.065,
                   (head.box.midX<0.15 || head.box.midX>0.85),
                   section.last?.contains("\t")==true {continue}
                if Int(text) != nil,let last=section.last,last.count>5,!last.contains("\t") {
                    section[section.count-1]+="\t"+text;continue
                }
                if faint,end.box.maxX>0.8,(sorted.count>1 || head.box.minX>0.65) {
                    text=text.replacingOccurrences(of:#"^[…⋯•·. ]+"#,with:"",options:.regularExpression)
                    text=text.replacingOccurrences(of:#"(\p{Han})(\d{1,3})$"#,with:"$1\t$2",options:.regularExpression)
                }
                if dotted {
                    text=text.replacingOccurrences(of:#"([”」』》）])\s*[.．]\s*(\d{1,4})$"#,with:"$1\t$2",options:.regularExpression)
                }
                if head.text.range(of:dots,options:.regularExpression) != nil {
                    text=text.replacingOccurrences(of:#"(\p{Han})(\d{1,3})$"#,with:"$1\t$2",options:.regularExpression)
                }
                let prepared=ContentsOCRText.prepare(text)
                if let last=section.last,last.count>=12,!last.contains("\t"),prepared.contains("\t"),
                   head.box.minX>(part.map(\.box.minX).min() ?? 0)+0.025,
                   (head.text.range(of:dots,options:.regularExpression) != nil || head.text.hasPrefix("——") || (faint && (sorted.count>1 || head.box.minX>0.65))) {
                    section[section.count-1]+=prepared
                } else {section.append(prepared)}
            }
            output+=section
        }
        return output.filter{$0.contains("\t")}.count>=2 ? output.joined(separator:"\n"):nil
    }
}

/// Independent readings of the same ink. Folios are kept outside the title
/// vote so that a language model cannot change the destination.
enum TitleReading {
    static func contrasted(_ image:CGImage,low:Int,high:Int,scale:CGFloat=1,pad:Int=0)->CGImage? {
        let width=max(1,Int(CGFloat(image.width)*scale)),height=max(1,Int(CGFloat(image.height)*scale))
        let w=width+pad*2,h=height+pad*2
        guard w<=9000,h<=9000,w*h<=18_000_000,high>low,
              let ctx=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0),
              let p=ctx.data?.assumingMemoryBound(to:UInt8.self) else {return nil}
        ctx.setFillColor(gray:1,alpha:1);ctx.fill(CGRect(x:0,y:0,width:w,height:h))
        ctx.interpolationQuality = .high
        ctx.draw(image,in:CGRect(x:pad,y:pad,width:width,height:height))
        var levels=[UInt8]()
        for i in 0...255 {levels.append(UInt8(clamping:(i-low)*255/(high-low)))}
        for i in 0..<(w*h) {p[i]=levels[Int(p[i])]}
        return ctx.makeImage()
    }
    static func traditional(_ text:String)->Bool {
        let han=text.filter{$0.isLetter}
        guard let simplified=han.applyingTransform(StringTransform("Traditional-Simplified"),reverse:false) else {return false}
        return zip(han,simplified).filter{$0 != $1}.count>=3
    }
    static func consensus(_ original:String,_ reads:[String])->String {
        let base=Array(original.filter{$0 != "的"})
        guard base.count>=2,base.count<=120 else {return original}
        var counts=[[Character:Int]](repeating:[:],count:base.count)
        var particles=[Int](repeating:0,count:base.count+1)
        var valid=0
        for s in [original]+reads {
            let plain=s.filter{$0 != "的"}
            guard plain.count==base.count,zip(plain,base).filter({$0 != $1}).count<=max(1,base.count/4) else {continue}
            var i=0
            var lastParticle:Int?
            for c in s {
                if c=="的" {
                    if lastParticle != i {particles[i]+=1;lastParticle=i}
                }
                else {counts[i][c,default:0]+=1;i+=1}
            }
            valid+=1
        }
        guard valid>=2 else {return original}
        var value="",i=0,previous:Character?
        for c in original {
            defer {previous=c}
            if c=="的" {value.append(c);continue}
            if let previous,previous != "的",particles[i]>=2,
               previous.isLetter || "”」』》".contains(previous),c.isLetter || "“「『《".contains(c) {value+="的"}
            let winner=counts[i].max{$0.value<$1.value}
            if let winner,winner.value>valid/2,winner.value>=2,winner.key.isLetter,c.isLetter {
                value.append(winner.key)
            } else {value.append(c)}
            i+=1
        }
        return value
    }
    static func reread(_ line:PageInspection.EvidenceLine,in image:CGImage,options:RecognitionOptions,low:Int,second:String?)->String {
        let raw=line.text
        let suffix=#"(?:[.．·•…⋯。｡∙⋅‧・･●○◦﹒⋮︙‥\s]+[（(]?\d{1,5}[）)]?|[.．·•…⋯‧・･●○◦﹒⋮︙‥]+)$"#
        func body(_ text:String)->String {
            text.replacingOccurrences(of:suffix,with:"",options:.regularExpression)
                .replacingOccurrences(of:#"(?<=\p{Han})\s+(?=\p{Han})"#,with:"",options:.regularExpression)
        }
        let title=body(raw)
        guard title.count>=3,raw.hasPrefix(title),title.range(of:#"\p{Han}"#,options:.regularExpression) != nil else {return raw}
        let r=line.box,w=CGFloat(image.width),h=CGFloat(image.height)
        let hh=r.height*h
        let rect=CGRect(x:r.minX*w,y:(1-r.maxY)*h,width:r.width*w,height:hh)
            .insetBy(dx:-hh*0.22,dy:-hh*0.14).integral.intersection(CGRect(x:0,y:0,width:w,height:h))
        guard let crop=image.cropping(to:rect) else {return raw}
        var variants=[String]()
        if let second,second != raw {
            let other=body(second)
            if title.hasSuffix("："),String(title.dropLast())==other,second.range(of:ContentsLayout.leaders,options:.regularExpression) != nil {
                return other+String(raw.dropFirst(title.count))
            }
            variants.append(other)
        }
        let scale=min(2.4,max(1,64/CGFloat(crop.height)))
        for (floor,zoom) in [(0,scale),(low,scale*1.3),(max(0,low-42),scale*0.94)] {
            guard let strip=contrasted(crop,low:floor,high:246,scale:zoom,pad:10),
                  let lines=try? TextRecognition.request(strip,options:options,correction:false) else {continue}
            let value=body(lines.sorted{$0.box.minX<$1.box.minX}.map(\.text).joined())
            if !value.isEmpty {variants.append(value)}
            if variants.count==2 && variants.allSatisfy({$0==title}) {break}
        }
        var fixed=consensus(title,variants)
        for value in variants {
            if let longer=ContentsRegionRecognizer.confirmedTitle(fixed,value) {fixed=longer}
        }
        return fixed+String(raw.dropFirst(title.count))
    }
}
