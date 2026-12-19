import SwiftUI
import Accelerate
import ImageIO
import UniformTypeIdentifiers

// Keep image decoding, filtering and disk access off the main actor.
actor WallpaperRenderer {
    private let folder:URL
    private let cache:URL
    private(set) var filterCount=0
    init(folder:URL,cache:URL){
        self.folder=folder
        self.cache=cache
    }
    private func read(_ url:URL,checkType:Bool)throws->CGImage{
        let ext=url.pathExtension.lowercased()
        guard let src=CGImageSourceCreateWithURL(url as CFURL,nil),
              let type=CGImageSourceGetType(src) as String?,
              CGImageSourceGetCount(src)==1,
              !checkType || (["jpg","jpeg"].contains(ext) && type==UTType.jpeg.identifier)
                         || (ext=="png" && type==UTType.png.identifier)
        else{throw Problem("请选择有效的 JPG 或 PNG 静态图片。")}
        let options:[CFString:Any]=[
            kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,
            kCGImageSourceThumbnailMaxPixelSize:2560,
            kCGImageSourceShouldCacheImmediately:true
        ]
        guard let image=CGImageSourceCreateThumbnailAtIndex(src,0,options as CFDictionary) else{
            throw Problem("图片无法读取，请重新选择。")
        }
        return image
    }
    private func save(_ image:CGImage,to url:URL)throws {
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        let bytes=NSMutableData()
        guard let dest=CGImageDestinationCreateWithData(bytes,UTType.png.identifier as CFString,1,nil) else{throw Problem("无法创建背景图片。")}
        CGImageDestinationAddImage(dest,image,nil)
        guard CGImageDestinationFinalize(dest) else{throw Problem("无法保存背景图片。")}
        try (bytes as Data).write(to:url,options:.atomic)
    }
    // Separable Gaussian on premultiplied pixels. The resulting CGImage is
    // independent of the view tree, appearance, scale and window dimensions.
    private func gaussian(_ image:CGImage,radius:Int)throws->CGImage {
        let width=image.width,height=image.height
        let sigma=max(0.25,Double(radius)*Double(max(width,height))/1920)
        let half=Int(ceil(3*sigma))
        let weights=(-half...half).map{exp(-Double($0*$0)/(2*sigma*sigma))}
        let total=weights.reduce(0,+)
        let kernel=weights.map{Float($0/total)}
        let failure=Problem("无法处理背景图片。")
        let space=CGColorSpace(name:CGColorSpace.sRGB)!
        func buffer()throws->CGContext{
            guard let ctx=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,
                    bytesPerRow:0,space:space,bitmapInfo:CGImageAlphaInfo.premultipliedFirst.rawValue)
            else{throw failure}
            return ctx
        }
        let input=try buffer(),output=try buffer()
        input.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
        var src=vImage_Buffer(data:input.data,height:UInt(height),width:UInt(width),rowBytes:input.bytesPerRow)
        var dst=vImage_Buffer(data:output.data,height:UInt(height),width:UInt(width),rowBytes:output.bytesPerRow)
        let size=UInt32(kernel.count)
        let status=withExtendedLifetime(input){
            vImageSepConvolve_ARGB8888(&src,&dst,nil,0,0,kernel,size,kernel,size,0,nil,vImage_Flags(kvImageEdgeExtend))
        }
        guard status==kvImageNoError,let result=output.makeImage() else{throw failure}
        return result
    }
    private func source(_ id:UUID)->URL{folder.appendingPathComponent(id.uuidString+".png")}
    private func filtered(_ id:UUID,_ radius:Int)->URL{cache.appendingPathComponent(id.uuidString+"-\(radius).png")}
    func render(id:UUID,importing url:URL?,radius:Int)throws->CGImage{
        let preview=filtered(id,radius)
        if url==nil,radius>0,let hit=try? read(preview,checkType:false){return hit}
        let image=try read(url ?? source(id),checkType:url != nil)
        let output:CGImage
        if radius==0{output=image}
        else{
            let rendered=try gaussian(image,radius:radius)
            filterCount+=1
            output=rendered
        }
        if url != nil {try save(image,to:source(id))}
        if radius>0 {try? save(output,to:preview)}
        return output
    }
    func discard(_ id:UUID,radius:Int,removeSource:Bool){
        if removeSource {try? FileManager.default.removeItem(at:source(id))}
        if radius>0 {try? FileManager.default.removeItem(at:filtered(id,radius))}
    }
}

@MainActor final class Wallpaper:ObservableObject {
    static let shared=Wallpaper(defaults:.standard,renderer:WallpaperRenderer(
        folder:URL.applicationSupportDirectory.appendingPathComponent("AudioQuickConvert/Wallpaper"),
        cache:URL.cachesDirectory.appendingPathComponent("AudioQuickConvert/Wallpaper")))
    @Published private(set) var enabled:Bool
    @Published private(set) var opacity:Int
    @Published private(set) var radius:Int
    @Published private(set) var image:CGImage?
    @Published private(set) var busy=false
    @Published private(set) var pendingRadius:Int?
    @Published var error=""
    private let defaults:UserDefaults
    private let renderer:WallpaperRenderer
    private var id:UUID?
    init(defaults:UserDefaults,renderer:WallpaperRenderer){
        self.defaults=defaults
        self.renderer=renderer
        defaults.register(defaults:["wallOpacity":35,"wallRadius":12])
        opacity=min(100,max(0,defaults.integer(forKey:"wallOpacity")))
        radius=min(60,max(0,defaults.integer(forKey:"wallRadius")))
        id=UUID(uuidString:defaults.string(forKey:"wallID") ?? "")
        enabled=defaults.bool(forKey:"wallEnabled") && id != nil
        if enabled {load(radius:radius)}
    }
    func setEnabled(_ on:Bool){
        if on && id==nil {choose();return}
        enabled=on
        defaults.set(on,forKey:"wallEnabled")
        error=""
        if on && image==nil {load(radius:radius)}
    }
    func choose(){
        let panel=NSOpenPanel()
        panel.allowedContentTypes=[.jpeg,.png]
        panel.allowsOtherFileTypes=false
        panel.canChooseDirectories=false
        panel.title="选择背景图片"
        panel.prompt="使用图片"
        guard panel.runModal() == .OK,let url=panel.url else{return}
        load(importing:url,radius:radius)
    }
    func setOpacity(_ percent:Int){
        opacity=min(100,max(0,percent))
        defaults.set(opacity,forKey:"wallOpacity")
    }
    func load(importing url:URL?=nil,radius target:Int){
        let value=min(60,max(0,target))
        guard !busy,url != nil || image==nil || value != radius,
              let next=url==nil ? id:UUID() else{return}
        busy=true;pendingRadius=value;error=""
        Task {
            defer{pendingRadius=nil;busy=false}
            do {
                let ready=try await renderer.render(id:next,importing:url,radius:value)
                let previous=id,oldRadius=radius
                id=next;radius=value;image=ready
                defaults.set(next.uuidString,forKey:"wallID")
                defaults.set(value,forKey:"wallRadius")
                if url != nil {setEnabled(true)}
                if let previous,previous != next || oldRadius != value {
                    await renderer.discard(previous,radius:oldRadius,removeSource:previous != next)
                }
            }catch{
                if image==nil {
                    // A missing saved image must not trap the switch in a retry loop.
                    if url==nil {
                        id=nil
                        defaults.removeObject(forKey:"wallID")
                    }
                    setEnabled(false)
                }
                self.error=error is Problem ? error.localizedDescription:"无法载入图片，请重新选择 JPG 或 PNG。"
            }
        }
    }
}

struct AppBackdrop:View {
    @ObservedObject private var wall=Wallpaper.shared
    @Environment(\.colorScheme) private var theme
    var body:some View{
        ZStack{
            Color(nsColor:.windowBackgroundColor)
            LinearGradient(colors:[aqua.opacity(0.07),.clear,accent.opacity(theme == .dark ? 0.17:0.11)],startPoint:.topLeading,endPoint:.bottomTrailing)
            if wall.enabled,let cg=wall.image {
                GeometryReader{ box in
                    Image(decorative:cg,scale:1).resizable().scaledToFill()
                        .frame(width:box.size.width,height:box.size.height).clipped()
                        .opacity(Double(wall.opacity)/100)
                }
            }
        }.ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
}
