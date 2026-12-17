import AppKit
if CommandLine.arguments.contains("--self-test") || CommandLine.arguments.contains("--ocr-self-test") {
    do { try runSelfTests(includeOCR: CommandLine.arguments.contains("--ocr-self-test")); exit(0) }
    catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
}
if CommandLine.arguments.contains("--smart-self-test") {
    setbuf(stdout,nil);setbuf(stderr,nil)
    MainActor.assumeIsolated { SmartPreferences.register() }
    Task { do { try await runSmartValidation(includeGraphics:false);exit(0) } catch { fputs("\(error.localizedDescription)\n",stderr);exit(1) } }
    dispatchMain()
}
if CommandLine.arguments.contains("--speech-smoke") {
    setbuf(stdout,nil);setbuf(stderr,nil)
    Task {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("CopyBar-SpeechSmoke-"+UUID().uuidString)
        do { try await runSpeechSmoke(root:root);try? FileManager.default.removeItem(at:root);exit(0) }
        catch { try? FileManager.default.removeItem(at:root);fputs("SPEECH SMOKE FAILED: \(error.localizedDescription)\n",stderr);exit(1) }
    }
    dispatchMain()
}
if let path=Bundle.main.object(forInfoDictionaryKey:"CopyBarValidationOutput") as? String {
    MainActor.assumeIsolated {
        let app=NSApplication.shared
        let delegate=SmartVerificationDelegate(output:URL(fileURLWithPath:path));app.delegate=delegate
        withExtendedLifetime(delegate) { app.run() }
    }
    exit(0)
}
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
