import Foundation
public struct JPEGInspection: Sendable {
    public let width: Int; public let height: Int; public let sampling: [UInt8]
    public let icc: Data; public let hasEXIF: Bool
    public init(data: Data) throws {
        let b = data
        guard b.count > 4, b[0] == 255, b[1] == 216, b.suffix(2) == [255,217] else { throw PostError.encode("Повреждён JPEG.") }
        var p=2, w=0, h=0, sample=[UInt8](), chunks=[Int:Data](), count=0, exif=false
        while p+4 <= b.count {
            guard b[p] == 255 else { throw PostError.encode("Некорректный JPEG-маркер.") }
            while p < b.count && b[p] == 255 { p += 1 }; guard p < b.count else { break }
            let marker=b[p]; p += 1
            if marker == 0xDA || marker == 0xD9 { break }
            if marker == 0x01 || (0xD0...0xD7).contains(marker) { continue }
            guard p+2 <= b.count else { throw PostError.encode("Обрезанный JPEG.") }
            let len=Int(b[p])*256+Int(b[p+1]); guard len >= 2,p+len <= b.count else { throw PostError.encode("Обрезанный JPEG-маркер.") }
            let start=p+2
            if [0xC0,0xC1,0xC2].contains(marker), len >= 8 {
                h=Int(b[start+1])*256+Int(b[start+2]);w=Int(b[start+3])*256+Int(b[start+4])
                let n=Int(b[start+5]);guard len >= 8+3*n else { throw PostError.encode("Повреждён SOF.") }
                sample=(0..<n).map { b[start+7+3*$0] }
            }
            if marker == 0xE1 { exif=true }
            if marker == 0xE2, len >= 16, Data(b[start..<start+12]) == Data("ICC_PROFILE\0".utf8) {
                let i=Int(b[start+12]); let c=Int(b[start+13]);guard i>0,c>0,i<=c,chunks[i]==nil,count==0 || count==c else { throw PostError.encode("Повреждён ICC в JPEG.") }
                count=c; chunks[i]=Data(b[start+14..<p+len])
            }
            p += len
        }
        var profile=Data()
        if count>0 { for i in 1...count { guard let part=chunks[i] else { throw PostError.encode("Неполный ICC.") }; profile.append(part) } }
        guard w>0,h>0 else { throw PostError.encode("JPEG не содержит размер.") }
        width=w;height=h;sampling=sample;icc=profile;hasEXIF=exif
    }
}
