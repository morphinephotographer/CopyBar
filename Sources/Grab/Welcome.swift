import AppKit
import SwiftUI
import ApplicationServices

@MainActor
final class WelcomeWindow: NSWindow, NSWindowDelegate {
    var destination: (() -> NSRect?)?
    var onFinished: (() -> Void)?
    private var finishing = false
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 420, height: 460), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        title = "CopyBar"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        delegate = self
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { standardWindowButton(button)?.isHidden = true }
        contentView = NSHostingView(rootView: PermissionsWelcomeView(finish: { [weak self] in self?.finish() }))
        center()
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { finish(); return false }
    private func finish() {
        guard !finishing else { return }
        finishing = true
        UserDefaults.standard.set(CGPreflightScreenCaptureAccess() && AXIsProcessTrusted(), forKey: "permissionsOnboardingCompleted")
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            orderOut(nil); onFinished?(); return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor in
                self?.orderOut(nil)
                self?.onFinished?()
            }
        }
    }
}

private struct PermissionGlass: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: 22))
        } else {
            content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
        }
    }
}

private final class WelcomePresentation: ObservableObject {
    @Published var appeared = false
}

private struct PermissionsWelcomeView: View {
    var finish: () -> Void
    @StateObject private var permissions = WindowState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("appTheme") private var theme = "system"
    @AppStorage("appLanguage") private var language = "system"
    @StateObject private var presentation = WelcomePresentation()
    private var complete: Bool { permissions.screen && permissions.accessibility }

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: complete ? "checkmark.shield" : "text.viewfinder")
                .font(.system(size: 34, weight: .light)).symbolRenderingMode(.hierarchical)
                .foregroundStyle(complete ? Color.green : Color.primary)
                .contentTransition(.symbolEffect(.replace))
                .frame(height: 44).padding(.top, 14)
            VStack(spacing: 8) {
                Text(tr("A little setup. Then CopyBar", "Пара доступов — и готово.", "Пара дозволів — і готово."))
                    .font(.system(size: 22, weight: .semibold)).tracking(-0.5)
                Text(tr("Allow CopyBar to read screen text and recognize ⌥ + drag.", "Разрешите CopyBar читать текст с экрана и распознавать выделение с ⌥.", "Дозвольте CopyBar читати текст з екрана та розпізнавати виділення з ⌥."))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 10) {
                permissionCard(screen: true, granted: permissions.screen)
                permissionCard(screen: false, granted: permissions.accessibility)
            }
            Text(tr("Recognition stays on your Mac. No screenshot files.", "Распознавание — на вашем Mac. Без файлов скриншотов.", "Розпізнавання — на вашому Mac. Без файлів знімків."))
                .font(.system(size: 10)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Spacer(minLength: 0)
            Button(action: finish) {
                Text(complete ? tr("Start using CopyBar", "Начать пользоваться", "Почати користуватися") : tr("Set up later", "Настроить позже", "Налаштувати пізніше"))
                    .frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
        }.padding(24).frame(width: 420, height: 460)
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .ignoresSafeArea()
            .opacity(presentation.appeared ? 1 : 0).offset(y: presentation.appeared || reduceMotion ? 0 : 10)
            .animation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.85), value: presentation.appeared)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: complete)
            .preferredColorScheme(theme == "dark" ? .dark : theme == "light" ? .light : nil)
            .environment(\.locale, Locale(identifier: language == "system" ? Locale.current.identifier : language))
            .onAppear { permissions.refresh(); presentation.appeared = true }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in permissions.refresh() }
            .task {
                // Keep the permission indicators current while System Settings is open.
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    permissions.refresh()
                }
            }
    }

    private func permissionCard(screen: Bool, granted: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: screen ? "display" : "cursorarrow.motionlines")
                .font(.system(size: 21, weight: .light)).frame(width: 28)
            VStack(alignment: .leading, spacing: 5) {
                Text(screen ? tr("Screen access", "Доступ к экрану", "Доступ до екрана") : tr("Accessibility", "Универсальный доступ", "Доступність"))
                    .font(.system(size: 12, weight: .medium))
                Text(screen ? tr("Read text in the selected area", "Чтобы прочитать выделенный текст", "Щоб прочитати виділений текст") : tr("Detect Option + mouse selection", "Для жеста ⌥ + выделение мышью", "Для жесту ⌥ + виділення мишею"))
                    .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if granted {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    .accessibilityLabel(tr("Granted", "Разрешено", "Дозволено"))
            } else {
                Button(tr("Allow", "Разрешить", "Дозволити")) { permissions.permission(screen) }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
            }
        }.padding(16).frame(maxWidth: .infinity, minHeight: 80).modifier(PermissionGlass())
    }
}
