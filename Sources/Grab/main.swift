import AppKit
if CommandLine.arguments.contains("--self-test") || CommandLine.arguments.contains("--ocr-self-test") {
    do { try runSelfTests(includeOCR: CommandLine.arguments.contains("--ocr-self-test")); exit(0) }
    catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
}
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
