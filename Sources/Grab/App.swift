import AppKit
import SwiftUI
import Carbon
import ServiceManagement
import ApplicationServices

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let capture = CaptureController()
    private let optionDrag = OptionDragMonitor()
    private var defaultsObserver: NSObjectProtocol?
    private var hotKeys: [HotKey] = []
    private var item: NSStatusItem!
    private var settings: SettingsWindow?
    private let popover = NSPopover()
    private var welcome: WelcomeWindow?
    private var feedbackTimer: Timer?
    private var feedbackGeneration = UUID()
    private var quitMonitor: Any?
    private var historyCopyObserver: NSObjectProtocol?
    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: ["closeAfterCopy": true, "highlightText": true, "optionDragEnabled": true, "autoCopyArea": true])
        SmartPreferences.register()
        ClipboardMonitor.shared.onContent = { content in SmartWindows.shared.suggest(content) }
        ClipboardMonitor.shared.start()
        SmartTaskManager.shared.onCompletion = { job in SmartWindows.shared.transcriptionCompleted(job) }
        NSApp.setActivationPolicy(.accessory)
        let mainMenu = NSMenu(), appItem = NSMenuItem(), appMenu = NSMenu()
        mainMenu.addItem(appItem); appItem.submenu = appMenu
        appMenu.addItem(entry(tr("Select text on screen", "Выделить текст на экране", "Виділити текст на екрані"), #selector(selectText), "2", [.command, .shift]))
        appMenu.addItem(entry(tr("Copy text from an area", "Скопировать текст из области", "Скопіювати текст з ділянки"), #selector(selectRegion), "2", [.command, .option]))
        appMenu.addItem(.separator())
        appMenu.addItem(entry(tr("Settings…", "Настройки…", "Налаштування…"), #selector(showSettings), ",", .command))
        appMenu.addItem(.separator())
        appMenu.addItem(entry(tr("Quit CopyBar", "Завершить CopyBar", "Завершити CopyBar"), #selector(quitApp), "q", .command))
        let editItem = NSMenuItem(), edit = NSMenu(title: "Edit")
        mainMenu.addItem(editItem); editItem.submenu = edit
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        NSApp.mainMenu = mainMenu
        quitMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
            if modifiers == .command && event.keyCode == UInt16(kVK_ANSI_Q) {
                NSApp.terminate(nil)
                return nil
            }
            return event
        }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = CapybaraIcon.frames[0]
        item.button?.toolTip = "CopyBar — screen text"
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        popover.delegate = self
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 360, height: 520)
        historyCopyObserver = NotificationCenter.default.addObserver(forName: .grabHistoryCopied, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.copiedFeedback() }
        }
        capture.onError = { [weak self] in self?.showError($0) }
        capture.onCopied = { [weak self] text in CopyHistory.shared.add(text); ClipboardMonitor.shared.suppressCurrentWrite(); self?.copiedFeedback() }
        optionDrag.canBegin = { [weak self] in self?.capture.canBeginOptionDrag(at: $0) == true }
        optionDrag.onBegin = { [weak self] in self?.capture.beginOptionDrag(at: $0) }
        optionDrag.onUpdate = { [weak self] in self?.capture.updateOptionDrag(to: $0) }
        optionDrag.onFinish = { [weak self] in self?.capture.updateOptionDrag(to: $0, finished: true) }
        optionDrag.onCancel = { [weak self] in self?.capture.dismiss() }
        capture.onDismissed = { [weak self] in self?.optionDrag.cancelGesture(notify: false) }
        optionDrag.onStatusChanged = { [weak self] status in self?.settings?.updateGestureStatus(status) }
        optionDrag.start()
        refreshGestureMenu()
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.optionDrag.refresh(); self?.refreshGestureMenu(); self?.refreshMenuLanguage(); self?.settings?.refreshPermission() }
        }
        hotKeys = [
            HotKey(key: UInt32(kVK_ANSI_2), modifiers: UInt32(cmdKey | shiftKey), id: 1) { [weak self] in self?.selectText() },
            HotKey(key: UInt32(kVK_ANSI_2), modifiers: UInt32(cmdKey | optionKey), id: 2) { [weak self] in self?.selectRegion() }
        ]
        if hotKeys.contains(where: { $0.status != noErr }) {
            showError(tr("A shortcut is in use. Use the CopyBar menu or free ⇧⌘2 / ⌥⌘2 in the other app.", "Горячая клавиша занята. Используйте меню CopyBar или освободите ⇧⌘2 / ⌥⌘2 в другой программе.", "Гарячу клавішу зайнято. Використовуйте меню CopyBar або звільніть ⇧⌘2 / ⌥⌘2 в іншій програмі."))
        }
        if !UserDefaults.standard.bool(forKey: "permissionsOnboardingCompleted") { showWelcome() }
    }
    private func entry(_ title: String, _ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags) -> NSMenuItem {
        let e = NSMenuItem(title: title, action: action, keyEquivalent: key)
        e.keyEquivalentModifierMask = modifiers; e.target = self; return e
    }
    @objc private func toggleOptionDrag() {
        UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: "optionDragEnabled"), forKey: "optionDragEnabled")
        optionDrag.refresh(); refreshGestureMenu()
    }
    private func refreshGestureMenu() {
        item?.menu?.items.first(where: { $0.action == #selector(toggleOptionDrag) })?.state = UserDefaults.standard.bool(forKey: "optionDragEnabled") ? .on : .off
    }
    private func refreshMenuLanguage() {
        func update(_ menu: NSMenu?) {
            for item in menu?.items ?? [] {
                switch item.action {
                case #selector(selectText): item.title = tr("Select text on screen", "Выделить текст на экране", "Виділити текст на екрані")
                case #selector(selectRegion): item.title = tr("Copy text from an area", "Скопировать текст из области", "Скопіювати текст з ділянки")
                case #selector(showSettings): item.title = tr("Settings…", "Настройки…", "Налаштування…")
                case #selector(toggleOptionDrag): item.title = tr("Option + drag", "⌥ + выделение", "⌥ + виділення")
                case #selector(quitApp): item.title = tr("Quit CopyBar", "Завершить CopyBar", "Завершити CopyBar")
                default: break
                }
                if let submenu = item.submenu { update(submenu) }
            }
        }
        update(item?.menu); update(NSApp.mainMenu)
    }
    @objc private func selectText() { start(region: false) }
    @objc private func selectRegion() { start(region: true) }
    private func start(region: Bool) {
        popover.performClose(nil)
        settings?.orderOut(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.capture.begin(region: region) }
    }
    @objc private func statusItemClicked() {
        if let event = NSApp.currentEvent,
           event.type == .rightMouseUp || event.modifierFlags.contains(.control),
           let button = item.button {
            popover.performClose(nil)
            let menu = NSMenu()
            menu.addItem(entry(tr("Quit CopyBar", "Завершить CopyBar", "Завершити CopyBar"), #selector(quitApp), "q", .command))
            NSMenu.popUpContextMenu(menu, with: event, for: button)
        } else { showSettings() }
    }
    @objc private func showSettings() {
        if popover.isShown { popover.performClose(nil); return }
        capture.dismiss()
        if settings == nil {
            settings = SettingsWindow()
            settings?.onArea = { [weak self] in self?.start(region: true) }
            settings?.onWelcome = { [weak self] in self?.showWelcome() }
            settings?.onCapture = { [weak self] in self?.start(region: false) }
        }
        settings?.setPresented(true)
        optionDrag.refresh()
        settings?.updateGestureStatus(optionDrag.status)
        settings?.refreshPermission()
        if popover.contentViewController == nil {
            let controller = NSViewController()
            controller.view = settings!.contentView!
            popover.contentViewController = controller
        }
        if let button = item.button {
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
    func popoverDidClose(_ notification: Notification) { settings?.setPresented(false) }
    private func showWelcome() {
        popover.performClose(nil)
        welcome = WelcomeWindow()
        welcome?.onFinished = { [weak self] in self?.showSettings() }
        welcome?.destination = { [weak self] in
            guard let button = self?.item.button, let window = button.window else { return nil }
            return window.convertToScreen(button.convert(button.bounds, to: nil))
        }
        welcome?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    @objc private func quitApp() { NSApp.terminate(nil) }
    func applicationWillTerminate(_ notification: Notification) {
        if let quitMonitor { NSEvent.removeMonitor(quitMonitor) }
        feedbackTimer?.invalidate()
        if let historyCopyObserver { NotificationCenter.default.removeObserver(historyCopyObserver) }
        ClipboardMonitor.shared.stop();SmartTaskManager.shared.shutdown()
        optionDrag.stop(); capture.dismiss()
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
    }
    func applicationDidChangeScreenParameters(_ notification: Notification) { capture.dismiss() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showSettings(); return true }
    private func showError(_ text: String) {
        let alert = NSAlert(); alert.messageText = "CopyBar"; alert.informativeText = text
        alert.addButton(withTitle: tr("Settings", "Настройки", "Налаштування")); alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { showSettings() }
    }
    private func copiedFeedback() {
        feedbackTimer?.invalidate()
        let generation = UUID()
        feedbackGeneration = generation
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            item.button?.image = CapybaraIcon.frames[0]
            return
        }
        let began = ProcessInfo.processInfo.systemUptime
        feedbackTimer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
            Task { @MainActor [weak self] in
                guard let self, self.feedbackGeneration == generation else { timer.invalidate(); return }
                let elapsed = ProcessInfo.processInfo.systemUptime - began
                if elapsed >= 0.8 {
                    timer.invalidate()
                    self.item.button?.image = CapybaraIcon.frames[0]
                    return
                }
                let amount: Double
                if elapsed < 0.24 {
                    amount = sin(elapsed / 0.24 * .pi / 2)
                } else if elapsed < 0.4 {
                    amount = 1
                } else {
                    amount = (1 + cos((elapsed - 0.4) / 0.4 * .pi)) / 2
                }
                self.item.button?.image = CapybaraIcon.frames[min(24, max(0, Int((amount * 24).rounded())))]
            }
        }
        if let feedbackTimer { RunLoop.main.add(feedbackTimer, forMode: .common) }
    }
}
