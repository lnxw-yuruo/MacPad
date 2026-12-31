import AppKit
import ImageIO
let root=URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
let source=CGImageSourceCreateWithData(try Data(contentsOf:root.appendingPathComponent("MacPad/Resources/AppIcon.icns")) as CFData,nil)!
func pixels(_ image: CGImage) -> Data {
 let c=CGContext(data:nil,width:image.width,height:image.height,bitsPerComponent:8,bytesPerRow:image.width*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
 c.clear(CGRect(x:0,y:0,width:image.width,height:image.height));c.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
 return Data(bytes:c.data!,count:image.width*image.height*4)
}
let names=[16:"icon_16x16",32:"icon_32x32",64:"icon_32x32@2x",128:"icon_128x128",256:"icon_256x256",512:"icon_512x512",1024:"icon_512x512@2x"]
var widths=Set<Int>()
for index in 0..<CGImageSourceGetCount(source) {
 let image=CGImageSourceCreateImageAtIndex(source,index,nil)!;widths.insert(image.width)
 let png=NSImage(contentsOf:root.appendingPathComponent("branding/AppIcon.iconset/"+names[image.width]!+".png"))!.cgImage(forProposedRect:nil,context:nil,hints:nil)!
 let a=pixels(image);let b=pixels(png)
 precondition(a==b,"ICNS pixel mismatch at \(image.width)")
 precondition(a[3]==0,"transparent outer corner required")
 let center=((image.height/2)*image.width+image.width/2)*4+3
 precondition(a[center]>250,"opaque central artwork required")
}
precondition(widths==Set(names.keys))
print("PASS: all ICNS resolutions decode identically to source PNGs, real transparent corners and opaque centers")
let w=960,h=520
let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:w,pixelsHigh:h,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
NSGraphicsContext.saveGraphicsState();NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:bitmap)!
NSColor(deviceWhite:0.97,alpha:1).setFill();NSRect(x:0,y:260,width:w,height:260).fill()
NSColor(deviceRed:0.06,green:0.09,blue:0.14,alpha:1).setFill();NSRect(x:0,y:0,width:w,height:260).fill()
for (variant,y) in [("light",290),("dark",30)] {
 let image=NSImage(contentsOf:root.appendingPathComponent("branding/macpad-lockup-\(variant)@2x.png"))!
 let scale=min(740/image.size.width,200/image.size.height)
 let fitted=NSSize(width:image.size.width*scale,height:image.size.height*scale)
 image.draw(in:NSRect(x:(CGFloat(w)-fitted.width)/2,y:CGFloat(y),width:fitted.width,height:fitted.height))
}
NSGraphicsContext.restoreGraphicsState()
try bitmap.representation(using:.png,properties:[:])!.write(to:root.appendingPathComponent("branding/brand-preview.png"))
for (variant,expected) in [("light",[33,60,92,255]),("dark",[245,244,238,255])] {
 let data=try Data(contentsOf:root.appendingPathComponent("branding/macpad-lockup-\(variant)@2x.png"))
 let source=CGImageSourceCreateWithData(data as CFData,nil)!
 let image=CGImageSourceCreateImageAtIndex(source,0,nil)!
 precondition(image.colorSpace?.name==CGColorSpace.sRGB)
 let rgba=pixels(image);let offset=(260*image.width+540)*4
 precondition(Array(rgba[offset..<offset+4]).map{Int($0)}==expected)
}
print("PASS: color-managed PNG wordmark colors match SVG sRGB hex values")
