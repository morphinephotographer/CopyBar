import AppKit
import Combine

extension Notification.Name {
    static let grabHistoryCopied = Notification.Name("grabHistoryCopied")
}

struct CopiedText: Codable, Identifiable {
    var id = UUID()
    let text: String
    let date: Date
}

@MainActor
final class CopyHistory: ObservableObject {
    static let shared = CopyHistory()
    @Published private(set) var entries: [CopiedText]
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        entries = (defaults.data(forKey: "copiedTextHistory").flatMap { try? JSONDecoder().decode([CopiedText].self, from: $0) } ?? []).prefix(50).map { $0 }
    }
    func add(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let stored = String(text.prefix(20000))
        entries.removeAll { $0.text == stored }
        entries.insert(CopiedText(text: stored, date: Date()), at: 0)
        entries = Array(entries.prefix(50))
        save()
    }
    func remove(_ id: UUID) { entries.removeAll { $0.id == id }; save() }
    func clear() { entries.removeAll(); save() }
    private func save() { if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: "copiedTextHistory") } }
    func copy(_ entry: CopiedText) {
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(entry.text, forType: .string) {
            NotificationCenter.default.post(name: .grabHistoryCopied, object: nil)
        }
    }
}
