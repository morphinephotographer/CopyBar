import AppKit

/// Development-only harness. Renders synthetic text and runs the real Vision
/// request in a normal app process; never captures the user's display.
@MainActor
final class VerificationDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    let output = NSTextView()
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 760, height: 650), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "grab. verification"
        window.isReleasedWhenClosed = false
        let scroll = NSScrollView(frame: window.contentView!.bounds)
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        output.isEditable = false; output.isVerticallyResizable = true
        output.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        output.frame = scroll.bounds
        output.autoresizingMask = [.width]
        output.textContainer?.widthTracksTextView = true
        scroll.documentView = output; window.contentView?.addSubview(scroll)
        output.string = "Running synthetic OCR and gesture regression checks..."
        window.center(); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        Task { @MainActor in
            var lines: [String] = []
            do {
                try runSelfTests(includeOCR: true) { lines.append($0) }
                lines.append("Starting asynchronous screen OCR path...")
                let interim = lines.joined(separator: "\n")
                if let path = Bundle.main.object(forInfoDictionaryKey: "GrabVerificationOutput") as? String {
                    try? interim.write(toFile: path, atomically: true, encoding: .utf8)
                }
                try await runAsyncOCRSelfTests { lines.append($0) }
                lines.append("VERIFICATION PASSED")
            } catch {
                lines.append("VERIFICATION FAILED: " + error.localizedDescription)
            }
            let report = lines.joined(separator: "\n")
            self.output.string = report
            if let path = Bundle.main.object(forInfoDictionaryKey: "GrabVerificationOutput") as? String {
                try? report.write(toFile: path, atomically: true, encoding: .utf8)
            }
            NSApp.terminate(nil)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
@main
struct VerificationMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = VerificationDelegate(); app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
