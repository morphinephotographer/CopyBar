import AppKit
import ApplicationServices

/// Own the complete pointer sequence once accepted. A cancelled sequence must
/// still consume its final mouse-up, otherwise the underlying app gets an orphan.
struct OptionDragState {
    enum Input { case down, drag, up, escape, cancel }
    enum Action: Equatable { case none, start, update, finish, cancel }
    struct Decision { let consume: Bool; let action: Action }
    private(set) var ownsPointer = false
    private(set) var cancelled = false
    private(set) var start = CGPoint.zero

    static func matches(_ flags: CGEventFlags) -> Bool {
        flags.intersection([.maskAlternate, .maskCommand, .maskControl, .maskShift, .maskSecondaryFn]) == .maskAlternate
    }
    mutating func handle(_ input: Input, point: CGPoint = .zero, mayStart: Bool = false) -> Decision {
        switch input {
        case .down:
            guard !ownsPointer, mayStart else { return .init(consume: ownsPointer, action: .none) }
            ownsPointer = true; cancelled = false; start = point
            return .init(consume: true, action: .start)
        case .drag:
            return .init(consume: ownsPointer, action: ownsPointer && !cancelled ? .update : .none)
        case .up:
            guard ownsPointer else { return .init(consume: false, action: .none) }
            let action: Action = cancelled ? .none :
                (abs(point.x - start.x) >= 4 && abs(point.y - start.y) >= 4 ? .finish : .cancel)
            reset()
            return .init(consume: true, action: action)
        case .escape:
            guard ownsPointer, !cancelled else { return .init(consume: false, action: .none) }
            cancelled = true
            return .init(consume: true, action: .cancel)
        case .cancel:
            guard ownsPointer, !cancelled else { return .init(consume: false, action: .none) }
            cancelled = true
            return .init(consume: false, action: .cancel)
        }
    }
    mutating func reset() { ownsPointer = false; cancelled = false; start = .zero }
}

@MainActor
final class OptionDragMonitor {
    enum Status: Equatable { case disabled, needsScreen, needsAccessibility, ready, unavailable }
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var state = OptionDragState()
    private var lastPointerEventTime: TimeInterval = 0
    private var permissionTimer: Timer?
    private(set) var status: Status = .disabled
    var onStatusChanged: ((Status) -> Void)?
    var canBegin: ((CGPoint) -> Bool)?
    var onBegin: ((CGPoint) -> Void)?
    var onUpdate: ((CGPoint) -> Void)?
    var onFinish: ((CGPoint) -> Void)?
    var onCancel: (() -> Void)?

    func start() {
        refresh()
        permissionTimer?.invalidate()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }
    func refresh() {
        // Reconcile missing mouse-up after sleep, display changes or tap disable.
        if state.ownsPointer && ProcessInfo.processInfo.systemUptime - lastPointerEventTime > 0.5 &&
            !CGEventSource.buttonState(.combinedSessionState, button: .left) {
            let d = state.handle(.cancel)
            if d.action == .cancel { onCancel?() }
            state.reset()
        }
        let desired: Status
        if !UserDefaults.standard.bool(forKey: "optionDragEnabled") { desired = .disabled }
        else if !CGPreflightScreenCaptureAccess() { desired = .needsScreen }
        else if !AXIsProcessTrusted() { desired = .needsAccessibility }
        else { desired = .ready }
        if desired != .ready {
            // Keep an existing tap only long enough to drain an accepted gesture.
            let d = state.handle(.cancel)
            if d.action == .cancel { onCancel?() }
            if !state.ownsPointer { removeTap() }
            setStatus(desired); return
        }
        if port == nil { installTap() }
        setStatus(port == nil ? .unavailable : .ready)
    }
    private func setStatus(_ value: Status) {
        guard status != value else { return }
        status = value; onStatusChanged?(value)
    }
    private func installTap() {
        let types: [CGEventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .keyDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                 eventsOfInterest: mask, callback: { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            // Installed exclusively on the main run loop; callback must stay fast.
            return MainActor.assumeIsolated {
                Unmanaged<OptionDragMonitor>.fromOpaque(context).takeUnretainedValue().receive(type, event)
            }
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let port else { return }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port); self.port = nil; return
        }
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }
    private func receive(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            cancelGesture()
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        let point = CaptureGeometry.appKitPoint(fromQuartz: event.location, primaryTop: NSScreen.screens.first?.frame.maxY ?? 0)
        let input: OptionDragState.Input
        switch type {
        case .leftMouseDown: input = .down
        case .leftMouseDragged: input = .drag
        case .leftMouseUp: input = .up
        case .keyDown:
            guard state.ownsPointer, event.getIntegerValueField(.keyboardEventKeycode) == 53 else { return Unmanaged.passUnretained(event) }
            input = .escape
        default: return Unmanaged.passUnretained(event)
        }
        if type != .keyDown { lastPointerEventTime = ProcessInfo.processInfo.systemUptime }
        let mayStart = type == .leftMouseDown && status == .ready &&
            UserDefaults.standard.bool(forKey: "optionDragEnabled") &&
            OptionDragState.matches(event.flags) && canBegin?(point) == true
        let d = state.handle(input, point: point, mayStart: mayStart)
        switch d.action {
        case .start: onBegin?(point)
        case .update: onUpdate?(point)
        case .finish: onFinish?(point)
        case .cancel: onCancel?()
        case .none: break
        }
        return d.consume ? nil : Unmanaged.passUnretained(event)
    }
    func cancelGesture(notify: Bool = true) {
        let d = state.handle(.cancel)
        if notify && d.action == .cancel { onCancel?() }
    }
    func stop() {
        permissionTimer?.invalidate(); permissionTimer = nil
        cancelGesture(); state.reset(); removeTap(); setStatus(.disabled)
    }
    private func removeTap() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        source = nil
        if let port { CFMachPortInvalidate(port) }
        port = nil
    }
}
