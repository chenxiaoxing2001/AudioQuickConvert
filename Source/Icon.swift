import AppKit
@main struct Icon {
 static func main() throws {
 for n in [16,32,128,256,512] {
 for scale in [1,2]{
 let size=n*scale
 let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:size,pixelsHigh:size,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
 NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:rep)
 let ctx=NSGraphicsContext.current!.cgContext
 ctx.scaleBy(x:CGFloat(size)/1024,y:CGFloat(size)/1024)
 let rect=NSRect(x:84,y:84,width:856,height:856)
 let path=NSBezierPath(roundedRect:rect,xRadius:196,yRadius:196)
 NSGradient(starting:NSColor(srgbRed:0.03,green:0.21,blue:0.36,alpha:1),ending:NSColor(srgbRed:0.05,green:0.79,blue:0.68,alpha:1))!.draw(in:path,angle:65)
 NSColor.white.setFill()
 for (i,h) in [88,216,384,224,130,262,94].enumerated(){
 NSBezierPath(roundedRect:NSRect(x:244+i*80,y:512-h/2,width:56,height:h),xRadius:28,yRadius:28).fill()
 }
 NSColor.white.setStroke()
 for _ in 0..<2{
 let line=NSBezierPath();line.lineWidth=40;line.lineCapStyle = .round;line.lineJoinStyle = .round
 line.move(to:NSPoint(x:315,y:750));line.curve(to:NSPoint(x:740,y:724),controlPoint1:NSPoint(x:420,y:840),controlPoint2:NSPoint(x:624,y:854))
 line.move(to:NSPoint(x:645,y:719));line.line(to:NSPoint(x:746,y:719));line.line(to:NSPoint(x:746,y:820));line.stroke()
 ctx.translateBy(x:1024,y:1024);ctx.rotate(by:.pi)
 }
 NSGraphicsContext.current=nil
 try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"work/App.iconset/icon_\(n)x\(n)"+(scale==2 ? "@2x":"")+".png"))
 }
 }
 }
}
