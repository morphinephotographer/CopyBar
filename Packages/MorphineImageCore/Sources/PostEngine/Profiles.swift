import Foundation
import CoreGraphics
import CPostJPEG

enum Profiles {
    static func embedded(url: URL, type: String) throws -> Data? {
        let d = try Data(contentsOf: url, options: .mappedIfSafe)
        func u16(_ p: Int, _ little: Bool = false) -> Int { guard p>=0,p+2<=d.count else{return -1};return little ? Int(d[p])+Int(d[p+1])*256 : Int(d[p])*256+Int(d[p+1]) }
        func u32(_ p: Int, _ little: Bool = false) -> Int { guard p>=0,p+4<=d.count else{return -1};return little ? (0..<4).reduce(0){$0 | Int(d[p+$1]) << ($1*8)} : (0..<4).reduce(0){$0*256+Int(d[p+$1])} }
        if type == "public.jpeg" { return try JPEGInspection(data:d).icc.nilIfEmpty }
        if type == "public.tiff" {
            let le=d.first == 73
            guard u16(2,le)==42 else { throw PostError.unsupported("BigTIFF пока не поддерживается.") }
            let ifd=u32(4,le), n=u16(ifd,le)
            guard n>=0,n<=4096,ifd>=8,ifd+2+n*12+4<=d.count else { throw PostError.decode("Некорректная таблица TIFF.") }
            for i in 0..<n {
                let p=ifd+2+i*12
                if u16(p,le)==34675 {
                    let len=u32(p+4,le), off=u32(p+8,le)
                    guard len>0,len<=16_777_216,off>=0,off+len<=d.count else { throw PostError.decode("Повреждён ICC TIFF.") }
                    return d.subdata(in:off..<off+len)
                }
            }
        }
        if type == "public.png" {
            var p=8
            while p+12<=d.count {
                let n=u32(p); guard n>=0,p+12+n<=d.count else { throw PostError.decode("Повреждён PNG.") }
                let kind=String(data:d.subdata(in:p+4..<p+8),encoding:.ascii)
                if kind == "iCCP" {
                    let block=d.subdata(in:p+8..<p+8+n)
                    guard let end=block.firstIndex(of:0),end+2<block.count,block[end+1]==0 else { throw PostError.decode("Повреждён ICC PNG.") }
                    let compressed=block.subdata(in:end+2..<block.count)
                    var output=[UInt8](repeating:0,count:16_777_216), count:UInt=16_777_216
                    let result=compressed.withUnsafeBytes { src in output.withUnsafeMutableBufferPointer { dst in post_inflate(src.bindMemory(to:UInt8.self).baseAddress,compressed.count,dst.baseAddress,&count) } }
                    guard result==0 else { throw PostError.decode("Не удалось прочитать ICC PNG.") };return Data(output.prefix(Int(count)))
                }
                p += n+12
            }
        }
        if type.contains("heic") || type.contains("heif") {
            func boxes(_ start: Int,_ end: Int,_ level: Int) throws -> Data? {
                guard level<10 else { throw PostError.decode("Слишком сложный HEIF.") }
                var p=start
                while p+8<=end {
                    let size=u32(p), name=String(data:d.subdata(in:p+4..<p+8),encoding:.ascii) ?? ""
                    guard size>=8,p+size<=end else { break }
                    if name=="colr",size>=12 {
                        let tag=String(data:d.subdata(in:p+8..<p+12),encoding:.ascii)
                        if tag=="prof" || tag=="rICC" { guard size<=16_777_228 else { throw PostError.decode("Слишком большой ICC.") };return d.subdata(in:p+12..<p+size) }
                        if tag=="nclx",size>=18 {
                            let primaries=u16(p+12),transfer=u16(p+14)
                            if [16,18].contains(transfer) { throw PostError.unsupported("HDR HEIF пока не поддерживается. Экспортируйте SDR TIFF.") }
                            let space:CGColorSpace?
                            if primaries==1 && transfer==13 {space=CGColorSpace(name:CGColorSpace.sRGB)}
                            else if primaries==12 && transfer==13 {space=CGColorSpace(name:CGColorSpace.displayP3)}
                            else if primaries==1 && transfer==1 {space=CGColorSpace(name:CGColorSpace.itur_709)}
                            else {throw PostError.unsupported("Профиль CICP этого HEIF ещё не проверен. Экспортируйте SDR TIFF со встроенным ICC.")}
                            return space?.copyICCData() as Data?
                        }
                    }
                    if ["meta","iprp","ipco","moov"].contains(name),let found=try boxes(p+(name=="meta" ? 12:8),p+size,level+1) { return found }
                    p += size
                }; return nil
            }
            return try boxes(0,d.count,0)
        }
        return nil
    }
}
private extension Data { var nilIfEmpty: Data? { isEmpty ? nil : self } }
