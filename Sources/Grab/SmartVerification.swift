import AppKit

private final class ValidationLog:@unchecked Sendable {
    private let lock=NSLock()
    private var lines:[String]=[]
    let url:URL
    init(_ url:URL) { self.url=url }
    func append(_ line:String) {
        lock.lock();defer { lock.unlock() };lines.append(line)
        try? lines.joined(separator:"\n").write(to:url,atomically:true,encoding:.utf8)
    }
}
@MainActor final class SmartVerificationDelegate:NSObject,NSApplicationDelegate {
    let output:URL
    private var window:NSWindow?
    init(output:URL) { self.output=output }
    func applicationDidFinishLaunching(_ notification:Notification) {
        SmartPreferences.register();NSApp.setActivationPolicy(.regular)
        let menu=NSMenu(),appItem=NSMenuItem(),appMenu=NSMenu()
        menu.addItem(appItem);appItem.submenu=appMenu
        let quit=NSMenuItem(title:"Quit verification",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q");quit.target=NSApp
        appMenu.addItem(quit);NSApp.mainMenu=menu
        let window=NSWindow(contentRect:CGRect(x:0,y:0,width:560,height:240),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.title="CopyBar verification";window.isReleasedWhenClosed=false
        let text=NSTextView(frame:window.contentView!.bounds);text.isEditable=false;text.font = .monospacedSystemFont(ofSize:13,weight:.regular);text.string="Running synthetic local checks…"
        window.contentView=text;window.center();window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true);self.window=window
        let log=ValidationLog(output)
        Task {
            do {
                if let root=Bundle.main.object(forInfoDictionaryKey:"CopyBarMediaValidationRoot") as? String {
                    text.string="Testing real media downloads…"
                    try await runMediaValidation(root:URL(fileURLWithPath:root)) { log.append($0) }
                } else if let root=Bundle.main.object(forInfoDictionaryKey:"CopyBarSpeechValidationRoot") as? String {
                    text.string="Testing local speech recognition. Models download on first use…"
                    try await runSpeechValidation(root:URL(fileURLWithPath:root)) { log.append($0) }
                } else { try await runSmartValidation(includeGraphics:true) { log.append($0) } }
                log.append("GUI VALIDATION PASSED");text.string="All local checks passed.\n\n"+(try String(contentsOf:output,encoding:.utf8))
            }
            catch { log.append("GUI VALIDATION FAILED: "+error.localizedDescription);text.string="Verification failed:\n"+error.localizedDescription }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool { true }
}
