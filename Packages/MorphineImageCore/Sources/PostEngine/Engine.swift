import Foundation
import ImageIO
import CoreGraphics
import CryptoKit
import Darwin
import CPostJPEG

public final class CancellationToken: @unchecked Sendable {
    let pointer: OpaquePointer
    public init() { pointer = post_cancel_create()! }
    deinit { post_cancel_free(pointer) }
    public func cancel() { post_cancel_set(pointer) }
    public func check() throws { if post_cancelled(pointer) != 0 || Task.isCancelled { throw CancellationError() } }
}
public enum PostEngine {
    #if POST_102MP_BENCHMARK
    public static let version = "0.1.0-float32-lanczos3+102mp-benchmark"
    public static let maximumInputPixels = 110_000_000
    private static let admissionBudget: UInt64 = 5_100_000_000
    #else
    public static let version = "0.2.0-float32-lanczos3-mapped"
    public static let maximumInputPixels = 102_000_000
    private static let admissionBudget: UInt64 = 5_400_000_000
    #endif
    public static func inspect(_ url: URL) throws -> ImageInfo {
        guard let src=CGImageSourceCreateWithURL(url as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary),
              let type=CGImageSourceGetType(src) as String? else {throw PostError.decode("Не удалось прочитать изображение. Файл повреждён, недоступен или имеет неизвестный формат.")}
        guard ["public.jpeg","public.tiff","public.png","public.heic","public.heif"].contains(type) else { throw PostError.unsupported("Поддерживаются JPEG, TIFF, PNG и SDR HEIC. Для PSD/RAW экспортируйте TIFF.") }
        guard CGImageSourceGetCount(src)==1 else { throw PostError.unsupported("Многостраничные и анимированные изображения пока не поддерживаются.") }
        guard let p=CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [String:Any],
              let w=p[kCGImagePropertyPixelWidth as String] as? Int,let h=p[kCGImagePropertyPixelHeight as String] as? Int,w>0,h>0,w<=32000,h<=32000 else { throw PostError.decode("Не удалось прочитать размеры фотографии.") }
        guard w <= maximumInputPixels/h else { throw PostError.memory("В этой версии предел — 102 Мп. Уменьшите исходник в копии.") }
        let depth=p[kCGImagePropertyDepth as String] as? Int ?? 8
        guard [8,16].contains(depth),p[kCGImagePropertyIsFloat as String] as? Bool != true else { throw PostError.unsupported("Поддерживаются SDR изображения 8 и 16 бит.") }
        if CGImageSourceCopyAuxiliaryDataInfoAtIndex(src,0,kCGImageAuxiliaryDataTypeHDRGainMap) != nil { throw PostError.unsupported("HDR с gain map пока не поддерживается. Экспортируйте SDR TIFF.") }
        let icc=try Profiles.embedded(url:url,type:type)
        if let icc { guard icc.count>=128, CGColorSpace(iccData:icc as CFData) != nil else { throw PostError.decode("Повреждён ICC-профиль. Исправьте профиль в копии исходника.") } }
        let o=p[kCGImagePropertyOrientation as String] as? Int ?? 1
        guard (1...8).contains(o) else { throw PostError.decode("Некорректная EXIF-ориентация.") }
        return ImageInfo(width:w,height:h,depth:depth,orientation:o,profile:icc == nil ? "Нет ICC" : (p[kCGImagePropertyProfileName as String] as? String ?? "Встроенный ICC"),hasAlpha:p[kCGImagePropertyHasAlpha as String] as? Bool ?? false,estimatedBytes:UInt64(w*h)*64)
    }
    public static func export(_ request: JobRequest, token: CancellationToken = CancellationToken(), progress: @Sendable (String,Double) -> Void = {_,_ in}) throws -> ExportResult {
        post_release_cached_memory()
        defer { post_release_cached_memory() }
        return try autoreleasepool { try perform(request,token:token,progress:progress) }
    }
    private static func perform(_ request: JobRequest, token: CancellationToken, progress: @Sendable (String,Double)->Void) throws -> ExportResult {
        let start=Date(), s=try request.settings.validated()
        try token.check();progress("Проверка исходника",0.03)
        let info=try inspect(request.source), geo=try Geometry.make(width:info.orientedWidth,height:info.orientedHeight,settings:s)
        let estimate=UInt64(info.width*info.height)*40+UInt64(info.orientedHeight*geo.contentWidth)*16+UInt64(geo.width*geo.height)*48
        guard estimate<admissionBudget else { throw PostError.memory("Эта геометрия превышает безопасный бюджет памяти предварительной версии.") }
        guard let source=CGImageSourceCreateWithURL(request.source as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary),let type=CGImageSourceGetType(source) as String? else { throw PostError.decode("Исходник недоступен.") }
        let profile=try Profiles.embedded(url:request.source,type:type)
        if profile==nil && s.missingProfile == .reject { throw PostError.decode("Нет встроенного ICC. Выберите явную политику sRGB в Pro или назначьте профиль в редакторе.") }
        let warnings=profile==nil ? ["Нет ICC: исходник интерпретирован как sRGB по сохранённой политике."] : []
        progress("Декодирование • Float32",0.12)
        let srgb=CGColorSpace(name:CGColorSpace.sRGB)!
        let sw=info.orientedWidth, sh=info.orientedHeight
        var footprint=post_peak_memory()
        var rgb=[Float](repeating:0,count:geo.width*geo.height*3)
        do {
            let pixels=try decodedFloat(url:request.source,info:info,profile:profile)
            footprint=max(footprint,post_peak_memory());try token.check();progress("Lanczos3 • изменение размера",0.4)
            let bg=s.background.linear
            let code=pixels.withUnsafeBufferPointer { src in rgb.withUnsafeMutableBufferPointer { dst in bg.withUnsafeBufferPointer { b in post_resize(src.baseAddress,Int32(sw),Int32(sh),dst.baseAddress,Int32(geo.width),Int32(geo.height),geo.cropX,geo.cropY,geo.cropWidth,geo.cropHeight,Int32(geo.offsetX),Int32(geo.offsetY),Int32(geo.contentWidth),Int32(geo.contentHeight),b.baseAddress,s.domain == .encoded ? 1:0,token.pointer) } } }
            pixels.release()
            post_release_cached_memory()
            guard code>=0 else { throw PostError.memory("Не удалось выделить память для Lanczos3.") };try token.check()
            footprint=max(footprint,post_peak_memory())
        }
        try token.check();progress("Резкость и квантование",0.7)
        let sharp=rgb.withUnsafeMutableBufferPointer { post_sharpen($0.baseAddress,Int32(geo.width),Int32(geo.height),s.sharpenRadius,s.sharpenAmount,s.sharpenThreshold,token.pointer) }
        guard sharp>=0 else { throw PostError.memory("Недостаточно памяти для резкости.") };try token.check()
        var bytes=[UInt8](repeating:0,count:geo.width*geo.height*3)
        rgb.withUnsafeBufferPointer { src in bytes.withUnsafeMutableBufferPointer { post_quantize(src.baseAddress,$0.baseAddress,geo.width*geo.height,s.domain == .encoded ? 1:0,s.dither ? 1:0,s.seed) } }
        rgb=[];try token.check();progress("JPEG 4:4:4 • sRGB",0.82)
        guard let icc=srgb.copyICCData() as Data? else { throw PostError.encode("Недоступен выходной sRGB ICC.") }
        let encoded=try encode(rgb:bytes,width:geo.width,height:geo.height,quality:s.quality,icc:icc)
        bytes=[];let check=try JPEGInspection(data:encoded)
        guard check.width==geo.width,check.height==geo.height,check.sampling==[0x11,0x11,0x11],check.icc==icc,!check.hasEXIF,
              let verify=CGImageSourceCreateWithData(encoded as CFData,nil),CGImageSourceCreateImageAtIndex(verify,0,nil) != nil else { throw PostError.encode("Проверка готового JPEG не пройдена.") }
        try token.check();progress("Безопасное сохранение",0.94)
        let output=try SafePublisher.publish(encoded,source:request.source,destination:request.destination,width:geo.width,token:token)
        footprint=max(footprint,post_peak_memory())
        let hash=SHA256.hash(data:encoded).map { String(format:"%02x",$0) }.joined()
        let manifest=JobManifest(schemaVersion:1,engine:version,sourceName:request.source.lastPathComponent,settings:s,settingsHash:try s.hash,destination:request.destination.path,width:geo.width,height:geo.height,outputSHA256:hash,warnings:warnings,elapsedSeconds:Date().timeIntervalSince(start),processPeakFootprintBytes:footprint)
        progress("Готово",1);return ExportResult(output:output,manifest:manifest)
    }
    static func decodedFloat(url: URL, info: ImageInfo, profile: Data?) throws -> FloatBuffer {
        guard let source=CGImageSourceCreateWithURL(url as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary),
              let cg=CGImageSourceCreateImageAtIndex(source,0,[kCGImageSourceShouldCache:false,kCGImageSourceShouldAllowFloat:true] as CFDictionary) else { throw PostError.decode("Декодирование не удалось.") }
        guard cg.width==info.width,cg.height==info.height,!cg.isMask else { throw PostError.decode("Размер или тип исходника изменился после проверки.") }
        guard cg.colorSpace.map({CGColorSpaceUsesITUR_2100TF($0)}) != true else { throw PostError.unsupported("HDR-профиль пока не поддерживается.") }
        let srgb=CGColorSpace(name:CGColorSpace.sRGB)!,linear=CGColorSpace(name:CGColorSpace.extendedLinearSRGB)!
        let inputSpace=profile.flatMap { CGColorSpace(iccData:$0 as CFData) } ?? srgb
        guard let tagged=cg.copy(colorSpace:inputSpace) else { throw PostError.decode("Не удалось интерпретировать цветовую модель с профилем исходника.") }
        let sw=info.width,sh=info.height
        let pixels=try FloatBuffer(count:sw*sh*4)
        let rendered=pixels.withUnsafeMutableBytes { buffer -> Bool in
            let flags=CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            guard let context=CGContext(data:buffer.baseAddress,width:sw,height:sh,bitsPerComponent:32,bytesPerRow:sw*16,space:linear,bitmapInfo:flags) else { return false }
            context.setRenderingIntent(.relativeColorimetric)
            context.interpolationQuality = .none
            context.setBlendMode(.copy)
            context.draw(tagged,in:CGRect(x:0,y:0,width:sw,height:sh))
            return true
        }
        guard rendered else { throw PostError.decode("Float32 ColorSync-преобразование недоступно.") }
        if info.orientation==1 {return pixels}
        let dw=info.orientedWidth,dh=info.orientedHeight
        let oriented=try FloatBuffer(count:dw*dh*4)
        pixels.withUnsafeBufferPointer { source in oriented.withUnsafeMutableBufferPointer { destination in
            for y in 0..<dh { for x in 0..<dw {
                let sx:Int,sy:Int
                switch info.orientation {
                case 2: (sx,sy)=(sw-1-x,y)
                case 3: (sx,sy)=(sw-1-x,sh-1-y)
                case 4: (sx,sy)=(x,sh-1-y)
                case 5: (sx,sy)=(y,x)
                case 6: (sx,sy)=(y,sh-1-x)
                case 7: (sx,sy)=(sw-1-y,sh-1-x)
                case 8: (sx,sy)=(sw-1-y,x)
                default: (sx,sy)=(x,y)
                }
                destination.baseAddress!.advanced(by:(y*dw+x)*4).update(from:source.baseAddress!.advanced(by:(sy*sw+sx)*4),count:4)
            } }
        } }
        pixels.release()
        post_release_cached_memory()
        return oriented
    }
    public static func encode(rgb:[UInt8],width:Int,height:Int,quality:Int,icc:Data) throws -> Data {
        guard width>0,height>0,width<=16384,height<=16384,rgb.count==width*height*3,(1...100).contains(quality),icc.count<=16_777_216 else { throw PostError.encode("Некорректный буфер JPEG.") }
        var output:UnsafeMutablePointer<UInt8>?, size:UInt=0,error=[CChar](repeating:0,count:512)
        let code=rgb.withUnsafeBufferPointer { src in icc.withUnsafeBytes { p in post_jpeg(src.baseAddress,Int32(width),Int32(height),Int32(quality),p.bindMemory(to:UInt8.self).baseAddress,icc.count,&output,&size,&error,error.count) } }
        guard code==0,let output else { throw PostError.encode(String(decoding:error.prefix(while:{$0 != 0}).map{UInt8(bitPattern:$0)},as:UTF8.self)) };defer { post_free(output) }
        return Data(bytes:output,count:Int(size))
    }
}
