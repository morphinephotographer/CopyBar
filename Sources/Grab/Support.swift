import AppKit
import Carbon
import Vision
import VisionKit

func tr(_ en: String, _ ru: String, _ uk: String) -> String {
    let selected = UserDefaults.standard.string(forKey: "appLanguage") ?? "system"
    let language = selected == "system" ? (Locale.preferredLanguages.first ?? "en") : selected
    if language.hasPrefix("ru") { return ru }
    if language.hasPrefix("uk") { return uk }
    return en
}

enum CaptureGeometry {
    static func allowsOptionStart(at point: CGPoint, visibleFrames: [CGRect], ownWindowFrames: [CGRect],
                                  ownAppIsFrontmost: Bool, captureActive: Bool) -> Bool {
        guard !captureActive, visibleFrames.contains(where: { $0.contains(point) }) else { return false }
        return !ownAppIsFrontmost || !ownWindowFrames.contains(where: { $0.contains(point) })
    }
    static func appKitPoint(fromQuartz point: CGPoint, primaryTop: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryTop - point.y)
    }
    static func localSelection(start: CGPoint, end: CGPoint, screenFrame: CGRect) -> CGRect {
        CGRect(x: start.x - screenFrame.minX, y: start.y - screenFrame.minY,
               width: end.x - start.x, height: end.y - start.y).standardized
            .intersection(CGRect(origin: .zero, size: screenFrame.size))
    }
    static func pixelCrop(_ rect: CGRect, viewSize: CGSize, imageSize: CGSize) -> CGRect {
        guard viewSize.width > 0, viewSize.height > 0 else { return .zero }
        let clipped = rect.standardized.intersection(CGRect(origin: .zero, size: viewSize))
        guard !clipped.isNull else { return .zero }
        let sx = imageSize.width / viewSize.width, sy = imageSize.height / viewSize.height
        return CGRect(x: clipped.minX * sx, y: (viewSize.height - clipped.maxY) * sy,
                      width: clipped.width * sx, height: clipped.height * sy).integral
            .intersection(CGRect(origin: .zero, size: imageSize))
    }
}

func isCopy(_ event: NSEvent) -> Bool {
    // Physical C works with English, Russian and Ukrainian keyboard layouts.
    event.keyCode == UInt16(kVK_ANSI_C) &&
    event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function]) == .command
}

final class HotKey {
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void
    private(set) var status: OSStatus = noErr
    init(key: UInt32, modifiers: UInt32, id: UInt32, action: @escaping () -> Void) {
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
            var identifier = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier)
            guard result == noErr, identifier.signature == 0x67726162 else { return OSStatus(eventNotHandledErr) }
            // Each registered handler must only consume its own shortcut.
            guard identifier.id == owner.identifier else { return OSStatus(eventNotHandledErr) }
            owner.action()
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        identifier = id
        if status == noErr {
            status = RegisterEventHotKey(key, modifiers, EventHotKeyID(signature: 0x67726162, id: id), GetApplicationEventTarget(), 0, &reference)
        }
    }
    private var identifier: UInt32 = 0
    deinit {
        if let reference { UnregisterEventHotKey(reference) }
        if let handler { RemoveEventHandler(handler) }
    }
}

// A fresh request belongs to one worker. Its only cross-thread operation is
// Vision's cancellation API; requests are never shared between OCR jobs.
private final class OCRRequestBox: @unchecked Sendable {
    let request = VNRecognizeTextRequest()
}
struct OCR {
    private static let queue = DispatchQueue(label: "com.morphine.grab.ocr", qos: .userInitiated, attributes: .concurrent)
    static func recognize(in image: CGImage) async throws -> String {
        try await withRecognitionDeadline(seconds: 20) {
            try await recognizeRequest(in: image)
        }
    }
    private static func recognizeRequest(in image: CGImage) async throws -> String {
        let box = OCRRequestBox()
        do {
            let result: String = try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await withCheckedThrowingContinuation { continuation in
                    queue.async {
                        do {
                            continuation.resume(returning: try text(in: image, request: box.request))
                        }
                        catch { continuation.resume(throwing: error) }
                    }
                }
            } onCancel: { box.request.cancel() }
            try Task.checkCancellation()
            return result
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }
    static func prepareImage(in image: CGImage) async throws -> CGImage {
        try Task.checkCancellation()
        let raster: CGImage = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try Self.raster(in: image)) }
                catch { continuation.resume(throwing: error) }
            }
        }
        try Task.checkCancellation()
        return raster
    }
    private static func raster(in image: CGImage) throws -> CGImage {
        // ScreenCaptureKit images can retain IOSurface backing. Give Vision a
        // standalone 8-bit RGB raster, with no capture-surface lifetime coupling.
        guard let context = CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw GrabError.message(tr("Could not prepare the image for recognition.", "Не удалось подготовить изображение для распознавания.", "Не вдалося підготувати зображення для розпізнавання."))
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let raster = context.makeImage() else { throw GrabError.message("OCR image conversion failed") }
        return raster
    }
    static func text(in image: CGImage, request: VNRecognizeTextRequest = VNRecognizeTextRequest()) throws -> String {
        let raster = try raster(in: image)
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = true
        let supported = try request.supportedRecognitionLanguages()
        request.recognitionLanguages = ["uk-UA", "ru-RU", "en-US"].filter(supported.contains)
        try VNImageRequestHandler(cgImage: raster, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}

enum ScreenTextAnalysis {
    static func analyze(in image: CGImage) async throws -> ImageAnalysis {
        try await withRecognitionDeadline(seconds: 12) {
            // Live Text needs the same detached RGB pixels as rectangular OCR.
            // A fresh analyzer keeps a cancelled session out of the next capture.
            let raster = try await OCR.prepareImage(in: image)
            let analyzer = ImageAnalyzer()
            return try await analyzer.analyze(raster, orientation: .up, configuration: .init(.text))
        }
    }
}
