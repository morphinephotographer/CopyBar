import AppKit
import SwiftUI
import ServiceManagement
import ApplicationServices

@MainActor
final class WindowState: ObservableObject {
    @Published var active = false
    @Published var tab = 0
    @Published var animationStart = Date()
    func setPresented(_ presented: Bool) {
        active = presented
        if presented { tab = 0; animationStart = Date() }
    }
    @Published var status = ""
    @Published var ready = false
    @Published var screen = false
    @Published var accessibility = false
    @Published var login = SMAppService.mainApp.status == .enabled
    var welcome: (() -> Void)?
    var area: (() -> Void)?
    var capture: (() -> Void)?
    func refresh() {
        screen = CGPreflightScreenCaptureAccess()
        accessibility = AXIsProcessTrusted()
        login = SMAppService.mainApp.status == .enabled
    }
    func permission(_ screenAccess: Bool) {
        if screenAccess { _ = CGRequestScreenCaptureAccess() }
        else { _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary) }
        refresh()
        if !(screenAccess ? screen : accessibility), let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(screenAccess ? "ScreenCapture" : "Accessibility")") { NSWorkspace.shared.open(url) }
    }
    func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch {
            let alert = NSAlert()
            alert.messageText = tr("Could not change login item", "Не удалось изменить автозапуск", "Не вдалося змінити автозапуск")
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
        refresh()
    }
}

@MainActor
final class SettingsWindow: NSWindow, NSWindowDelegate {
    private let model = WindowState()
    private var observer: NSObjectProtocol?
    private var lastStatus: OptionDragMonitor.Status = .disabled
    var onArea: (() -> Void)? { didSet { model.area = onArea } }
    var onWelcome: (() -> Void)? { didSet { model.welcome = onWelcome } }
    var onCapture: (() -> Void)? { didSet { model.capture = onCapture } }
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 360, height: 520), styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        delegate = self
        title = "CopyBar"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { standardWindowButton(button)?.isHidden = true }
        contentView = NSHostingView(rootView: MainWindowView(model: model))
        center()
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshPermission() }
        }
        refreshPermission()
    }
    func setPresented(_ presented: Bool) { model.setPresented(presented); refreshPermission() }
    func windowDidBecomeKey(_ notification: Notification) { model.active = true }
    func windowDidResignKey(_ notification: Notification) { model.active = false }
    func refreshPermission() { model.refresh(); updateGestureStatus(lastStatus) }
    func updateGestureStatus(_ status: OptionDragMonitor.Status) {
        lastStatus = status
        model.ready = status == .ready
        switch status {
        case .ready: model.status = tr("Ready to capture", "Готово к выделению", "Готово до виділення")
        case .disabled: model.status = tr("Option selection is off", "Выделение с ⌥ выключено", "Виділення з ⌥ вимкнено")
        case .needsScreen: model.status = tr("Allow screen access", "Разрешите доступ к экрану", "Дозвольте доступ до екрана")
        case .needsAccessibility: model.status = tr("Allow Accessibility", "Разрешите Универсальный доступ", "Дозвольте Доступність")
        case .unavailable: model.status = tr("Check permissions", "Проверьте разрешения", "Перевірте дозволи")
        }
    }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
}

/// The same regular glass cards and neutral material shell used by Drop.
struct GlassPanel: ViewModifier {
    var radius: CGFloat = 22
    var clear = false
    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: radius))
        } else {
            content.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(.white.opacity(0.20), lineWidth: 0.8).allowsHitTesting(false))
        }
    }
}

private struct CaptureActionButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .medium)).lineLimit(1)
            .padding(.horizontal, 10).frame(maxWidth: .infinity).frame(height: 36)
            .modifier(GlassPanel(radius: 18))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
    }
}

private struct CircularGlass: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: .circle)
        } else {
            content.background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.20), lineWidth: 0.8).allowsHitTesting(false))
        }
    }
}

private struct MainWindowView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var model: WindowState
    @ObservedObject private var history = CopyHistory.shared
    @ObservedObject private var tasks = SmartTaskManager.shared
    @LocalState private var dropTargeted = false
    @AppStorage("optionDragEnabled") private var optionDrag = true
    @AppStorage("autoCopyArea") private var autoCopy = true
    @AppStorage("closeAfterCopy") private var closeAfterCopy = true
    @AppStorage("highlightText") private var highlight = true
    @AppStorage("appTheme") private var theme = "system"
    @AppStorage("appLanguage") private var language = "system"
    @StateObject private var paging = HistoryPaging()
    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .center) {
                if model.tab == 0 {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text("CopyBar")
                            .font(.system(size: 27, weight: .semibold)).tracking(-0.9)
                        Image(nsImage: CapybaraIcon.wordmark)
                            .resizable().interpolation(.high)
                            .frame(width: NSFont.systemFont(ofSize: 27, weight: .semibold).xHeight * 1.08 * 14 / 12.8,
                                   height: NSFont.systemFont(ofSize: 27, weight: .semibold).xHeight * 1.08)
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] }
                            .accessibilityHidden(true)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("CopyBar")
                } else {
                    Text(tr("Settings", "Настройки", "Налаштування"))
                        .font(.system(size: 27, weight: .semibold)).tracking(-0.9)
                }
                Spacer(minLength: 4)
                if model.tab == 0 {
                    Button { SmartWindows.shared.importFiles() } label:{ Image(systemName:"plus").font(.system(size:13)).frame(width:26,height:30) }.buttonStyle(.plain).help(tr("Import files","Импорт файлов","Імпорт файлів"))
                    Button { SmartWindows.shared.tasks() } label: {
                        HStack(spacing: 3) {
                            Text(S.tasks)
                            if tasks.activeCount > 0 { Text(String(tasks.activeCount)).monospacedDigit().foregroundStyle(Color.accentColor) }
                        }.font(.system(size: 12, weight: .medium)).lineLimit(1).padding(.horizontal, 6).frame(height: 28)
                            .background(.primary.opacity(0.06), in: Capsule())
                    }.buttonStyle(.plain).help(S.tasks)
                }
                Button {
                    model.tab = model.tab == 0 ? 1 : 0
                    model.refresh()
                } label: {
                    Image(systemName: model.tab == 0 ? "gearshape" : "xmark")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary).frame(width: 34, height: 34)
                        .contentShape(Circle())
                }.buttonStyle(.plain).modifier(CircularGlass())
                    .help(model.tab == 0 ? tr("Settings", "Настройки", "Налаштування") : tr("Close settings", "Закрыть настройки", "Закрити налаштування"))
                    .accessibilityLabel(model.tab == 0 ? tr("Settings", "Настройки", "Налаштування") : tr("Close settings", "Закрыть настройки", "Закрити налаштування"))
            }.padding(.horizontal, 4)
            if model.tab == 0 {
                captureSection
                historyView
            } else {
                settingsView
            }
            if model.tab == 0 && (!model.screen || !model.accessibility) {
                HStack(spacing: 6) {
                    Circle().fill(Color.orange).frame(width: 5, height: 5)
                    Text(!model.screen
                         ? tr("Allow screen access", "Разрешите доступ к экрану", "Дозвольте доступ до екрана")
                         : tr("Allow Accessibility", "Разрешите Универсальный доступ", "Дозвольте Доступність"))
                        .font(.system(size: 10)).lineLimit(1)
                    Spacer(minLength: 0)
                }.foregroundStyle(.secondary).padding(.horizontal, 4)
            }
        }.padding(16).frame(width: 360, height: 520)
            .background(.ultraThinMaterial)
            .overlay(RoundedRectangle(cornerRadius:20).strokeBorder(dropTargeted ? Color.accentColor:Color.clear,lineWidth:2))
            .onDrop(of:["public.file-url","public.url","public.utf8-plain-text"],isTargeted:$dropTargeted) { providers in
                guard UserDefaults.standard.bool(forKey:"smartDrop") else { return false };Task { await SmartDrop.receive(providers) };return true
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contextMenu {
                Button(tr("Quit CopyBar", "Завершить CopyBar", "Завершити CopyBar")) { NSApp.terminate(nil) }
                    .keyboardShortcut("q", modifiers: .command)
            }
            .preferredColorScheme(theme == "dark" ? .dark : theme == "light" ? .light : nil)
            .environment(\.locale, Locale(identifier: language == "system" ? Locale.current.identifier : language))
    }
    private func roundedMenu(_ title: String, selection: Binding<String>, options: [(String, String)]) -> some View {
        Menu {
            ForEach(options, id: \.0) { option in
                Button { selection.wrappedValue = option.0 } label: {
                    if selection.wrappedValue == option.0 { Label(option.1, systemImage: "checkmark") }
                    else { Text(option.1) }
                }
            }
        } label: {
            HStack(spacing: 7) {
                Text(options.first(where: { $0.0 == selection.wrappedValue })?.1 ?? title).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
            }.font(.system(size: 11)).padding(.horizontal, 10).frame(width: 112, height: 28)
                .modifier(GlassPanel(radius: 14, clear: true)).contentShape(Capsule())
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(title)
    }
    private var captureSection: some View {
        VStack(spacing: 12) {
            Text(tr("Grab text anywhere", "Текст из любого места", "Текст із будь-якого місця"))
                .font(.system(size: 20, weight: .semibold)).tracking(-0.5)
                .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
            CapturePreview(active: model.active, start: model.animationStart, autoCopy: autoCopy)
                .frame(height: reduceMotion ? 120 : 104)
            HStack(spacing: 10) {
                Button { model.capture?() } label: {
                    Label(tr("Select text", "Выбрать текст", "Вибрати текст"), systemImage: "text.viewfinder")
                }.help(tr("Select text · ⇧⌘2", "Выбрать текст · ⇧⌘2", "Вибрати текст · ⇧⌘2"))
                Button { model.area?() } label: {
                    Label(tr("Copy area", "Текст из области", "Текст із ділянки"), systemImage: "viewfinder")
                }
                    .help(tr("Copy an area · ⌥⌘2", "Текст из области · ⌥⌘2", "Текст із ділянки · ⌥⌘2"))
                    .accessibilityLabel(tr("Copy an area", "Текст из области", "Текст із ділянки"))
            }.buttonStyle(CaptureActionButton())
        }.padding(.vertical, 6).frame(maxWidth: .infinity)
    }
    @State private var query = ""
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var matches: [CopiedText] {
        term.isEmpty ? history.entries : history.entries.filter { $0.text.localizedCaseInsensitiveContains(term) }
    }
    private var pageCount: Int { max(1, (matches.count + 2) / 3) }
    private var currentPage: Int { min(paging.page, pageCount - 1) }
    private var visibleEntries: [CopiedText] { Array(matches.dropFirst(currentPage * 3).prefix(3)) }
    private var historyView: some View {
        VStack(spacing: 10) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(tr("Search history", "Поиск по истории", "Пошук в історії"), text: $query)
                    .textFieldStyle(.plain).font(.system(size: 12))
                    .onChange(of: query) { _, _ in paging.page = 0 }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel(tr("Clear search","Сбросить поиск","Очистити пошук"))
                }


                Text(term.isEmpty ? "\(history.entries.count) / 50" : "\(matches.count) / \(history.entries.count)").font(.system(size: 10)).monospacedDigit().foregroundStyle(.secondary)
                if query.isEmpty && !history.entries.isEmpty {
                    Button { history.clear(); paging.page = 0 } label: {
                        Image(systemName: "trash").font(.system(size: 11)).foregroundStyle(.secondary)
                    }.buttonStyle(.plain)
                        .help(tr("Clear history", "Очистить историю", "Очистити історію"))
                        .accessibilityLabel(tr("Clear history", "Очистить историю", "Очистити історію"))
                }
            }.padding(.horizontal, 4)
            VStack(spacing: 0) {
                if !term.isEmpty && matches.isEmpty {
                    Text(tr("No matches","Ничего не найдено","Нічого не знайдено"))
                        .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if history.entries.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "doc.on.clipboard").font(.system(size: 23, weight: .light)).foregroundStyle(.secondary)
                            .frame(width: 46, height: 46)
                            .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 15))
                        Text(tr("Your words, right here", "Ваши тексты будут здесь", "Ваші тексти будуть тут")).font(.system(size: 12, weight: .medium))
                        Text(tr("The last 50 copies stay at hand", "Последние 50 копий всегда под рукой", "Останні 50 копій завжди під рукою"))
                            .font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)

                    }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(visibleEntries) { entry in
                                historyEntry(entry)
                                if entry.id != visibleEntries.last?.id { Divider().opacity(0.6) }
                            }
                        }.padding(.horizontal, 20).padding(.vertical, 6)
                    }.scrollIndicators(.hidden)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .id(String(currentPage) + ":" + term)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(GlassPanel(radius: 22, clear: true))
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            if pageCount > 1 {
                HStack(spacing: 12) {
                    Spacer()
                    Button { paging.page = max(0, currentPage - 1) } label: { Image(systemName: "chevron.left") }
                        .disabled(currentPage == 0).accessibilityLabel(tr("Previous page", "Предыдущая страница", "Попередня сторінка"))
                    Text("\(currentPage + 1) / \(pageCount)").monospacedDigit()
                    Button { paging.page = min(pageCount - 1, currentPage + 1) } label: { Image(systemName: "chevron.right") }
                        .disabled(currentPage + 1 >= pageCount).accessibilityLabel(tr("Next page", "Следующая страница", "Наступна сторінка"))
                    Spacer()
                }.font(.system(size: 11)).foregroundStyle(.secondary).buttonStyle(.plain).padding(.horizontal, 4)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: history.entries.first?.id) { _, _ in paging.page = 0 }
            .onChange(of: pageCount) { _, count in paging.page = min(paging.page, count - 1) }
    }
    private func historyEntry(_ entry: CopiedText) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(entry.text).font(.system(size: 13, weight: .light)).lineSpacing(3.5)
                .lineLimit(visibleEntries.count == 1 ? 6 : 3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).help(entry.text)
            HStack(spacing: 6) {
                Text(entry.date, style: .time).font(.system(size: 10)).monospacedDigit().foregroundStyle(.secondary)
                Spacer(minLength: 8)
                let content=entry.content ?? ContentDetector.detect(text:entry.text)
                if !ActionResolver.actions(for:content).isEmpty { Menu { ForEach(ActionResolver.actions(for:content)) { action in Button(action.title) { SmartWindows.shared.suggest(content,force:true,action:action) } } } label:{ Image(systemName:"bolt") }.menuStyle(.borderlessButton).fixedSize() }
                Button { history.copy(entry) } label: {
                    Image(systemName: "doc.on.doc").frame(width: 26, height: 26).contentShape(RoundedRectangle(cornerRadius: 9))
                }.help(tr("Copy", "Копировать", "Копіювати"))
                    .accessibilityLabel(tr("Copy", "Копировать", "Копіювати"))
                Button { history.remove(entry.id) } label: {
                    Image(systemName: "trash").frame(width: 26, height: 26).contentShape(RoundedRectangle(cornerRadius: 9))
                }.help(tr("Delete", "Удалить", "Видалити"))
                    .accessibilityLabel(tr("Delete", "Удалить", "Видалити"))
            }.font(.system(size: 11)).foregroundStyle(.secondary).buttonStyle(.plain)
        }.padding(.vertical, 14).frame(maxWidth: .infinity, alignment: .leading)
    }
    private var settingsView: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle(tr("Permissions", "Разрешения", "Дозволи")).padding(.horizontal, 4)
                VStack(spacing: 0) {
                    permissionRow(tr("Screen access", "Доступ к экрану", "Доступ до екрана"), granted: model.screen, screen: true)
                    permissionRow(tr("Accessibility", "Универсальный доступ", "Доступність"), granted: model.accessibility, screen: false)
                }.padding(.vertical, 6).modifier(SettingsCard())
            }
            VStack(spacing: 0) {
                setting(tr("Option + selection", "Выделение с ⌥", "Виділення з ⌥"), icon: "cursorarrow", value: $optionDrag)
                setting(tr("Copy automatically", "Автокопирование", "Автокопіювання"), icon: "doc.on.doc", value: $autoCopy)
                setting(tr("Highlight text", "Подсветка текста", "Підсвічування тексту"), icon: "text.viewfinder", value: $highlight)
                setting(tr("Close after copying", "Закрывать после ⌘C", "Закривати після ⌘C"), icon: "rectangle.portrait.and.arrow.right", value: $closeAfterCopy)
            }.padding(.vertical, 6).modifier(SettingsCard())
            VStack(spacing: 0) {
                setting(tr("Launch at login", "Запуск с macOS", "Запуск із macOS"), icon: "power", value: Binding(get: { model.login }, set: { model.setLogin($0) }))
                HStack(spacing: 10) {
                    Text(tr("Appearance", "Оформление", "Оформлення"))
                    Spacer()
                    roundedMenu(tr("Appearance", "Оформление", "Оформлення"), selection: $theme, options: [
                        ("system", tr("System", "Системное", "Системне")),
                        ("light", tr("Light", "Светлое", "Світле")),
                        ("dark", tr("Dark", "Тёмное", "Темне"))])
                }.padding(.horizontal, 14).frame(height: 35)
                HStack(spacing: 10) {
                    Text(tr("Language", "Язык", "Мова"))
                    Spacer()
                    roundedMenu(tr("Language", "Язык", "Мова"), selection: $language, options: [
                        ("system", tr("System", "Системный", "Системна")),
                        ("en", "English"), ("uk", "Українська"), ("ru", "Русский")])
                }.padding(.horizontal, 14).frame(height: 35)
            }.padding(.vertical, 6).modifier(SettingsCard())
            HStack {
                Button { SmartWindows.shared.settings() } label:{ Label(S.smart,systemImage:"bolt").font(.system(size:11)).foregroundStyle(.secondary) }.buttonStyle(.plain)
                Spacer()
                Button { model.welcome?() } label:{ Image(systemName:"questionmark.circle").font(.system(size:13)).foregroundStyle(.secondary) }.buttonStyle(.plain).help(tr("How to use CopyBar","Как пользоваться CopyBar","Як користуватися CopyBar"))
            }.padding(.horizontal,4).padding(.vertical,4)
        }.font(.system(size: 12)).frame(maxHeight: .infinity, alignment: .top)
    }
    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
    }
    private func setting(_ title: String, icon: String, value: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
            Toggle(title, isOn: value).labelsHidden().toggleStyle(.switch).controlSize(.mini)
        }.padding(.horizontal, 14).frame(height: 35)
    }
    private func permissionRow(_ title: String, granted: Bool, screen: Bool) -> some View {
        Button { model.permission(screen) } label: {
            HStack(spacing: 10) {
                Text(title).font(.system(size: 12))
                Spacer()
                Image(systemName: granted ? "checkmark.circle.fill" : "arrow.up.right.circle")
                    .font(.system(size: 13)).foregroundStyle(granted ? Color.green : Color.accentColor)
            }.padding(.horizontal, 14).frame(height: 35).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

}

private final class HistoryPaging: ObservableObject {
    @Published var page = 0
}

private struct SettingsCard: ViewModifier {
    func body(content: Content) -> some View {
        content.modifier(GlassPanel(radius: 24, clear: true))
    }
}


private struct CapturePreview: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var active: Bool
    let start: Date
    var autoCopy: Bool
    private func instruction(for phase: Int) -> String {
        switch phase {
        case 0: return tr("Hold Option ⌥", "Зажмите Option ⌥", "Затисніть Option ⌥")
        case 1: return tr("Drag to select an area", "Выделите область мышью", "Виділіть ділянку мишею")
        case 2: return autoCopy
            ? tr("Text is copied automatically", "Текст скопирован автоматически", "Текст скопійовано автоматично")
            : tr("Press ⌘C to copy", "Нажмите ⌘C для копирования", "Натисніть ⌘C для копіювання")
        default: return tr("Paste anywhere with ⌘V", "Вставьте куда угодно — ⌘V", "Вставте будь-де — ⌘V")
        }
    }
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || !active)) { context in
            let t = reduceMotion ? 4.2 : max(0, context.date.timeIntervalSince(start)).truncatingRemainder(dividingBy: 8)
            let phase = t < 1.4 ? 0 : t < 3.4 ? 1 : t < 5.4 ? 2 : 3
            let linear = min(max((t - 1.4) / 1.8, 0), 1)
            let progress = linear * linear * (3 - 2 * linear)
            let copied = phase == 3 || (phase == 2 && (autoCopy || t >= 4.2))
            VStack(spacing: 10) {
                HStack(spacing: 7) {
                    Text("\(phase + 1)").font(.system(size: 9, weight: .semibold)).monospacedDigit()
                        .frame(width: 17, height: 17).background(.primary.opacity(0.06), in: Circle())
                    Text(instruction(for: phase)).font(.system(size: 11, weight: .medium))
                        .lineLimit(1).id(phase).transition(.opacity)
                }.foregroundStyle(.secondary).frame(maxWidth: .infinity).frame(height: 22)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: phase)
                ZStack(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(tr("Any text.", "Любой текст.", "Будь-який текст.")).font(.system(size: 17, weight: .medium)).tracking(-0.6)
                        Text(phase == 3
                             ? tr("Pasted. Just like that.", "Вставлено. Всё просто.", "Вставлено. Усе просто.")
                             : tr("Just grab it.", "Просто выделите.", "Просто виділіть."))
                            .font(.system(size: 12)).tracking(-0.3).foregroundStyle(.secondary)
                            .contentTransition(.opacity)
                    }.padding(.horizontal, 22).frame(width: 288, height: 64, alignment: .leading)
                    RoundedRectangle(cornerRadius: 9).fill(Color.accentColor.opacity(0.13))
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.accentColor.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                        .frame(width: max(1, 254 * progress), height: 46).offset(x: 12, y: 9)
                        .opacity(phase == 1 || phase == 2 ? 1 : 0)
                    Image(systemName: copied ? "checkmark.circle.fill" : "cursorarrow")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(copied ? Color.green : Color.primary)
                        .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                        .offset(x: copied ? 260 : 18 + 238 * progress, y: copied ? 25 : 44)
                }.frame(width: 288, height: 64)
                    .background(.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.045)))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: phase)
                if reduceMotion {
                    Text(autoCopy
                         ? tr("Hold ⌥ → select → auto-copy → paste ⌘V", "Зажмите ⌥ → выделите → скопировано → ⌘V", "Затисніть ⌥ → виділіть → скопійовано → ⌘V")
                         : tr("Hold ⌥ → select → copy ⌘C → paste ⌘V", "Зажмите ⌥ → выделите → ⌘C → ⌘V", "Затисніть ⌥ → виділіть → ⌘C → ⌘V"))
                        .font(.system(size: 9)).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.accessibilityElement(children: .ignore)
            .accessibilityLabel(autoCopy
                ? tr("Hold Option, select an area. Text is copied automatically. Paste with Command V.", "Зажмите Option, выделите область. Текст скопируется автоматически. Вставьте через Command V.", "Затисніть Option, виділіть ділянку. Текст скопіюється автоматично. Вставте через Command V.")
                : tr("Hold Option, select an area, copy with Command C, paste with Command V.", "Зажмите Option, выделите область, скопируйте через Command C и вставьте через Command V.", "Затисніть Option, виділіть ділянку, скопіюйте через Command C і вставте через Command V."))
    }
}
