import AppKit
import CoreText

/// A second, geometry-only reading for isolated printed digits. In particular,
/// a horizontal stroke in vertical type must not become the Latin digit 1.
enum FolioVision {
    struct Plane {
        let w:Int,h:Int,p:[UInt8]
        init?(_ image:CGImage,limit:CGFloat=4096) {
            guard let (width,height,data)=TextRecognition.pixels(image,maxSide:limit) else {return nil}
            w=width;h=height;p=data
        }
        func rows(_ xs:Range<Int>,_ ys:Range<Int>,cut:Int=177)->[Int] {
            var counts=[Int](repeating:0,count:h)
            for y in ys {for x in xs where p[y*w+x]<cut {counts[y]+=1}}
            return counts
        }
        func cols(_ xs:Range<Int>,_ ys:Range<Int>,cut:Int=177)->[Int] {
            var counts=[Int](repeating:0,count:w)
            for y in ys {for x in xs where p[y*w+x]<cut {counts[x]+=1}}
            return counts
        }
        func feature(_ xs:Range<Int>,_ ys:Range<Int>)->[Float]? {
            var x0=w,x1=0,y0=h,y1=0
            for y in ys {for x in xs where p[y*w+x]<180 {
                x0=min(x,x0);x1=max(x,x1);y0=min(y,y0);y1=max(y,y1)
            }}
            guard x0<=x1,y0<=y1 else {return nil}
            let a=x1-x0+1,b=y1-y0+1
            var vector=[Float](repeating:0,count:256)
            let scale=13/Float(max(a,b))
            for y in y0...y1 {for x in x0...x1 where p[y*w+x]<218 {
                let xx=7.5+Float(2*x-x0-x1)*scale/2,yy=7.5+Float(2*y-y0-y1)*scale/2
                let ix=Int(xx),iy=Int(yy),dx=xx-Float(ix),dy=yy-Float(iy)
                guard ix>=0,ix<15,iy>=0,iy<15 else {continue}
                let i=iy*16+ix,v=Float(255-p[y*w+x])
                vector[i]+=v*(1-dx)*(1-dy);vector[i+1]+=v*dx*(1-dy)
                vector[i+16]+=v*(1-dx)*dy;vector[i+17]+=v*dx*dy
            }}
            let norm=sqrt(vector.reduce(Float(0)){$0+$1*$1})
            return vector.map{$0/norm}
        }
        func digit(_ xs:Range<Int>,_ ys:Range<Int>,han:Bool)->(Int,Float)? {
            guard let v=feature(xs,ys) else {return nil}
            var best:Float=0,id=0
            for (digit,ref) in (han ? chinese:western) {
                var dot:Float=0
                for i in 0..<256 {dot+=v[i]*ref[i]}
                if dot>best {best=dot;id=digit}
            }
            return (id,best)
        }
    }
    static func glyphs(_ names:[String],_ digits:String)->[(Int,[Float])] {
        var results=[(Int,[Float])]()
        for name in names {
            let font=CTFontCreateWithName(name as CFString,60,nil)
            for (i,c) in digits.enumerated() {
                guard let ctx=CGContext(data:nil,width:96,height:96,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0) else {continue}
                ctx.setFillColor(gray:1,alpha:1);ctx.fill(CGRect(x:0,y:0,width:96,height:96))
                let line=CTLineCreateWithAttributedString(NSAttributedString(string:String(c),attributes:[.font:font]))
                ctx.setFillColor(gray:0,alpha:1);ctx.textPosition=CGPoint(x:16,y:22);CTLineDraw(line,ctx)
                if let im=ctx.makeImage(),let v=Plane(im)?.feature(0..<96,0..<96){results.append((i,v))}
            }
        }
        return results
    }
    static let chinese=glyphs(["Songti SC","STSong","PingFangSC-Light","Kaiti SC"],"〇一二三四五六七八九")
    static let western=glyphs(["TimesNewRomanPSMT","TimesNewRomanPS-ItalicMT","ArialMT","HelveticaNeue","Georgia","Baskerville-Italic","Arial-BoldMT","HelveticaNeue-Bold","TimesNewRomanPS-BoldMT"],"0123456789")
    static func vertical(_ image:CGImage)->Int? {
        let w=image.width,h=image.height
        guard w>=250,h>=350,h>w else {return nil}
        var results=Set<Int>()
        let side=w/8
        for x in [0,w-side] {
            guard let crop=image.cropping(to:CGRect(x:x,y:h*55/100,width:side,height:h*44/100)),let plane=Plane(crop) else {continue}
            let all=0..<plane.h
            let xs=TextRecognition.runs(plane.cols(0..<plane.w,all),threshold:2,gap:max(1,plane.w/50))
            for col in xs where col.count>=max(8,plane.w/13) && col.count<=plane.w/3 {
                let ink=plane.rows(col,all)
                let bands=TextRecognition.runs(ink,threshold:1,gap:col.count)
                guard bands.count<=2 else {continue}
                for band in bands where band.lowerBound>plane.h/5 && band.count>=col.count && band.count<col.count*6 {
                    if let n=columnDigits(plane,col,band),n>0 {results.insert(n)}
                }
            }
        }
        return results.count==1 ? results.first:nil
    }
    static func columnDigits(_ plane:Plane,_ col:Range<Int>,_ band:Range<Int>)->Int? {
        var best:Float=0,value:Int?
        let ink=plane.rows(col,band)
        for count in 1...5 {
            let size=Double(col.count)
            guard Double(band.count)/size>=Double(count)-1.12,Double(band.count)/size<=Double(count)*1.46 else {continue}
            for pitch in [1.04,1.10,1.16,1.22,1.32,1.42] {
                for pad in [0.03,0.18,0.42,0.49] {
                    let top=Double(band.lowerBound)-size*pad
                    let end=top+size*pitch*Double(count)
                    guard end>=Double(band.upperBound)-1,end-Double(band.upperBound)<size*0.65 else {continue}
                    var score:Float=0,n=0
                    for i in 0..<count {
                        let a=max(band.lowerBound,Int((top+Double(i)*size*pitch).rounded()))
                        let b=min(band.upperBound,Int((top+Double(i+1)*size*pitch).rounded()))
                        guard b>a, (i==0 || ink[a]<max(3,col.count/6)),
                              let (d,match)=plane.digit(col,a..<b,han:true),match>0.65,(i>0 || d>0) else {break}
                        score+=match;n=n*10+d
                        if i==count-1 && score/Float(count)>best {best=score/Float(count);value=n}
                    }
                }
            }
        }
        return best>=0.75 ? value:nil
    }
    /// Read separated Latin digits in their original orientation. Vision can
    /// rotate an isolated folio and interpret e.g. 66 as 99.
    static func decimal(_ plane:Plane,_ rect:Range<Int>,_ band:Range<Int>,minimum:Float=0.73)->(String,Float)? {
        var best:(String,Float)?
        let counts=plane.cols(rect,band,cut:219)
        for gap in Set([0,1,band.count/9,band.count/6]).sorted() {
            let pieces=TextRecognition.runs(counts,threshold:1,gap:gap).filter{$0.count>=max(1,band.count/12)}
            guard !pieces.isEmpty,pieces.count<=5 else {continue}
            var value="",score:Float=0
            for part in pieces {
                guard part.count<=band.count,part.count*4>=band.count,
                      let (n,c)=plane.digit(part,band,han:false),c>minimum-0.1 else {break}
                if n != 1 && part.count*2<band.count {break}
                value+=String(n);score+=c
            }
            let quality=score/Float(pieces.count)
            if value.count==pieces.count,quality>=minimum,quality>(best?.1 ?? 0) {best=(value,quality)}
        }
        // Thin serifs and paper noise can split a single zero in two.
        // Compare complete, equally spaced cells as an independent segmentation.
        guard let first=counts.firstIndex(where:{$0>1}),let last=counts.lastIndex(where:{$0>1}) else {return best}
        let width=last-first+1
        for k in 1...5 where width*10>=band.count*k*5 && width*10<=band.count*k*10 {
            var result="",total:Float=0
            for i in 0..<k {
                let cell=(first+i*width/k)..<(first+(i+1)*width/k)
                guard let (n,c)=plane.digit(cell,band,han:false),c>minimum-0.1 else {break}
                result+=String(n);total+=c
            }
            let score=total/Float(k)
            if result.count==k,score>=minimum,score+0.035>(best?.1 ?? 0) {best=(result,score)}
        }
        return best
    }
    // These are candidates, never standalone readings. Headers often have a
    // tall divider or a slash that joins the number to the running title.
    static func narrow(_ image:CGImage, samples:inout [CGImage])->Set<Int> {
        let w=image.width,h=image.height
        guard w>=300,h>w else {return []}
        var result=Set<Int>()
        let side=w*27/100
        for x in [0,w-side] {
            if let crop=image.cropping(to:CGRect(x:x,y:h/2,width:side,height:h*45/100)),let p=Plane(crop) {
                let all=0..<p.h
                let columns=TextRecognition.runs(p.cols(0..<p.w,all),threshold:2,gap:max(1,w/450))
                for col in columns where col.count>=max(6,w/94) && col.count<=w/25 && col.lowerBound>1 && col.upperBound<p.w-1 {
                    let bands=TextRecognition.runs(p.rows(col,all),threshold:1,gap:col.count)
                    guard bands.count==1,let b=bands.first,b.lowerBound>p.h/3,b.count<col.count*6 else {continue}
                    if let n=columnDigits(p,col,b),n>0 {result.insert(n)}
                }
            }
            // Some side heads print the folio underneath a vertical series
            // title. Only use an isolated final cluster in a narrow margin.
            let edge=w/7
            if let crop=image.cropping(to:CGRect(x:x==0 ? 0:w-edge,y:h/12,width:edge,height:h/2)),let p=Plane(crop) {
                let all=0..<p.h
                for col in TextRecognition.runs(p.cols(0..<p.w,all),threshold:2,gap:max(1,w/450))
                    where col.count>=max(6,w/100) && col.count<=w/25 && col.lowerBound>1 && col.upperBound<p.w-1 {
                    let bands=TextRecognition.runs(p.rows(col,all),threshold:1,gap:col.count*3/2)
                        .filter{$0.count>col.count/4}
                    guard bands.count==2,bands[0].count>col.count*4,
                          let b=bands.last,b.count<=col.count*6,b.upperBound<p.h-col.count else {continue}
                    if let n=columnDigits(p,col,b),n>0 {result.insert(n)}
                }
            }
            for y in [0,h-h/7] {
                guard let crop=image.cropping(to:CGRect(x:x,y:y,width:side,height:h/7)),let p=Plane(crop) else {continue}
                let all=0..<p.h
                let projection=p.cols(0..<p.w,all,cut:214)
                var rows=Array(repeating:0,count:p.h)
                for a in projection.indices where projection[a]<w/23 {
                    for b in all where p.p[b*p.w+a]<214 {rows[b]+=1}
                }
                let bands=TextRecognition.runs(rows,threshold:max(2,w/510),gap:2)
                for band in (y==0 ? bands:Array(bands.reversed())).prefix(4) {
                    let size=band.count
                    guard size>=max(7,w/115),size<=w/25 else {continue}
                    let cols=p.cols(0..<p.w,band,cut:218)
                    let parts=TextRecognition.runs(cols,threshold:1,gap:1).filter{$0.count>=size/6}
                    let outer=x==0 ? parts:Array(parts.reversed())
                    guard let first=outer.first,first.lowerBound>2,first.upperBound<p.w-2 else {continue}
                    // Take only the whole outside group, never each possible
                    // prefix of the digits. Ignore a neighbouring rule.
                    var span=first
                    for piece in outer.dropFirst().prefix(4) {
                        let rect=min(piece.lowerBound,first.lowerBound)..<max(first.upperBound,piece.upperBound)
                        guard piece.count<=size,rect.count<=size*4,
                              rect.count-span.count-piece.count<=size/5 else {break}
                        span=rect
                    }
                    guard span.count>=size/2,span.count<=size*4 else {continue}
                    // Trim the number itself. A tall divider in the same
                    // row must not determine the character height.
                    let ink=p.rows(span,band,cut:212)
                    guard let top=ink.firstIndex(where:{$0>1}),let bottom=ink.lastIndex(where:{$0>1}),
                          bottom-top>=max(5,size/3) else {continue}
                    let body=top..<(bottom+1)
                    if let (digits,_)=decimal(p,span,body,minimum:0.71),let n=Int(digits),n>0,n<10000 {
                        result.insert(n)
                    }
                    if samples.count<8 {
                        let pad=max(1,size/10)
                        if let im=crop.cropping(to:CGRect(x:span.lowerBound-pad,y:top-pad,width:span.count+2*pad,height:body.count+2*pad)) {samples.append(im)}
                    }
                    break
                }
            }
        }
        return result
    }
    // Isolate the outer number from the running head, including small pale
    // scans. Do not supply an expected number to the recognition request.
    static func isolatedNumbers(_ image:CGImage)->Set<Int> {
        let w=image.width,h=image.height,band=h/8
        guard w>=300,band>=45 else {return []}
        var samples=[CGImage]()
        var extra=[CGImage]()
        let geometry=narrow(image,samples:&extra)
        for y in [0,h-band] {
            guard let strip=image.cropping(to:CGRect(x:0,y:y,width:w,height:band)),
                  let p=Plane(strip,limit:CGFloat(w)) else {continue}
            let rows=TextRecognition.runs(p.rows(0..<p.w,0..<p.h,cut:198),threshold:max(2,p.w/900),gap:1)
            for row in (y==0 ? rows:Array(rows.reversed())).prefix(5) {
                guard row.count>=max(6,w/130),row.count<w/20 else {continue}
                let groups=TextRecognition.runs(p.cols(0..<p.w,row,cut:198),threshold:max(1,row.count/13),gap:max(2,row.count*2/5)).filter{$0.count>row.count/5}
                guard groups.count<10 else {continue}
                for (j,g) in groups.enumerated() {
                    let left=j==0 && g.upperBound<w*30/100
                    let right=j==groups.count-1 && g.lowerBound>w*70/100
                    let center=groups.count==1 && g.lowerBound>w/3 && g.upperBound<w*2/3
                    guard (left || right || center),g.count<=row.count*4,g.lowerBound>w/100,g.upperBound<w-w/100 else {continue}
                    let pad=max(1,row.count/7)
                    let r=CGRect(x:g.lowerBound-pad,y:row.lowerBound-pad,width:g.count+2*pad,height:row.count+2*pad)
                    if let sample=strip.cropping(to:r) {samples.append(sample)}
                }
                if samples.count>=8 {break}
            }
        }
        samples.append(contentsOf:extra)
        guard !samples.isEmpty else {return geometry}
        let height=96*samples.count
        guard let ctx=CGContext(data:nil,width:384,height:height,bitsPerComponent:8,bytesPerRow:384,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0) else {return []}
        ctx.setFillColor(gray:1,alpha:1);ctx.fill(CGRect(x:0,y:0,width:384,height:height))
        ctx.interpolationQuality = .high
        for (j,img) in samples.enumerated() {
            let width=min(330,68*img.width/img.height)
            ctx.draw(img,in:CGRect(x:(384-width)/2,y:96*j+14,width:width,height:68))
        }
        if let buf=ctx.data?.assumingMemoryBound(to:UInt8.self) {
            for j in 0..<(384*height) {buf[j]=UInt8(clamping:(Int(buf[j])-86)*2)}
        }
        guard let chart=ctx.makeImage(),let observations=try? TextRecognition.request(chart,options:.init(language:"en-US",layout:"horizontal"),correction:false) else {return geometry}
        return geometry.union(observations.compactMap { item -> Int? in
            let value=item.text.trimmingCharacters(in:CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn:"|｜:：·•")))
            guard item.confidence>=0.85,value.count<=4,value.utf8.allSatisfy({(48...57).contains($0)}),
                  let n=Int(value),n>0,n<10000 else {return nil}
            return n
        })
    }
    static func footer(_ image:CGImage)->Int? {
        let width=image.width,h=image.height
        guard let clip=image.cropping(to:CGRect(x:0,y:h*89/100,width:width,height:h/10)),let p=Plane(clip) else {return nil}
        let lines=TextRecognition.runs(p.rows(0..<p.w,0..<p.h),threshold:max(2,p.w/1200),gap:max(1,p.w/500))
        for band in lines.reversed() where band.count>=max(8,p.w/150) && band.count<=p.w/13 {
            let strokes=TextRecognition.runs(p.cols(0..<p.w,band),threshold:max(1,band.count/12),gap:band.count)
            let groups=strokes.filter{$0.count>band.count/6}
            guard groups.count==1,let group=groups.first,group.count<=band.count*4 else {continue}
            if let (text,_)=decimal(p,group,band,minimum:0.715),let n=Int(text),n>0 {return n}
        }
        return nil
    }
    static func header(_ image:CGImage,bottom:Bool=false)->Int? {
        let w=image.width,h=image.height
        guard let clip=image.cropping(to:CGRect(x:0,y:bottom ? h*87/100:0,width:w,height:h*13/100)),let p=Plane(clip) else {return nil}
        let rows=TextRecognition.runs(p.rows(0..<p.w,0..<p.h),threshold:3,gap:max(1,p.w/600))
        var values=Set<Int>()
        for row in rows where row.count>p.w/100 && row.count<p.w/24 {
            let groups=TextRecognition.runs(p.cols(0..<p.w,row),threshold:2,gap:max(1,row.count/2))
            for g in groups where g.upperBound<p.w/4 || g.lowerBound>p.w*3/4 {
                if let (digits,_)=decimal(p,g,row,minimum:0.77),let n=Int(digits),n>0 {values.insert(n)}
            }
        }
        return values.count==1 ? values.first:nil
    }
}
