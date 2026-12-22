import AppKit
import Vision
import CoreML
import CoreImage

struct RecognitionOptions {
    var language: String
    var layout: String
    static let languages = [("auto","自动语言"),("zh-Hans","简体中文"),("zh-Hant","繁體中文"),("ja-JP","日本語"),("en-US","English")]
    static let layouts = [("auto","自动排版"),("horizontal","横排"),("vertical","竖排（从右至左）")]
    static var saved: Self { .init(language:UserDefaults.standard.string(forKey:"ocr.language") ?? "auto",layout:UserDefaults.standard.string(forKey:"ocr.layout") ?? "auto") }
    func save() { UserDefaults.standard.set(language,forKey:"ocr.language"); UserDefaults.standard.set(layout,forKey:"ocr.layout") }
}
final class RecognitionControls {
    let language = NSPopUpButton(), layout = NSPopUpButton()
    init() {
        language.addItems(withTitles:RecognitionOptions.languages.map(\.1)); layout.addItems(withTitles:RecognitionOptions.layouts.map(\.1))
        let saved = RecognitionOptions.saved
        language.selectItem(at:RecognitionOptions.languages.firstIndex(where:{$0.0 == saved.language}) ?? 0)
        layout.selectItem(at:RecognitionOptions.layouts.firstIndex(where:{$0.0 == saved.layout}) ?? 0)
        language.toolTip = "自动语言优先保留原文字形；识别不佳时可指定繁体、日文或英文。"
        layout.toolTip = "竖排按右列至左列、每列从上至下识别；混排可用框选识别缩小范围。"
    }
    var options: RecognitionOptions {
        let value = RecognitionOptions(language:RecognitionOptions.languages[max(0,language.indexOfSelectedItem)].0,layout:RecognitionOptions.layouts[max(0,layout.indexOfSelectedItem)].0)
        value.save(); return value
    }
}

/// Shared local OCR. Reflow upright vertical glyphs instead of rotating the glyphs sideways.
enum TextRecognition {
    static func useCPU(_ request:VNRecognizeTextRequest) {
        if let devices=try? request.supportedComputeStageDevices {
            for (stage,choices) in devices {
                if let cpu=choices.first(where:{if case .cpu = $0 {return true};return false}) {request.setComputeDevice(cpu,for:stage)}
            }
        }
    }
    // Multiple reading, naming and correction windows share the same Vision service.
    private static let capacity=DispatchSemaphore(value:2)
    static func request(_ image: CGImage,options: RecognitionOptions, orientation: CGImagePropertyOrientation = .up,correction:Bool=true) throws -> [PageInspection.EvidenceLine] {
        capacity.wait();defer {capacity.signal()}
        let request = VNRecognizeTextRequest(); request.recognitionLevel = .accurate; request.usesLanguageCorrection = correction
        let supported = try request.supportedRecognitionLanguages()
        let preferred = options.language == "auto" ? ["zh-Hant","zh-Hans","ja-JP","en-US","fr-FR","de-DE","ko-KR"] : [options.language,"en-US"]
        request.recognitionLanguages = preferred.filter { supported.contains($0) }
        request.automaticallyDetectsLanguage = options.language == "auto"
        request.customWords = ["文库","丛书","出版社","书名","出版日期","頁數","文庫","叢書","書名","出版者","著者","発行所","発行日","シリーズ","ISBN"]
        request.minimumTextHeight = 0.004
        do {try VNImageRequestHandler(cgImage:image,orientation:orientation,options:[:]).perform([request])}
        catch {useCPU(request);try VNImageRequestHandler(cgImage:image,orientation:orientation,options:[:]).perform([request])}
        return (request.results ?? []).compactMap { observation in
            guard let value = observation.topCandidates(1).first else { return nil }
            let b = observation.boundingBox,box: CGRect
            switch orientation {
            case .right: box = CGRect(x:1-b.maxY,y:b.minX,width:b.height,height:b.width)
            case .left: box = CGRect(x:b.minY,y:1-b.maxX,width:b.height,height:b.width)
            default:box = b
            }
            return .init(text:value.string,box:box,confidence:value.confidence,vertical:orientation != .up)
        }
    }
    /// Estimate page contrast from a bounded thumbnail; only OCR gets adjusted pixels.
    static func enhanced(_ image:CGImage)->CGImage? {
        let w=256,h=max(1,Int(Double(image.height)*256/Double(image.width)))
        guard h<=4096 else{return nil}
        var pixels=[UInt8](repeating:255,count:w*h)
        let ok=pixels.withUnsafeMutableBytes { ptr -> Bool in
            guard let c=CGContext(data:ptr.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0) else{return false}
            c.draw(image,in:CGRect(x:0,y:0,width:w,height:h));return true
        }
        guard ok else{return nil}
        var histogram=[Int](repeating:0,count:256);for p in pixels {histogram[Int(p)]+=1}
        var total=0,low=0,high=255
        for i in 0..<256 {total+=histogram[i];if total>max(1,pixels.count/1000){low=i;break}}
        total=0;for i in (0..<256).reversed(){total+=histogram[i];if total>max(1,pixels.count/1000){high=i;break}}
        guard high-low>=8,low>100 else{return nil}
        let scale=255.0/Double(high-low),bias = -Double(low)/Double(high-low)
        let input=CIImage(cgImage:image).applyingFilter("CIColorControls",parameters:[kCIInputSaturationKey:0])
        let adjusted=input.applyingFilter("CIColorMatrix",parameters:["inputRVector":CIVector(x:scale,y:0,z:0,w:0),"inputGVector":CIVector(x:0,y:scale,z:0,w:0),"inputBVector":CIVector(x:0,y:0,z:scale,w:0),"inputBiasVector":CIVector(x:bias,y:bias,z:bias,w:0)])
        return CIContext(options:[.cacheIntermediates:false]).createCGImage(adjusted,from:input.extent)
    }
    private static func refined(_ image: CGImage,options: RecognitionOptions) throws -> [PageInspection.EvidenceLine] {
        var lines = try request(image,options:options),count = 0
        if let enhanced=enhanced(image),let retry=try? request(enhanced,options:options) {
            func score(_ values:[PageInspection.EvidenceLine])->Double {values.reduce(0){$0+Double($1.text.filter {$0.isLetter || $0.isNumber}.count)*Double($1.confidence)}}
            if score(retry)>score(lines)*1.05 {lines=retry}
        }
        for index in lines.indices {
            let line = lines[index]
            guard count<8,line.confidence<0.35,line.text.count>=4,line.box.width>line.box.height*2 else { continue }
            let b = line.box.insetBy(dx:-0.005,dy:-0.004).intersection(CGRect(x:0,y:0,width:1,height:1))
            guard let crop = image.cropping(to:CGRect(x:b.minX*CGFloat(image.width),y:(1-b.maxY)*CGFloat(image.height),width:b.width*CGFloat(image.width),height:b.height*CGFloat(image.height)).integral) else { continue }
            count += 1
            let scale = max(1,min(3,1800/CGFloat(crop.width))),w = max(1,Int(CGFloat(crop.width)*scale)),h = max(1,Int(CGFloat(crop.height)*scale))
            guard let context = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
            context.interpolationQuality = .high;context.draw(crop,in:CGRect(x:0,y:0,width:w,height:h))
            guard let enlarged = context.makeImage(),let retry = try? request(enlarged,options:options),!retry.isEmpty else { continue }
            let text = ordered(retry).map(\.text).joined(separator:" "),confidence = retry.map(\.confidence).reduce(0,+)/Float(retry.count)
            guard confidence>line.confidence,text.count>=line.text.count*3/4,text.count<=line.text.count*5/4+2 else { continue }
            lines[index] = .init(text:text,box:line.box,confidence:confidence)
        }
        return lines
    }
    static func ordered(_ lines: [PageInspection.EvidenceLine]) -> [PageInspection.EvidenceLine] {
        if lines.filter(\.vertical).count>lines.count/2 {
            return lines.sorted { abs($0.box.midX-$1.box.midX)>0.015 ? $0.box.midX>$1.box.midX : $0.box.midY>$1.box.midY }
        }
        return lines.sorted { abs($0.box.midY-$1.box.midY)>0.012 ? $0.box.midY>$1.box.midY : $0.box.minX<$1.box.minX }
    }
    static func lines(_ image: CGImage,options: RecognitionOptions = .saved) throws -> [PageInspection.EvidenceLine] {
        let horizontal = try refined(image,options:options)
        let nativeText = horizontal.map(\.text).joined(separator:" ")
        let latin = nativeText.filter { $0.isASCII && $0.isLetter }.count
        if (options.layout != "vertical" || options.language == "en-US"), nativeText.range(of:"[\\p{Han}\\p{Hiragana}\\p{Katakana}]",options:.regularExpression) == nil,latin>20,horizontal.filter({$0.text.count>=4}).count>=2 {
            // Vision already understands rotated Latin lines. Reflowing those letters would scramble words.
            return horizontal.map { .init(text:$0.text,box:$0.box,confidence:$0.confidence,vertical:$0.box.height>$0.box.width*2) }
        }
        // Latin vertical headings are commonly rotated as a whole rather than set glyph by glyph.
        if options.language == "en-US",options.layout != "horizontal" {
            func score(_ lines: [PageInspection.EvidenceLine]) -> Float {
                lines.reduce(0) { partial,line in
                    let label = line.text.range(of:"(?i)^(?:Title|Author|Publisher|Series|Publication date|Pages|ISBN)[ :：]",options:.regularExpression) != nil
                    return partial+Float(line.text.filter {$0.isLetter || $0.isNumber}.count)*line.confidence+(label ? 60 : 0)
                }
            }
            let rotations = [CGImagePropertyOrientation.left,.right].compactMap { try? request(image,options:options,orientation:$0) }
            if let best = rotations.max(by:{score($0)<score($1)}),score(best)>score(horizontal)*1.02 { return ordered(best) }
        }
        guard options.layout != "horizontal" else { return ordered(horizontal) }
        let columns = verticalColumns(image,forced:options.layout == "vertical")
        guard !columns.isEmpty else { return ordered(horizontal) }
        var result = horizontal
        for column in columns.prefix(24) {
            if options.layout == "auto" {
                let box = CGRect(x:column.minX/CGFloat(image.width),y:1-column.maxY/CGFloat(image.height),width:column.width/CGFloat(image.width),height:column.height/CGFloat(image.height))
                let crossings = horizontal.filter { $0.text.count>=4 && $0.confidence>=0.4 && $0.box.width>box.width*2 && $0.box.intersects(box) }
                if crossings.count>=2 { continue }
            }
            guard let parts = verticalParts(image, column: column),
                  let row = plainColumn(parts) ?? horizontalRow(parts.image, width: parts.width, height: parts.height, cells: parts.title) else { continue }
            let columnOptions = RecognitionOptions(language: parts.hasLeader && options.language == "auto" ? "zh-Hant" : options.language, layout: options.layout)
            guard var recognized = try? request(row, options: columnOptions) else {continue}
            func joined(_ lines: [PageInspection.EvidenceLine]) -> String {
                ordered(lines).map(\.text).joined().replacingOccurrences(
                    of: #"(?<=\p{Han})\s+(?=\p{Han})"#, with: "", options: .regularExpression)
            }
            var text = joined(recognized)
            if let retry=try? request(row,options:columnOptions,correction:false),retry.allSatisfy({$0.confidence>=0.65}),
               let longer=ContentsRegionRecognizer.confirmedTitle(text,joined(retry)) {text=longer}
            if let recovered=try? reflowTitle(parts,original:text,options:columnOptions) {text=recovered}
            if let digits=compactDigits(parts) {
                text += "……" + digits
            } else if !parts.number.isEmpty {
                if let numberImage = horizontalRow(parts.image, width: parts.width, height: parts.height, cells: parts.number) {
                    let tail = (try? request(numberImage, options: columnOptions)) ?? []
                    if let first = ChinesePageNumber.parse(text), joined(tail).count >= 2, ChinesePageNumber.parse(joined(tail)) == nil {
                        recognized = tail
                        text = joined(tail) + "……" + first
                    } else if let digits = pageDigits(parts, recognized: joined(tail), options: columnOptions) {
                        text += "……" + digits
                    }
                }
            }
            guard text.count >= 2 && text.contains(where: \.isLetter) else { continue }
            let confidence = recognized.map(\.confidence).reduce(0,+)/Float(max(1,recognized.count))
            let box = CGRect(x:column.minX/CGFloat(image.width),y:1-column.maxY/CGFloat(image.height),width:column.width/CGFloat(image.width),height:column.height/CGFloat(image.height))
            // In automatic mode require actual vertical geometry. Horizontal body text is retained.
            result.removeAll { box.insetBy(dx:-0.005,dy:-0.005).contains(CGPoint(x:$0.box.midX,y:$0.box.midY)) }
            result.append(.init(text:text,box:box,confidence:confidence,vertical:true))
        }
        return ordered(result)
    }
    static func runs(_ counts: [Int],threshold: Int,gap: Int) -> [Range<Int>] {
        let active = counts.indices.filter { counts[$0]>=threshold }
        guard let first = active.first else { return [] }
        var output: [Range<Int>] = [], start = first, end = first
        for index in active.dropFirst() {
            if index-end>gap+1 { output.append(start..<end+1); start = index }
            end = index
        }
        output.append(start..<end+1); return output
    }
    static func pixels(_ image: CGImage,maxSide: CGFloat = 1800) -> (Int,Int,[UInt8])? {
        let scale = min(1,maxSide/CGFloat(max(image.width,image.height))),w = max(1,Int(CGFloat(image.width)*scale)),h = max(1,Int(CGFloat(image.height)*scale))
        var data = [UInt8](repeating:255,count:w*h)
        let ok = data.withUnsafeMutableBytes { bytes -> Bool in
            guard let c = CGContext(data:bytes.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue) else { return false }
            c.setFillColor(gray:1,alpha:1); c.fill(CGRect(x:0,y:0,width:w,height:h)); c.draw(image,in:CGRect(x:0,y:0,width:w,height:h)); return true
        }
        return ok ? (w,h,data) : nil
    }
    static func verticalColumns(_ image: CGImage,forced: Bool) -> [CGRect] {
        guard let (w,h,data) = pixels(image) else { return [] }
        var projection = [Int](repeating:0,count:w)
        for y in 0..<h { for x in 0..<w where data[y*w+x]<160 { projection[x] += 1 } }
        let bands = runs(projection,threshold:max(5,h/180),gap:max(2,w/250))
        var output: [CGRect] = []
        for band in bands where band.count>=max(7,w/200) && band.count<w/5 {
            var rows = [Int](repeating:0,count:h)
            for y in 0..<h { for x in band where data[y*w+x]<160 { rows[y] += 1 } }
            let spans = runs(rows,threshold:max(2,band.count/15),gap:max(1,band.count/8))
            guard let first = spans.first,let last = spans.last else { continue }
            let height = last.upperBound-first.lowerBound
            let glyphs = spans.filter {$0.count>=band.count/3 && $0.count<=band.count*2}
            let hasLeader = leader(in: rows, width: band.count) != nil
            let longEnough = height > band.count * 3 || (forced && spans.count >= 2 && height > band.count * 2)
            guard longEnough, forced || hasLeader || (glyphs.count >= 4 && Double(glyphs.count) / Double(spans.count) > 0.65) else { continue }
            // Projection memory uses the same top-left pixel order as CGImage cropping.
            let sx = CGFloat(image.width)/CGFloat(w),sy = CGFloat(image.height)/CGFloat(h)
            output.append(CGRect(x:CGFloat(band.lowerBound)*sx,y:CGFloat(first.lowerBound)*sy,width:CGFloat(band.count)*sx,height:CGFloat(height)*sy).insetBy(dx:-2,dy:-2).intersection(CGRect(x:0,y:0,width:image.width,height:image.height)))
        }
        return output.sorted {$0.minX>$1.minX}
    }
    private static func leader(in rows: [Int], width: Int) -> Range<Int>? {
        let strokes = runs(rows, threshold: 1, gap: 0)
        var chain: [Range<Int>] = [], longest: Range<Int>?
        for stroke in strokes {
            let small = stroke.count <= max(2, width / 4) && (rows[stroke].max() ?? 0) <= max(3, width / 4)
            if let last = chain.last, stroke.lowerBound - last.upperBound > max(3, width / 2) { chain = [] }
            if !small { chain = []; continue }
            chain.append(stroke)
            if chain.count >= 6, let first = chain.first {
                let range = first.lowerBound..<stroke.upperBound
                if range.count >= width * 2, range.count > (longest?.count ?? 0) { longest = range }
            }
        }
        return longest
    }

    private struct VerticalParts {
        let image: CGImage
        let width: Int
        let height: Int
        let ink: [Int]
        let hasLeader: Bool
        let title: [Range<Int>]
        let number: [Range<Int>]
    }

    private static func verticalParts(_ image: CGImage, column: CGRect) -> VerticalParts? {
        guard let crop = image.cropping(to: column.integral),
              let (width, height, data) = pixels(crop, maxSide: 2400) else { return nil }
        var ink = [Int](repeating: 0, count: height)
        for y in 0..<height {
            for x in 0..<width where data[y * width + x] < 160 { ink[y] += 1 }
        }
        let dotted = leader(in: ink, width: width)
        let strokes = runs(ink, threshold: max(1, width / 25), gap: 0)
        let title = strokes.filter { $0.upperBound <= (dotted?.lowerBound ?? height) }
        guard !title.isEmpty else { return nil }
        let tall = title.filter { $0.count >= width / 2 }
        let pairs = zip(tall, tall.dropFirst())
        let distances = pairs.map { ($1.lowerBound + $1.upperBound - $0.lowerBound - $0.upperBound) / 2 }
            .filter { $0 >= width * 2 / 3 && $0 <= width * 3 / 2 }.sorted()
        let pitch = distances.isEmpty ? width : distances[distances.count / 2]
        var titleCells=[Range<Int>]()
        for next in cells(title,pitch:pitch,anchor:tall.first,ink:ink) {
            // A short title can lack a reliable pitch. Rejoin the two
            // halves of a glyph split across a very narrow white seam.
            if dotted != nil,let prior=titleCells.last,prior.count*3>=width,next.count*3>=width,
               next.lowerBound-prior.upperBound<=max(1,width/12),next.upperBound-prior.lowerBound<=width {
                titleCells[titleCells.count-1]=prior.lowerBound..<next.upperBound
            } else {titleCells.append(next)}
        }
        let tail = dotted.map { band in strokes.filter { $0.lowerBound >= band.upperBound } } ?? []
        let numberAnchor = tail.last.map { last in
            let lastGlyph = tail.reversed().prefix(while: { last.upperBound - $0.lowerBound <= pitch * 7 / 10 }).reversed()
            return (lastGlyph.first?.lowerBound ?? last.lowerBound)..<last.upperBound
        }
        let numberCells = cells(tail, pitch: pitch, anchor: numberAnchor, ink: ink)
        guard (2...80).contains(titleCells.count) || (dotted != nil && titleCells.count==1) else { return nil }
        return VerticalParts(image: crop, width: width, height: height, ink: ink, hasLeader: dotted != nil, title: titleCells, number: numberCells)
    }

    /// Choose baseline cuts through whitespace. A regular font pitch keeps the
    /// disconnected strokes in glyphs such as 三 together, including page numbers.
    private static func cells(_ strokes: [Range<Int>], pitch: Int, anchor: Range<Int>?, ink: [Int]) -> [Range<Int>] {
        guard let first = strokes.first, let last = strokes.last, pitch >= 5 else { return strokes }
        let ideal = anchor.map { ($0.lowerBound + $0.upperBound - pitch) / 2 } ?? first.lowerBound - pitch / 6
        let start = ideal - ((ideal - first.lowerBound + pitch) / pitch) * pitch
        var best: (Int, [Range<Int>])?
        for delta in (-pitch / 4)...(pitch / 4) {
            var slots = [Range<Int>](), penalty = abs(delta)
            var at = start + delta
            while at > first.lowerBound { at -= pitch }
            var index = 0
            while at < last.upperBound {
                var lower = Int.max, upper = 0
                while index < strokes.count, strokes[index].lowerBound < at + pitch {
                    let stroke = strokes[index]
                    let center = (stroke.lowerBound + stroke.upperBound) / 2
                    if center >= at + pitch { break }
                    lower = min(lower, stroke.lowerBound)
                    upper = max(upper, stroke.upperBound)
                    if stroke.lowerBound < at && at < stroke.upperBound { penalty += (ink[at] + 1) * 12 }
                    if stroke.lowerBound < at + pitch && at + pitch < stroke.upperBound { penalty += (ink[at + pitch] + 1) * 12 }
                    index += 1
                }
                if lower < upper {
                    if upper - lower > pitch + 2 { penalty += 8 }
                    slots.append(lower..<upper)
                }
                at += pitch
            }
            if index == strokes.count && (best == nil || penalty < best!.0) { best = (penalty, slots) }
        }
        return best?.1 ?? strokes
    }

    // Unruled columns use stroke grouping, which also handles text with
    // deliberately wide spacing and Japanese kana of uneven height.
    private static func plainColumn(_ parts: VerticalParts) -> CGImage? {
        guard !parts.hasLeader else { return nil }
        let spans = runs(parts.ink, threshold: max(2, parts.width / 15), gap: max(1, parts.width / 8))
        guard (3...80).contains(spans.count), let first = spans.first else { return nil }
        var cells: [Range<Int>] = [], start = first.lowerBound, end = first.upperBound
        for span in spans.dropFirst() {
            if span.upperBound - start <= Int(Double(parts.width) * 1.05) { end = span.upperBound }
            else { cells.append(start..<end); start = span.lowerBound; end = span.upperBound }
        }
        cells.append(start..<end)
        return horizontalRow(parts.image, width: parts.width, height: parts.height, cells: cells, enlarged: false)
    }

    private static func horizontalRow(_ crop: CGImage, width: Int, height: Int, cells: [Range<Int>], enlarged: Bool = true) -> CGImage? {
        guard !cells.isEmpty, cells.count <= 80 else { return nil }
        let size = enlarged ? max(46, min(128, width * 2)) : max(32, min(160, width))
        let padding = 6, canvasWidth = (size + padding) * cells.count + padding
        guard let context = CGContext(data: nil, width: canvasWidth, height: size + padding * 2, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: canvasWidth, height: size + padding * 2))
        if enlarged { context.interpolationQuality = .high }
        let scale = CGFloat(crop.height) / CGFloat(height)
        for (index, cell) in cells.enumerated() {
            let rect = CGRect(x: 0, y: CGFloat(cell.lowerBound) * scale, width: CGFloat(crop.width),
                              height: CGFloat(cell.count) * scale).integral
            guard let glyph = crop.cropping(to: rect) else { continue }
            let ratio = min(CGFloat(size) / CGFloat(glyph.width), CGFloat(size) / CGFloat(glyph.height))
            let w = CGFloat(glyph.width) * ratio, h = CGFloat(glyph.height) * ratio
            context.draw(glyph, in: CGRect(x: CGFloat(padding + index * (size + padding)) + (CGFloat(size) - w) / 2,
                                          y: CGFloat(padding) + (CGFloat(size) - h) / 2, width: w, height: h))
        }
        return context.makeImage()
    }

    /// Vertical brackets turn into strokes or waves when a column is reflowed.
    /// Restore only matched arches, and only if the remaining glyphs align.
    private static func reflowTitle(_ parts:VerticalParts,original:String,options:RecognitionOptions)throws->String? {
        let w=parts.width, cells=parts.title
        var marks=[Int:String]()
        if parts.hasLeader,w>=16,cells.contains(where:{$0.count*2<w}),
           let plane=FolioVision.Plane(parts.image,limit:2400),plane.w==w,plane.h==parts.height {
            var stack=[(Int,Int)]()
            for (i,cell) in cells.enumerated() where cell.count*6>=w && cell.count*5<=w*2 {
                func mean(_ x:Range<Int>)->Double? {
                    var n=0,sum=0
                    for y in cell {
                        for j in x where plane.p[y*w+j]<165 {sum+=y;n+=1}
                    }
                    return n>0 ? Double(sum)/Double(n):nil
                }
                guard let a=mean(w/10..<w/4),let b=mean(w*3/4..<w*9/10),
                      let mid=mean(w*4/10..<w*6/10) else {continue}
                let arch=(a+b)/2-mid
                guard abs(arch)>Double(w)*0.065,abs(a-b)<Double(w)*0.12 else {continue}
                if arch>0 {stack.append((i,cell.count))}
                else if let (j,h)=stack.popLast(),i>j+1,abs(h-cell.count)<=w/10 {
                    let pair=max(h,cell.count)*3>w ? ("《","》") : ((h+cell.count)*100>52*w ? ("〈","〉"):("（","）"))
                    marks[j]=pair.0;marks[i]=pair.1
                }
            }
        }
        let letters=cells.indices.filter{marks[$0]==nil}.map{cells[$0]}
        guard !letters.isEmpty,!marks.isEmpty || (parts.hasLeader && letters.count==1) ||
                (letters.count>=4 && original.count*3<letters.count*2) else {return nil}
        for enlarge in [false,true] {
            let sequence=letters.count==1 ? letters+letters+letters:letters
            guard let row=horizontalRow(parts.image,width:w,height:parts.height,cells:sequence,enlarged:enlarge) else {continue}
            let result=try request(row,options:options,correction:false)
            let value=ordered(result).map(\.text).joined().filter{!$0.isWhitespace}
            if letters.count==1 {
                if let c=value.first,c.isLetter,value.count>=2,value.allSatisfy({$0==c}) {return String(c)}
            } else if !marks.isEmpty && letters.count==value.count {
                var iter=value.makeIterator(),title=""
                for i in cells.indices {
                    if let mark=marks[i] {title+=mark}
                    else if let c=iter.next() {title.append(c)}
                }
                return title
            } else if marks.isEmpty,value.count>original.count,value.count<=letters.count+1 {return value}
        }
        return nil
    }

    /// Two square-width digits may occupy just one em vertically. Determine
    /// the tens from the spacing of the horizontal strokes before grouping.
    static func tensBars(_ spans:[Range<Int>],width w:Int,ink:[Int])->Int? {
        guard w>=20,spans.count>=3,let first=spans.first,let last=spans.last,
              (last.upperBound-first.lowerBound)*10>=8*w,last.upperBound-first.lowerBound<w*3/2 else {return nil}
        let bars=spans.prefix(3).prefix{$0.count<w/6 && (ink[$0].max() ?? 0)>w/2}
        guard bars.count>=2 else {return nil}
        let a=spans[1].lowerBound-first.lowerBound,b=spans[2].lowerBound-spans[1].lowerBound
        if bars.count==3,spans.count>=4,a*4<w,b*4<w,(a+b)*10>=3*w,(a+b)*10<=5*w {return 3}
        if a*100>=27*w,a*100<=40*w,
           spans.count>3 || bars.count==2 || a<b {return 2}
        return nil
    }

    /// Some editions flatten the folio type to half height. Split it
    /// independently of the full-size title font and ignore leader dots.
    private static func compactDigits(_ parts:VerticalParts)->String? {
        guard parts.hasLeader,let start=leader(in:parts.ink,width:parts.width)?.upperBound,
              let plane=FolioVision.Plane(parts.image,limit:2400),plane.w==parts.width,plane.h==parts.height else {return nil}
        let w=parts.width
        let strokes=runs(parts.ink,threshold:max(2,w/7),gap:0).filter{$0.lowerBound>=start && $0.upperBound>parts.height-w*2}
        let tens=tensBars(strokes,width:w,ink:parts.ink)
        // A very thin circular zero may be split into top and bottom arcs
        // by thresholding. Check for the two continuous sides in the raw ink.
        if let end=strokes.last?.upperBound {
            let bands=runs(parts.ink,threshold:2,gap:1).filter{$0.lowerBound>=start && $0.upperBound>=end-w}
            if bands.count>=2,let ring=bands.last,ring.count>w/3,ring.count*4<w*3 {
                let bar=bands[bands.count-2]
                let center=plane.rows(w*3/8..<w*5/8,ring)
                let middle=ring.lowerBound+ring.count/3..<ring.upperBound-ring.count/3
                if bar.count<w/6,(parts.ink[bar].max() ?? 0)>w/2,
                   middle.allSatisfy({center[$0]<=1 && parts.ink[$0]>=w/9}),
                   center[ring.lowerBound..<middle.lowerBound].contains(where:{$0>w/8}),
                   center[middle.upperBound..<ring.upperBound].contains(where:{$0>w/8}) {return String(tens ?? 1)+"0"}
            }
        }
        guard let first=strokes.first,let last=strokes.last,last.upperBound-first.lowerBound<w*3/2 else {return nil}
        var cells=[Range<Int>]()
        for stroke in strokes {
            if let previous=cells.last,stroke.lowerBound-previous.upperBound<=w*3/10 {
                cells[cells.count-1]=previous.lowerBound..<stroke.upperBound
            } else {cells.append(stroke)}
        }
        if let n=tens {
            cells=[first.lowerBound..<strokes[n-1].upperBound,strokes[n].lowerBound..<last.upperBound]
        }
        guard cells.count<=2,cells.allSatisfy({$0.count*4<w*3}) else {return nil}
        var digits=""
        for cell in cells {
            let lines=strokes.filter{cell.contains($0.lowerBound)}
            if lines.count<=3,lines.allSatisfy({$0.count<w/6 && parts.ink[$0].max() ?? 0>w/2}) {
                digits+=String(lines.count);continue
            }
            let mid=(cell.lowerBound+cell.upperBound)/2
            let center=(w*3/8)..<(w*5/8)
            let interior=plane.rows(center,cell)
            if cell.count>w/3,interior[mid]<=1,parts.ink[mid]>w/7,
               interior[cell.lowerBound..<mid].contains(where:{$0>w/8}),
               interior[mid..<cell.upperBound].contains(where:{$0>w/8}) {
                digits+="0";continue
            }
            guard cell.count>w/3,
                  let crop=plane.w==parts.image.width ? parts.image.cropping(to:CGRect(x:0,y:cell.lowerBound,width:w,height:cell.count)):nil,
                  let ctx=CGContext(data:nil,width:w,height:w,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0) else {return nil}
            ctx.draw(crop,in:CGRect(x:0,y:0,width:w,height:w))
            guard let im=ctx.makeImage(),let corrected=FolioVision.Plane(im),
                  let (n,quality)=corrected.digit(0..<w,0..<w,han:true),quality>0.61 else {return nil}
            let cross=parts.ink[cell.lowerBound..<mid].max() ?? 0
            digits+=(n==8 && cross>w*2/3) ? "6":String(n)
        }
        return digits.first=="0" ? nil:digits
    }

    private static func pageDigits(_ parts: VerticalParts, recognized: String, options: RecognitionOptions) -> String? {
        guard (1...5).contains(parts.number.count) else { return nil }
        let proposed = Array(ChinesePageNumber.parse(recognized) ?? "")
        let digits = parts.number.enumerated().compactMap { index, cell -> String? in
            let ink = Array(parts.ink[cell])
            let strokes = runs(ink, threshold: max(1, parts.width / 5), gap: 0)
            let edges = strokes.map { max(0, $0.lowerBound - 2)..<min(ink.count, $0.upperBound + 2) }
            let bridge = ink.enumerated().reduce(0) { sum, entry in
                edges.contains { $0.contains(entry.offset) } ? sum : sum + entry.element
            }
            if (1...3).contains(strokes.count), bridge <= parts.width / 5,
               strokes.allSatisfy({ $0.count <= max(4, parts.width / 5) && (ink[$0].max() ?? 0) >= parts.width / 2 }) {
                return String(strokes.count)
            }
            if parts.hasLeader,let plane=FolioVision.Plane(parts.image,limit:2400),
               plane.w==parts.width,plane.h==parts.height,
               let (n,confidence)=plane.digit(0..<parts.width,cell,han:true),confidence>0.74 {
                return String(n)
            }
            if proposed.count == parts.number.count { return String(proposed[index]) }
            // Isolated glyphs are often skipped by Vision's text detector.
            // A repeated strip supplies line geometry. Accept only agreement.
            guard let strip = horizontalRow(parts.image, width: parts.width, height: parts.height, cells: [cell, cell, cell]),
                  let observations = try? request(strip, options: options),
                  let repeated = ChinesePageNumber.parse(observations.map(\.text).joined()),
                  repeated.count == 3, Set(repeated).count == 1 else { return nil }
            return repeated.first.map(String.init)
        }
        return digits.count == parts.number.count ? digits.joined() : nil
    }
}

/// Converts common printed page numbers, both digit-by-digit (二〇三) and positional (二百零三).
enum ChinesePageNumber {
    static let characters = "〇零○一二兩两三四五六七八九十百千万萬壹貳贰參叁肆伍陸陆柒捌玖拾佰仟廿卅卌"

    static func parse(_ text: String) -> String? {
        let value = text.precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace }
        guard (1...12).contains(value.count) else { return nil }
        let groups = ["〇零○", "一壹", "二兩两貳贰", "三參叁", "四肆", "五伍", "六陸陆", "七柒", "八捌", "九玖"]
        func digit(_ character: Character) -> Int? {
            if character.isASCII { return character.wholeNumberValue }
            return groups.firstIndex { $0.contains(character) }
        }
        let decimal = value.compactMap(digit)
        if decimal.count == value.count, decimal.count <= 6 {
            let number = Int(decimal.map(String.init).joined()) ?? 0
            return number > 0 ? String(number) : nil
        }
        let units: [Character: Int] = ["十":10,"拾":10,"百":100,"佰":100,"千":1000,"仟":1000,"万":10000,"萬":10000]
        let tens: [Character: Int] = ["廿":20,"卅":30,"卌":40]
        var result = 0, section = 0, lastUnit = 10_000, pending: Int?, hasZero = false
        for (index, character) in value.enumerated() {
            if let digit = digit(character) {
                guard pending == nil, digit != 0 || ((section > 0 || result > 0) && !hasZero) else { return nil }
                if digit == 0 { hasZero = true }
                else { pending = digit }
            } else if let ten = tens[character], index == 0 {
                section = ten
                lastUnit = 10
            } else if let unit = units[character] {
                if unit == 10_000 {
                    guard result == 0, section > 0 || pending != nil else { return nil }
                    result = (section + (pending ?? 0)) * unit
                    section = 0
                    lastUnit = unit
                } else {
                    guard unit < lastUnit, pending != nil || (unit == 10 && index == 0) else { return nil }
                    section += (pending ?? 1) * unit
                    lastUnit = unit
                }
                pending = nil
                hasZero = false
            } else { return nil }
        }
        if pending != nil, lastUnit > 10, !hasZero { return nil }
        let number = result + section + (pending ?? 0)
        return (1...999_999).contains(number) ? String(number) : nil
    }
}
