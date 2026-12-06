import Foundation

@main
struct HistoryValidation {
    @MainActor static func main() {
        let name = "com.morphine.grab.history-validation.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let history = CopyHistory(defaults: defaults)
        history.add("   \n")
        precondition(history.entries.isEmpty)
        for index in 0..<55 { history.add("Text \(index)") }
        precondition(history.entries.count == 50 && history.entries.first?.text == "Text 54")
        history.add("Text 20")
        precondition(history.entries.count == 50 && history.entries.first?.text == "Text 20")
        let restored = CopyHistory(defaults: defaults)
        precondition(restored.entries.map(\.text) == history.entries.map(\.text))
        restored.remove(restored.entries[0].id)
        precondition(restored.entries.count == 49)
        restored.add(String(repeating: "a", count: 25000))
        precondition(restored.entries[0].text.count == 20000)
        restored.clear()
        precondition(CopyHistory(defaults: defaults).entries.isEmpty)
        print("PASS: history empty input, ordering, limit, duplicate, persistence, delete, size limit, clear")
    }
}
