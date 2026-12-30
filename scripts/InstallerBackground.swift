import AppKit

// Finder draws the two real file icons and their localized labels over this artwork.
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let version = CommandLine.arguments[2]
func color(_ hex:Int, _ alpha:CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255)/255, green: CGFloat((hex >> 8) & 255)/255,
            blue: CGFloat(hex & 255)/255, alpha:alpha)
}
func label(_ text:String, y:CGFloat, font:NSFont, ink:NSColor) {
    let attributes:[NSAttributedString.Key:Any] = [.font:font, .foregroundColor:ink]
    let size=(text as NSString).size(withAttributes:attributes)
    (text as NSString).draw(at:NSPoint(x:round((680-size.width)/2),y:y),withAttributes:attributes)
}
func artwork() {
    let rect=NSRect(x:0,y:0,width:680,height:416)
    NSGradient(starting:color(0xf3f4eb),ending:color(0xf8f8f3))!.draw(in:rect,angle:90)
    let ink=color(0x124b4c)
    // Fine overlapping curves echo the gutter and leaves of an open book.
    for edge in [CGFloat(0),CGFloat(680)] {
        let sign:CGFloat = edge==0 ? 1 : -1
        for n in 0...19 {
            let offset=CGFloat(n)
            let path=NSBezierPath()
            path.move(to:.init(x:edge,y:91-offset*4))
            path.curve(to:.init(x:340,y:4-offset*2),
                       controlPoint1:.init(x:edge+sign*94,y:24-offset*3.5),
                       controlPoint2:.init(x:340-sign*88,y:70-offset*2))
            path.lineWidth=0.9
            color(0x297670,0.28).setStroke()
            path.stroke()
        }
    }
    // A small ribbon, centered above the masthead.
    let ribbon=NSBezierPath()
    ribbon.move(to:.init(x:329,y:416))
    for p in [NSPoint(x:351,y:416),.init(x:351,y:380),.init(x:340,y:387),.init(x:329,y:380)]{ribbon.line(to:p)}
    ribbon.close()
    color(0xb35535).setFill()
    ribbon.fill()
    label("UVZ Reader Lab",y:326,font:.systemFont(ofSize:32,weight:.semibold),ink:ink)
    label("将左侧应用拖到右侧的“应用程序”文件夹",y:290,font:.systemFont(ofSize:16),ink:color(0x365c5b))
    let arrow=NSBezierPath()
    arrow.move(to:.init(x:293,y:198));arrow.line(to:.init(x:385,y:198))
    arrow.move(to:.init(x:371,y:212));arrow.line(to:.init(x:385,y:198));arrow.line(to:.init(x:371,y:184))
    arrow.lineCapStyle = .round;arrow.lineJoinStyle = .round;arrow.lineWidth=3.5
    color(0x1b706b).setStroke();arrow.stroke()
    label("版本 \(version)   ·   Apple 芯片   ·   macOS 14 及以上",y:64,
          font:.systemFont(ofSize:13,weight:.medium),ink:color(0x456565))
}
for scale in [1,2] {
    let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:680*scale,pixelsHigh:416*scale,
        bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    bitmap.size=NSSize(width:680,height:416)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:bitmap)
    artwork()
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using:.tiff,properties:[:])!.write(to:folder.appendingPathComponent("Install\(scale).tiff"))
}
