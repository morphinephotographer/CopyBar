import AppKit
import ScreenCaptureKit
import VisionKit

@MainActor
final class CaptureController {
    private var window: CaptureWindow?
    private var monitor: Any?
    private var analysisTask: Task<Void, Never>?
    private var previousApp: NSRunningApplication?
    private var generation = UUID()
    private struct OptionSelection { let start: CGPoint; var current: CGPoint; var finished = false }
    private var optionSelection: OptionSelection?
    private var captureScreenFrame: CGRect?
    private var recognizedRegionText: String?
    private var captureWatchdog: Task<Void, Never>?
    var onDismissed: (() -> Void)?
    var isActive: Bool { window != nil || isBusy }

    func canBeginOptionDrag(at point: CGPoint) -> Bool {
        guard CGPreflightScreenCaptureAccess() else { return false }
        // An occluded settings window must not block gestures in another app.
        return CaptureGeometry.allowsOptionStart(at: point, visibleFrames: NSScreen.screens.map(\.visibleFrame),
            ownWindowFrames: NSApp.windows.filter(\.isVisible).map(\.frame),
            ownAppIsFrontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier,
            captureActive: isActive)
    }
    func beginOptionDrag(at point: CGPoint) { begin(region: true, optionStart: point) }
    func updateOptionDrag(to point: CGPoint, finished: Bool = false) {
        guard var selection = optionSelection else { return }
        selection.current = point; selection.finished = finished; optionSelection = selection
        showOptionSelection()
    }
    private func showOptionSelection() {
        guard let selection = optionSelection, let panel = window, let frame = captureScreenFrame else { return }
        let rect = CaptureGeometry.localSelection(start: selection.start, end: selection.current, screenFrame: frame)
        panel.setExternalSelection(rect)
        if selection.finished { panel.onRegion?(rect) }
    }
    private(set) var isBusy = false
    var onError: ((String) -> Void)?
    var onCopied: ((String) -> Void)?

    func begin(region: Bool, optionStart: CGPoint? = nil) {
        if window != nil { dismiss(); return }
        guard !isBusy else { return }
        guard CGPreflightScreenCaptureAccess() else {
            onError?(tr("Allow Screen Recording in CopyBar settings, then try again.", "Разрешите запись экрана в настройках CopyBar и повторите.", "Дозвольте запис екрана в налаштуваннях CopyBar і повторіть."))
            return
        }
        guard region || ImageAnalyzer.isSupported else {
            onError?(tr("Live Text is not supported on this Mac.", "Live Text не поддерживается на этом Mac.", "Live Text не підтримується на цьому Mac.")); return
        }
        let point = optionStart ?? NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main,
              let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return }
        previousApp = NSWorkspace.shared.frontmostApplication
        optionSelection = optionStart.map { OptionSelection(start: $0, current: $0) }
        captureScreenFrame = screen.frame
        recognizedRegionText = nil
        let token = UUID(); generation = token; isBusy = true
        captureWatchdog?.cancel()
        captureWatchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, let self, self.generation == token, self.window == nil else { return }
            self.dismiss()
            self.onError?(tr("Screen capture timed out. Try again.", "Истекло время захвата экрана. Повторите.", "Час очікування захоплення екрана минув. Повторіть."))
        }
        analysisTask = Task { [weak self] in
            guard let self else { return }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard !Task.isCancelled, self.generation == token else { return }
                guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                    throw GrabError.message(tr("The display disconnected. Try again.", "Экран отключён. Повторите захват.", "Екран від’єднано. Повторіть захоплення."))
                }
                let ownWindows = content.windows.filter { $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier }
                let filter = SCContentFilter(display: display, excludingWindows: ownWindows)
                let config = SCStreamConfiguration()
                config.width = Int(screen.frame.width * screen.backingScaleFactor)
                config.height = Int(screen.frame.height * screen.backingScaleFactor)
                config.showsCursor = false
                config.captureResolution = .best
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                guard !Task.isCancelled, self.generation == token else { return }
                // A display can disconnect or move while the async capture is running.
                guard NSScreen.screens.contains(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == displayID && $0.frame == screen.frame }) else {
                    throw GrabError.message(tr("Display layout changed. Try again.", "Расположение экранов изменилось. Повторите.", "Розташування екранів змінилося. Повторіть."))
                }
                self.captureWatchdog?.cancel(); self.captureWatchdog = nil
                let panel = CaptureWindow(screen: screen, image: image, region: region, externalSelection: optionStart != nil)
                self.window = panel
                panel.onCancel = { [weak self] in self?.dismiss() }
                panel.onRegionBegin = { [weak self] in self?.recognizedRegionText = nil }
                panel.onRegion = { [weak self, weak panel] rect in
                    guard let self, let panel else { return }
                    if rect.width < 4 || rect.height < 4 {
                        if self.optionSelection != nil { self.dismiss() }
                        return
                    }
                    self.recognizeRegion(rect, image: image, panel: panel, token: token)
                }
                self.installKeyboardMonitor()
                NSApp.activate(ignoringOtherApps: true)
                panel.makeKeyAndOrderFront(nil)
                if region {
                    self.isBusy = false
                    self.showOptionSelection()
                } else {
                    let analysis = try await ScreenTextAnalysis.analyze(in: image)
                    guard !Task.isCancelled, self.generation == token else { return }
                    panel.liveText.analysis = analysis
                    panel.liveText.selectableItemsHighlighted = UserDefaults.standard.bool(forKey: "highlightText")
                    panel.setMessage(analysis.hasResults(for: .text)
                        ? tr("Select text · ⌘C copy · ⌘A select all · Esc close", "Выделите текст · ⌘C копировать · ⌘A всё · Esc закрыть", "Виділіть текст · ⌘C копіювати · ⌘A все · Esc закрити")
                        : tr("No text found · Esc close", "Текст не найден · Esc закрыть", "Текст не знайдено · Esc закрити"))
                    panel.makeFirstResponder(panel.liveText)
                    self.isBusy = false
                }
            } catch {
                guard self.generation == token, !Task.isCancelled else { return }
                if !region, error is RecognitionTimeout, let panel = self.window {
                    // Keep the captured frame usable if macOS Live Text stalls.
                    // Its late response cannot update this window after this task ends.
                    self.isBusy = false
                    panel.enableRegionSelection()
                    panel.setMessage(tr("Live Text took too long. Drag an area to copy · Esc close", "Выделите область для копирования · Esc закрыть", "Виділіть ділянку для копіювання · Esc закрити"))
                    return
                }
                self.dismiss()
                self.onError?(error.localizedDescription)
            }
        }
    }

    private func recognizeRegion(_ rect: CGRect, image: CGImage, panel: CaptureWindow, token: UUID) {
        guard !isBusy else { return }
        let cropRect = CaptureGeometry.pixelCrop(rect, viewSize: panel.contentView!.bounds.size,
                                                imageSize: CGSize(width: image.width, height: image.height))
        guard cropRect.width >= 3, cropRect.height >= 3, let cropped = image.cropping(to: cropRect) else { return }
        isBusy = true
        recognizedRegionText = nil
        panel.setRegionEnabled(false)
        panel.setMessage(tr("Recognizing…", "Распознавание…", "Розпізнавання…"))
        analysisTask = Task { [weak self] in
            do {
                let text = try await OCR.recognize(in: cropped)
                guard let self, !Task.isCancelled, self.generation == token else { return }
                self.isBusy = false
                panel.setRegionEnabled(true)
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    panel.allowRegionRetry()
                    self.optionSelection = nil
                    panel.setMessage(tr("No text found. Select another area · Esc close", "Текст не найден. Выделите другую область · Esc закрыть", "Текст не знайдено. Виділіть іншу ділянку · Esc закрити"))
                } else {
                    self.recognizedRegionText = text
                    if UserDefaults.standard.bool(forKey: "autoCopyArea") {
                        self.copy(text, close: true)
                    } else {
                        self.optionSelection = nil
                        panel.allowRegionRetry()
                        panel.setMessage(tr("Text recognized · ⌘C copy · Esc close", "Текст распознан · ⌘C копировать · Esc закрыть", "Текст розпізнано · ⌘C копіювати · Esc закрити"))
                    }
                }
            } catch {
                guard let self, self.generation == token, !Task.isCancelled else { return }
                if error is RecognitionTimeout {
                    self.isBusy = false
                    self.optionSelection = nil
                    panel.setRegionEnabled(true)
                    panel.allowRegionRetry()
                    panel.setMessage(tr("Recognition timed out. Select a smaller area · Esc close", "Выделите меньшую область · Esc закрыть", "Виділіть меншу ділянку · Esc закрити"))
                    return
                }
                self.dismiss(); self.onError?(error.localizedDescription)
            }
        }
    }

    private func installKeyboardMonitor() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, NSApp.keyWindow === window else { return event }
            if event.keyCode == 53 { self.dismiss(); return nil }
            if isCopy(event) {
                guard !self.isBusy else { NSSound.beep(); return nil }
                let text = self.recognizedRegionText ?? window.liveText.selectedText
                guard !text.isEmpty else { NSSound.beep(); return nil }
                self.copy(text, close: UserDefaults.standard.bool(forKey: "closeAfterCopy"))
                return nil
            }
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 0 && modifiers == .command { // physical A, independent of layout
                let text = window.liveText.text
                if !text.isEmpty { window.liveText.selectedRanges = [text.startIndex..<text.endIndex] }
                return nil
            }
            return event
        }
    }

    private func copy(_ text: String, close: Bool) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if pasteboard.setString(text, forType: .string) {
            if close { dismiss() }
            else { window?.setMessage(tr("Copied · select more text or Esc close", "Скопировано · выделите ещё или Esc закрыть", "Скопійовано · виділіть ще або Esc закрити")) }
            onCopied?(text)
        }
    }

    func dismiss() {
        generation = UUID()
        captureWatchdog?.cancel(); captureWatchdog = nil
        optionSelection = nil; captureScreenFrame = nil; recognizedRegionText = nil
        analysisTask?.cancel(); analysisTask = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        // orderOut first; release all screen pixels and analysis with the window.
        window?.orderOut(nil); window = nil
        isBusy = false
        if let previousApp, !previousApp.isTerminated { previousApp.activate(options: []) }
        previousApp = nil
        onDismissed?()
    }
}

enum GrabError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

@MainActor
final class CaptureWindow: NSWindow {
    let liveText = ImageAnalysisOverlayView()
    private let message = NSTextField(labelWithString: "")
    private var regionView: RegionSelectionView?
    var onCancel: (() -> Void)?
    var onRegion: ((CGRect) -> Void)?
    var onRegionBegin: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    init(screen: NSScreen, image: CGImage, region: Bool, externalSelection: Bool = false) {
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        backgroundColor = .black; hasShadow = false
        let root = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        contentView = root
        let imageView = NSImageView(frame: root.bounds)
        imageView.image = NSImage(cgImage: image, size: root.bounds.size)
        imageView.imageScaling = .scaleAxesIndependently
        imageView.autoresizingMask = [.width, .height]
        root.addSubview(imageView)
        if region {
            let selection = RegionSelectionView(frame: root.bounds)
            regionView = selection
            selection.externallyDriven = externalSelection
            selection.onBegin = { [weak self] in self?.onRegionBegin?() }
            selection.onSelection = { [weak self] in self?.onRegion?($0) }
            selection.onCancel = { [weak self] in self?.onCancel?() }
            root.addSubview(selection)
        } else {
            liveText.frame = root.bounds
            liveText.autoresizingMask = [.width, .height]
            liveText.trackingImageView = imageView
            liveText.preferredInteractionTypes = .textSelection
            liveText.isSupplementaryInterfaceHidden = true
            imageView.addSubview(liveText)
        }
        let badge = NSVisualEffectView(frame: CGRect(x: max(12, (root.bounds.width - 580) / 2), y: 24, width: min(580, root.bounds.width - 24), height: 42))
        badge.material = .hudWindow; badge.state = .active; badge.blendingMode = .withinWindow
        badge.wantsLayer = true; badge.layer?.cornerRadius = 14
        root.addSubview(badge)
        message.frame = badge.bounds.insetBy(dx: 12, dy: 12)
        message.autoresizingMask = [.width, .height]
        message.font = .systemFont(ofSize: 13, weight: .medium)
        message.alignment = .center; message.lineBreakMode = .byTruncatingTail
        badge.addSubview(message)
        setMessage(region
            ? tr("Drag an area to copy its text · Esc close", "Выделите область — текст скопируется · Esc закрыть", "Виділіть ділянку — текст скопіюється · Esc закрити")
            : tr("Recognizing text… · Esc close", "Распознавание текста… · Esc закрыть", "Розпізнавання тексту… · Esc закрити"))
        setFrame(screen.frame, display: false)
    }
    func setMessage(_ text: String) { message.stringValue = text }
    func enableRegionSelection() {
        guard regionView == nil, let root = contentView else { return }
        liveText.analysis = nil
        liveText.removeFromSuperview()
        let selection = RegionSelectionView(frame: root.bounds)
        selection.onBegin = { [weak self] in self?.onRegionBegin?() }
        selection.onSelection = { [weak self] in self?.onRegion?($0) }
        selection.onCancel = { [weak self] in self?.onCancel?() }
        root.addSubview(selection, positioned: .below, relativeTo: root.subviews.last)
        regionView = selection
        root.window?.makeFirstResponder(selection)
        root.window?.invalidateCursorRects(for: selection)
    }
    func setExternalSelection(_ rect: CGRect) { regionView?.setSelection(rect) }
    func allowRegionRetry() { regionView?.externallyDriven = false }
    func setRegionEnabled(_ enabled: Bool) { regionView?.selectionEnabled = enabled }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

@MainActor
final class RegionSelectionView: NSView {
    var onSelection: ((CGRect) -> Void)?
    var onBegin: (() -> Void)?
    var onCancel: (() -> Void)?
    var externallyDriven = false
    var selectionEnabled = true
    func setSelection(_ rect: CGRect) { selection = rect; needsDisplay = true }
    private var origin: CGPoint?
    private var selection = CGRect.zero
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func mouseDown(with event: NSEvent) {
        guard !externallyDriven, selectionEnabled else { return }
        onBegin?()
        origin = convert(event.locationInWindow, from: nil)
        selection = .zero; needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard !externallyDriven, selectionEnabled, let origin else { return }
        let point = convert(event.locationInWindow, from: nil)
        selection = CGRect(x: origin.x, y: origin.y, width: point.x - origin.x, height: point.y - origin.y).standardized.intersection(bounds)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard !externallyDriven, selectionEnabled else { return }
        mouseDragged(with: event)
        if selection.width >= 3 && selection.height >= 3 { onSelection?(selection) }
        origin = nil
    }
    override func rightMouseDown(with event: NSEvent) { onCancel?() }
    override func draw(_ dirtyRect: NSRect) {
        let mask = NSBezierPath(rect: bounds)
        if !selection.isEmpty { mask.appendRect(selection) }
        mask.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.22).setFill(); mask.fill()
        if !selection.isEmpty {
            NSColor.white.setStroke()
            let border = NSBezierPath(rect: selection); border.lineWidth = 1.5; border.stroke()
        }
    }
}
