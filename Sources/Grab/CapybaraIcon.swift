import AppKit

/// Template artwork is drawn at its final point size, with Retina representations.
@MainActor
enum CapybaraIcon {
    // Trim menu-bar padding to align the capybara with the wordmark.
    static let wordmark: NSImage = {
        let image = NSImage(size: NSSize(width: 14, height: 12.8), flipped: false) { rect in
            frames[0].draw(in: rect, from: NSRect(x: 2, y: 2.8, width: 14, height: 12.8),
                operation: .sourceOver, fraction: 1)
            return true
        }
        image.isTemplate = true
        return image
    }()

    static let frames = (0...24).map { image(squeeze: CGFloat($0) / 24) }

    static func image(squeeze s: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18))
        for scale in [1, 2, 3] {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 18 * scale,
                pixelsHigh: 18 * scale, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = image.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            let inset = NSAffineTransform()
            inset.translateX(by: 9, yBy: 9)
            inset.scale(by: 0.86)
            inset.translateX(by: -9, yBy: -9)
            inset.concat()
            NSColor.black.setStroke()
            let outline = NSBezierPath()
            outline.lineWidth = 1.65
            outline.lineCapStyle = .round
            outline.lineJoinStyle = .round
            // Design 1: one small ear, open neck, rounded muzzle and sleepy eye.
            outline.move(to: NSPoint(x: 2, y: 2))
            outline.curve(to: NSPoint(x: 5.2, y: 11.4), controlPoint1: NSPoint(x: 2, y: 6), controlPoint2: NSPoint(x: 3.5, y: 9.5))
            outline.curve(to: NSPoint(x: 5, y: 14.1), controlPoint1: NSPoint(x: 3.8, y: 12.3), controlPoint2: NSPoint(x: 3.9, y: 13.4))
            outline.curve(to: NSPoint(x: 8.5, y: 12.8), controlPoint1: NSPoint(x: 6.7, y: 15.8), controlPoint2: NSPoint(x: 8.2, y: 14.9))
            outline.curve(to: NSPoint(x: 15.5, y: 9.2), controlPoint1: NSPoint(x: 12, y: 12.8), controlPoint2: NSPoint(x: 15.6, y: 11.8))
            outline.curve(to: NSPoint(x: 12.5, y: 5.2), controlPoint1: NSPoint(x: 16.6, y: 6.3), controlPoint2: NSPoint(x: 15.2, y: 5.2))
            outline.curve(to: NSPoint(x: 9.7, y: 1.5), controlPoint1: NSPoint(x: 10.3, y: 5.2), controlPoint2: NSPoint(x: 9.7, y: 3.8))
            outline.stroke()
            let eye = NSBezierPath()
            eye.lineWidth = 1.5; eye.lineCapStyle = .round
            eye.move(to: NSPoint(x: 8.4, y: 10.1))
            eye.curve(to: NSPoint(x: 10.7, y: 10.1), controlPoint1: NSPoint(x: 9, y: 9.2 + s * 0.3), controlPoint2: NSPoint(x: 10.1, y: 9.2 + s * 0.3))
            eye.stroke()
            NSGraphicsContext.restoreGraphicsState()
            image.addRepresentation(rep)
        }
        image.isTemplate = true
        image.accessibilityDescription = "CopyBar"
        return image
    }
}
