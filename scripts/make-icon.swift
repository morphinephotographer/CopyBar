import AppKit
guard CommandLine.arguments.count == 2,
      let source = NSImage(contentsOfFile: "assets/AppIcon.png") else {
    fputs("Usage: swift scripts/make-icon.swift <destination>; assets/AppIcon.png is required.\n", stderr)
    exit(1)
}
let destination = CommandLine.arguments[1]
let folder = URL(fileURLWithPath: destination).appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for size in [16,32,128,256,512] {
    for scale in [1,2] {
        let px = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let n = CGFloat(px)
        NSGraphicsContext.current?.imageInterpolation = .high
        // A precise rounded-square alpha boundary removes stray generated edge pixels.
        NSBezierPath(roundedRect: CGRect(x: n * 0.04, y: n * 0.04, width: n * 0.92, height: n * 0.92),
            xRadius: n * 0.20, yRadius: n * 0.20).addClip()
        source.draw(in: CGRect(x: 0, y: 0, width: n, height: n), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using:.png, properties:[:])!.write(to:folder.appendingPathComponent(name))
    }
}
var entries = Data()
func uint32(_ n: Int) -> Data {
    var value = UInt32(n).bigEndian
    return withUnsafeBytes(of: &value) { Data($0) }
}
for (type, file) in [("icp4","icon_16x16.png"),("icp5","icon_32x32.png"),("icp6","icon_32x32@2x.png"),("ic07","icon_128x128.png"),("ic08","icon_256x256.png"),("ic09","icon_512x512.png"),("ic10","icon_512x512@2x.png")] {
    let png = try Data(contentsOf: folder.appendingPathComponent(file))
    entries.append(type.data(using: .ascii)!); entries.append(uint32(png.count + 8)); entries.append(png)
}
var icns = Data("icns".utf8); icns.append(uint32(entries.count + 8)); icns.append(entries)
try icns.write(to: URL(fileURLWithPath: destination).appendingPathComponent("AppIcon.icns"))
try FileManager.default.removeItem(at:folder)
