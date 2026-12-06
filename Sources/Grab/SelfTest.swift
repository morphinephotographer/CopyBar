import AppKit
import Carbon
import Vision
import VisionKit

func runSelfTests(includeOCR: Bool, log: (String) -> Void = { print($0) }) throws {
    var count = 0
    func check(_ condition: Bool, _ name: String) throws {
        guard condition else { throw GrabError.message("FAIL: " + name) }
        count += 1; log("PASS: " + name)
    }
    let view = CGSize(width: 100, height: 80), pixels = CGSize(width: 200, height: 160)
    try check(CaptureGeometry.pixelCrop(CGRect(x: 10, y: 20, width: 30, height: 15), viewSize: view, imageSize: pixels) == CGRect(x: 20, y: 90, width: 60, height: 30), "Retina crop maps bottom-left to top-left")
    try check(CaptureGeometry.pixelCrop(CGRect(x: 40, y: 35, width: -30, height: -15), viewSize: view, imageSize: pixels) == CGRect(x: 20, y: 90, width: 60, height: 30), "Reverse drag")
    try check(CaptureGeometry.pixelCrop(CGRect(x: -10, y: 70, width: 30, height: 30), viewSize: view, imageSize: pixels) == CGRect(x: 0, y: 0, width: 40, height: 20), "Out-of-bounds crop")
    try check(CaptureGeometry.pixelCrop(CGRect(x: 1000, y: 1000, width: 10, height: 10), viewSize: view, imageSize: pixels).isEmpty, "Outside display")
    let cases: [(NSEvent.ModifierFlags, UInt16, Bool)] = [(.command, UInt16(kVK_ANSI_C), true), ([.command, .capsLock], UInt16(kVK_ANSI_C), true), ([.command, .shift], UInt16(kVK_ANSI_C), false), ([], UInt16(kVK_ANSI_C), false), (.command, UInt16(kVK_ANSI_V), false)]
    for (flags, key, expected) in cases {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: "с", charactersIgnoringModifiers: "с", isARepeat: false, keyCode: key)!
        try check(isCopy(event) == expected, "Key \(key), modifiers \(flags.rawValue)")
    }
    try check(OptionDragState.matches(.maskAlternate), "Option activates gesture")
    try check(OptionDragState.matches([.maskAlternate, .maskAlphaShift]), "Option with Caps Lock")
    for flags: CGEventFlags in [[], .maskCommand, [.maskAlternate, .maskCommand], [.maskAlternate, .maskControl], [.maskAlternate, .maskShift], [.maskAlternate, .maskSecondaryFn]] {
        try check(!OptionDragState.matches(flags), "Other modifier combination passes through: \(flags.rawValue)")
    }
    var drag = OptionDragState()
    try check(!drag.handle(.down, mayStart: false).consume, "Ordinary mouse-down passes through")
    try check(!drag.handle(.drag).consume, "Ordinary drag passes through")
    try check(!drag.handle(.up).consume, "Ordinary mouse-up passes through")
    try check(!drag.handle(.escape).consume, "Escape is untouched while idle")
    let start = CGPoint(x: 120, y: 240), end = CGPoint(x: 340, y: 380)
    let down = drag.handle(.down, point: start, mayStart: true)
    try check(down.consume && down.action == .start, "Accept full Option pointer sequence")
    try check(drag.handle(.drag, point: end).action == .update, "Update selection")
    let up = drag.handle(.up, point: end)
    try check(up.consume && up.action == .finish && !drag.ownsPointer, "Finish and release gesture ownership")
    try check(!drag.handle(.up).consume, "Repeated mouse-up does not affect other apps")
    _ = drag.handle(.down, point: end, mayStart: true)
    try check(drag.handle(.up, point: start).action == .finish, "Reverse Option drag finishes")
    _ = drag.handle(.down, point: start, mayStart: true)
    try check(drag.handle(.up, point: start).action == .cancel, "Click without a rectangle does not copy")
    _ = drag.handle(.down, point: start, mayStart: true)
    try check(drag.handle(.up, point: CGPoint(x: 122, y: 380)).action == .cancel, "Very narrow rectangle does not copy")
    _ = drag.handle(.down, point: start, mayStart: true)
    let escape = drag.handle(.escape)
    try check(escape.consume && escape.action == .cancel && drag.ownsPointer, "Escape cancels but drains remaining pointer events")
    let repeatedEscape = drag.handle(.escape)
    try check(!repeatedEscape.consume && repeatedEscape.action == .none, "Cancellation callback is not repeated")
    let cancelledDrag = drag.handle(.drag, point: end)
    try check(cancelledDrag.consume && cancelledDrag.action == .none, "Cancelled gesture cannot restart capture")
    let cancelledUp = drag.handle(.up, point: end)
    try check(cancelledUp.consume && cancelledUp.action == .none && !drag.ownsPointer, "Cancelled mouse-up cannot leak or copy")
    _ = drag.handle(.down, point: start, mayStart: true)
    try check(drag.handle(.cancel).action == .cancel, "Permission loss or timeout cancels gesture")
    try check(drag.handle(.down, point: end, mayStart: true).action == .none, "No second capture during a cancelled pointer sequence")
    _ = drag.handle(.up, point: end)
    try check(drag.handle(.down, point: start, mayStart: true).action == .start, "Next gesture works after cancellation")
    drag.reset()
    try check(!drag.ownsPointer && !drag.cancelled, "Shutdown resets gesture state")
    // A fast drag may finish before ScreenCaptureKit returns its first frame.
    _ = drag.handle(.down, point: start, mayStart: true)
    try check(drag.handle(.up, point: end).action == .finish, "Fast down/up needs no intermediate drag event")
    try check(CaptureGeometry.appKitPoint(fromQuartz: CGPoint(x: -800, y: -120), primaryTop: 900) == CGPoint(x: -800, y: 1020), "Display above and left of primary")
    try check(CaptureGeometry.appKitPoint(fromQuartz: CGPoint(x: 1600, y: 1100), primaryTop: 900) == CGPoint(x: 1600, y: -200), "Display below primary")
    let frame = CGRect(x: -1000, y: 200, width: 1000, height: 800)
    try check(CaptureGeometry.localSelection(start: CGPoint(x: -800, y: 400), end: CGPoint(x: -600, y: 500), screenFrame: frame) == CGRect(x: 200, y: 200, width: 200, height: 100), "Global drag maps into a secondary display")
    try check(CaptureGeometry.localSelection(start: CGPoint(x: -800, y: 400), end: CGPoint(x: 400, y: 500), screenFrame: frame) == CGRect(x: 200, y: 200, width: 800, height: 100), "Cross-display selection clips to original display")
    let visible = CGRect(x: 0, y: 0, width: 1000, height: 750), own = CGRect(x: 100, y: 100, width: 500, height: 500)
    try check(CaptureGeometry.allowsOptionStart(at: CGPoint(x: 200, y: 200), visibleFrames: [visible], ownWindowFrames: [own], ownAppIsFrontmost: false, captureActive: false), "Background grab settings do not block another app")
    try check(!CaptureGeometry.allowsOptionStart(at: CGPoint(x: 200, y: 200), visibleFrames: [visible], ownWindowFrames: [own], ownAppIsFrontmost: true, captureActive: false), "Foreground grab settings retain normal Option-click")
    try check(!CaptureGeometry.allowsOptionStart(at: CGPoint(x: 200, y: 780), visibleFrames: [visible], ownWindowFrames: [], ownAppIsFrontmost: false, captureActive: false), "Menu bar is excluded from OCR gestures")
    try check(!CaptureGeometry.allowsOptionStart(at: CGPoint(x: 200, y: 200), visibleFrames: [visible], ownWindowFrames: [], ownAppIsFrontmost: false, captureActive: true), "Existing capture cannot start a second gesture")
    log("\(count) deterministic checks passed")
    guard includeOCR else { return }
    let image = makeOCRFixture()
    let result = try OCR.text(in: image)
    log("OCR fixture: " + result.replacingOccurrences(of: "\n", with: " | "))
    try check(result.contains("GRAB SCREEN TEXT 12345"), "English OCR")
    try check(result.contains("Копировать текст с экрана"), "Russian OCR")
    try check(result.contains("Копіювати текст з екрана"), "Ukrainian OCR")
    let crop = image.cropping(to: CGRect(x: 0, y: 0, width: 1500, height: 130))!
    try check(try OCR.text(in: crop).contains("GRAB SCREEN TEXT"), "Cropped region OCR")
    log("\(count) checks passed")
}

func makeOCRFixture() -> CGImage {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1500, pixelsHigh: 420, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 1500, height: 420).fill()
    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 48), .foregroundColor: NSColor.black]
    ("GRAB SCREEN TEXT 12345" as NSString).draw(at: CGPoint(x: 40, y: 290), withAttributes: attributes)
    ("Копировать текст с экрана" as NSString).draw(at: CGPoint(x: 40, y: 180), withAttributes: attributes)
    ("Копіювати текст з екрана" as NSString).draw(at: CGPoint(x: 40, y: 70), withAttributes: attributes)
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.cgImage!
}

@MainActor
func runAsyncOCRSelfTests(log: (String) -> Void) async throws {
    // Simulate a system API that returns late and ignores Swift cancellation.
    @Sendable func lateResult() async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.8) {
                continuation.resume(returning: "stale text")
            }
        }
    }
    let clock = ContinuousClock()
    let timeoutStart = clock.now
    do {
        _ = try await withRecognitionDeadline(seconds: 0.03) { await lateResult() }
        throw GrabError.message("FAIL: unresponsive recognition did not time out")
    } catch is RecognitionTimeout {
        guard timeoutStart.duration(to: clock.now) < .milliseconds(600) else {
            throw GrabError.message("FAIL: timeout waited for an unresponsive system request")
        }
        log("PASS: deadline releases an unresponsive system request immediately")
    }
    let started = AsyncStream<Void>.makeStream()
    let inFlight = Task {
        try await withRecognitionDeadline(seconds: 5) {
            started.continuation.yield(())
            started.continuation.finish()
            return await lateResult()
        }
    }
    for await _ in started.stream { break }
    let cancellationStart = clock.now
    inFlight.cancel()
    do {
        _ = try await inFlight.value
        throw GrabError.message("FAIL: cancelled in-flight request returned stale text")
    } catch is CancellationError {
        guard cancellationStart.duration(to: clock.now) < .milliseconds(600) else {
            throw GrabError.message("FAIL: cancellation waited for an unresponsive request")
        }
        log("PASS: cancelling in-flight recognition does not wait for the system API")
    }
    let recovered = try await withRecognitionDeadline(seconds: 1) { "fresh text" }
    guard recovered == "fresh text" else { throw GrabError.message("FAIL: recognition recovery") }
    log("PASS: a new request succeeds after timeout and cancellation")
    let image = makeOCRFixture()
    let result = try await OCR.recognize(in: image)
    guard result.contains("GRAB SCREEN TEXT 12345") else { throw GrabError.message("FAIL: async OCR path") }
    log("PASS: asynchronous OCR uses the same queue as screen captures")
    let cancelled = Task { try await OCR.recognize(in: image) }
    cancelled.cancel()
    do {
        _ = try await cancelled.value
        throw GrabError.message("FAIL: cancelled OCR returned a result")
    } catch is CancellationError { log("PASS: cancelled OCR does not return stale text") }
    if ImageAnalyzer.isSupported {
        let analysis = try await ScreenTextAnalysis.analyze(in: image)
        guard analysis.hasResults(for: .text), analysis.transcript.contains("GRAB SCREEN TEXT 12345") else {
            throw GrabError.message("FAIL: full-screen Live Text recognition")
        }
        log("PASS: full-screen Live Text recognizes the detached RGB fixture")
    }
    // Let both simulated late callbacks finish to detect double-resume errors.
    try await Task.sleep(for: .seconds(1))
    log("PASS: late results after cancellation and timeout are discarded safely")
}
