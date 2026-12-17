import Foundation
import CryptoKit

public enum Composition: String, Codable, CaseIterable, Sendable { case preserve, crop, pad }
public enum PhotoRatio: String, Codable, CaseIterable, Sendable {
    case portrait = "4:5", tall = "3:4", square = "1:1", landscape = "4:3", classic = "3:2", story = "9:16"
    public var value: Double { let a = rawValue.split(separator: ":").compactMap { Double($0) }; return a[0] / a[1] }
}
public enum ResizeDomain: String, Codable, CaseIterable, Sendable { case linear, encoded }
public enum MissingProfile: String, Codable, CaseIterable, Sendable { case assumeSRGB, reject }
public struct RGBColor: Codable, Equatable, Sendable {
    public var r: Double; public var g: Double; public var b: Double
    public init(r: Double = 1, g: Double = 1, b: Double = 1) { self.r = r; self.g = g; self.b = b }
    public var linear: [Float] { [r,g,b].map { Float($0 <= 0.04045 ? $0 / 12.92 : pow(($0+0.055)/1.055,2.4)) } }
}
public struct ProcessingSettings: Codable, Equatable, Sendable {
    public var schemaVersion = 1
    public var width = 1080
    public var upscale = false
    public var composition = Composition.preserve
    public var ratio = PhotoRatio.portrait
    public var anchorX = 0.5
    public var anchorY = 0.5
    public var background = RGBColor()
    public var missingProfile = MissingProfile.assumeSRGB
    public var domain = ResizeDomain.linear
    public var sharpenAmount = 0.0
    public var sharpenRadius = 0.8
    public var sharpenThreshold = 0.005
    public var dither = false
    public var seed: UInt64 = 42
    public var quality = 99
    public var encoder = "libjpeg-turbo-3.2.1"
    public var subsampling = "4:4:4"
    public var metadata = "strip-private"
    public init() {}
    public func validated() throws -> Self {
        guard schemaVersion == 1, encoder == "libjpeg-turbo-3.2.1", subsampling == "4:4:4", metadata == "strip-private" else { throw PostError.settings("Несовместимая версия настроек или кодировщика.") }
        guard [1080,1440,3072].contains(width), (1...100).contains(quality),
              [anchorX,anchorY,background.r,background.g,background.b,sharpenAmount].allSatisfy({ $0.isFinite && (0...1).contains($0) }),
              sharpenRadius.isFinite, (0.5...2).contains(sharpenRadius), sharpenThreshold.isFinite, (0...0.1).contains(sharpenThreshold) else { throw PostError.settings("Проверьте ширину, качество, кадрирование и резкость.") }
        return self
    }
    public var hash: String { get throws { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; return SHA256.hash(data: try e.encode(validated())).map { String(format: "%02x", $0) }.joined() } }
}
public struct NamedPreset: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID; public var name: String; public var settings: ProcessingSettings
    public init(name: String, settings: ProcessingSettings) { id = UUID(); self.name = name; self.settings = settings }
}
public struct JobRequest: Sendable {
    public let id: UUID
    public let source: URL
    public let destination: URL
    public let settings: ProcessingSettings
    public init(id: UUID = UUID(), source: URL, destination: URL, settings: ProcessingSettings) throws {
        self.id = id; self.source = source; self.destination = destination; self.settings = try settings.validated()
    }
}
public struct ImageInfo: Codable, Sendable {
    public let width: Int; public let height: Int; public let depth: Int; public let orientation: Int
    public let profile: String; public let hasAlpha: Bool; public let estimatedBytes: UInt64
    public var orientedWidth: Int { (5...8).contains(orientation) ? height : width }
    public var orientedHeight: Int { (5...8).contains(orientation) ? width : height }
}
public struct Geometry: Equatable, Sendable {
    public let width: Int; public let height: Int
    public let cropX: Double; public let cropY: Double; public let cropWidth: Double; public let cropHeight: Double
    public let offsetX: Int; public let offsetY: Int; public let contentWidth: Int; public let contentHeight: Int
    public static func make(width sw: Int, height sh: Int, settings s: ProcessingSettings) throws -> Self {
        _ = try s.validated()
        guard sw > 0, sh > 0 else { throw PostError.unsupported("Некорректный размер изображения.") }
        var cw = Double(sw), ch = Double(sh), cx = 0.0, cy = 0.0
        if s.composition == .crop {
            if cw/ch > s.ratio.value { cw = ch*s.ratio.value; cx = (Double(sw)-cw)*s.anchorX }
            else { ch = cw/s.ratio.value; cy = (Double(sh)-ch)*s.anchorY }
        }
        let w = min(s.width, s.upscale ? s.width : max(1, Int(floor(cw))))
        let h = max(1, Int((Double(w)/(s.composition == .preserve ? cw/ch : s.ratio.value)).rounded()))
        guard w <= 16384, h <= 16384, w*h <= 32_000_000 else { throw PostError.memory("Слишком вытянутый или большой результат. Выберите кадрирование.") }
        var rw = w, rh = h
        if s.composition == .pad {
            let scale = min(Double(w)/cw, Double(h)/ch, s.upscale ? Double.greatestFiniteMagnitude : 1)
            rw = max(1, min(w, Int((cw*scale).rounded()))); rh = max(1,min(h,Int((ch*scale).rounded())))
        }
        return Self(width:w,height:h,cropX:cx,cropY:cy,cropWidth:cw,cropHeight:ch,offsetX:(w-rw)/2,offsetY:(h-rh)/2,contentWidth:rw,contentHeight:rh)
    }
}
public enum PostError: Error, LocalizedError, Sendable {
    case settings(String), unsupported(String), decode(String), memory(String), encode(String), io(String)
    public var errorDescription: String? { switch self { case .settings(let s),.unsupported(let s),.decode(let s),.memory(let s),.encode(let s),.io(let s): s } }
}
public struct JobManifest: Codable, Sendable {
    public let schemaVersion: Int
    public let engine: String
    public let sourceName: String
    public let settings: ProcessingSettings
    public let settingsHash: String
    public let destination: String
    public let width: Int; public let height: Int
    public let outputSHA256: String
    public let warnings: [String]
    public let elapsedSeconds: Double
    public let processPeakFootprintBytes: UInt64
}
public struct ExportResult: Sendable {
    public let output: URL
    public let manifest: JobManifest
}
