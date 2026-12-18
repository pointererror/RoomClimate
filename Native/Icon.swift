import AppKit

let destination = URL(fileURLWithPath:".local/Room.iconset")
try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:true)
for n in [16,32,128,256,512] {
    for scale in 1...2 {
        let side = n * scale
        let image = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:side,pixelsHigh:side,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:image)
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.scaleBy(x:CGFloat(side)/512,y:CGFloat(side)/512)
        let box = NSBezierPath(roundedRect:NSRect(x:46,y:46,width:420,height:420),xRadius:99,yRadius:99)
        let top = NSColor(srgbRed:0.15,green:0.66,blue:0.55,alpha:1)
        let bottom = NSColor(srgbRed:0.02,green:0.22,blue:0.23,alpha:1)
        NSGradient(starting:bottom,ending:top)!.draw(in:box,angle:65)
        let symbol = NSImage(systemSymbolName:"wind",accessibilityDescription:nil)!
        let rect = NSRect(x:111,y:135,width:290,height:242)
        ctx.beginTransparencyLayer(auxiliaryInfo:nil)
        symbol.draw(in:rect)
        ctx.setBlendMode(.sourceIn)
        NSColor.white.setFill()
        rect.fill(using:.sourceIn)
        ctx.endTransparencyLayer()
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(n)x\(n)" + (scale == 2 ? "@2x" : "") + ".png"
        try image.representation(using:.png,properties:[:])!.write(to:destination.appendingPathComponent(name))
    }
}
