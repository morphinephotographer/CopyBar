import AppKit
import UniformTypeIdentifiers
import CryptoKit

// Persist references, never the bytes of a user's media in clipboard history.
struct ContentReference: Codable, Hashable, Sendable {
    var url: URL
    var bookmark: Data?
    init(_ url: URL) {
        self.url = url
        bookmark = url.isFileURL ? try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) : nil
    }
    func resolve() -> URL {
        guard let bookmark else { return url }
        var stale = false
        return (try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)) ?? url
    }
}
enum ContentKind: String, Codable, Hashable, Sendable { case text, website, mediaURL, directURL, video, audio, image, pdf, archive, folder }
struct DetectedContent: Codable, Sendable {
    var text: String
    var references: [ContentReference]
    var kinds: [ContentKind]
    var primary: ContentKind { kinds.first ?? .text }
    var processingKinds: [ContentKind] {
        zip(references,kinds).map { reference,kind in
            if kind == .directURL {
                let type=ContentDetector.fileKind(reference.url.pathExtension)
                if [.image,.audio,.video].contains(type) { return type }
            }
            return kind
        }
    }
    var processingKind: ContentKind { processingKinds.first ?? primary }
    var title: String { references.count > 1 ? "\(references.count) " + S.files : references.first.map { $0.url.isFileURL ? $0.url.lastPathComponent : ($0.url.host ?? $0.url.absoluteString) } ?? String(text.prefix(100)) }
    var signature: String {
        SHA256.hash(data: Data((references.isEmpty ? text : references.map { $0.url.absoluteString }.joined(separator: "\n")).utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
enum ContentDetector {
    static let mediaDomains = ["youtube.com", "youtu.be", "vimeo.com", "instagram.com", "tiktok.com", "facebook.com", "fb.watch", "x.com", "twitter.com", "soundcloud.com", "twitch.tv", "dailymotion.com", "reddit.com", "rutube.ru", "bandcamp.com", "bilibili.com", "vk.com", "pinterest.com", "ted.com", "archive.org", "loom.com", "streamable.com", "mixcloud.com"]
    static func validURL(_ text: String) -> URL? {
        guard text.count <= 8192, let url = URL(string: text), ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil, url.user == nil, url.password == nil else { return nil }
        return url
    }
    static func detect(text: String = "", urls: [URL] = []) -> DetectedContent {
        var resolved = urls
        if resolved.isEmpty {
            let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if !lines.isEmpty, lines.count <= 100, lines.allSatisfy({ validURL($0) != nil }) { resolved = lines.compactMap(validURL) }
        }
        resolved = resolved.filter { $0.isFileURL || validURL($0.absoluteString) != nil }
        resolved = Array(NSOrderedSet(array: resolved).array as? [URL] ?? resolved).prefix(100).map { $0 }
        return DetectedContent(text: text, references: resolved.map(ContentReference.init), kinds: resolved.map(kind))
    }
    static func kind(_ url: URL) -> ContentKind {
        if !url.isFileURL {
            if mediaDomains.contains(where: { url.host?.lowercased() == $0 || url.host?.lowercased().hasSuffix("." + $0) == true }) { return .mediaURL }
            return fileKind(url.pathExtension) == .text ? .website : .directURL
        }
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { return .folder }
        return fileKind(url.pathExtension)
    }
    static func fileKind(_ ext: String) -> ContentKind {
        let ext = ext.lowercased()
        if ["mkv", "avi", "webm", "m4v", "mp4", "mov", "mpeg", "mts"].contains(ext) { return .video }
        if ["mp3", "aac", "m4a", "wav", "aiff", "aif", "flac", "ogg", "opus"].contains(ext) { return .audio }
        if ["zip", "tar", "gz", "tgz", "bz2", "xz", "aar"].contains(ext) { return .archive }
        if ext == "pdf" { return .pdf }
        if ["jpg","jpeg","png","heic","heif","tif","tiff","webp","avif","bmp","gif"].contains(ext) { return .image }
        if let type = UTType(filenameExtension: ext), type.conforms(to: .image) { return .image }
        return .text
    }
}
enum SmartAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case download, video, audio, transcribe, smallVideo, lecture, podcast, subtitles, open, copyLink
    case compress, convert, extractAudio, frames, info, resize, instagram, extractText, extractImages, createArchive, extract
    var id: String { rawValue }
    var title: String { S.action(self) }
    var symbol: String {
        switch self {
        case .video: return "video"; case .audio, .extractAudio: return "waveform"
        case .transcribe, .lecture: return "text.bubble"; case .podcast: return "mic"
        case .compress, .smallVideo: return "arrow.down.right.and.arrow.up.left"
        case .convert: return "arrow.triangle.2.circlepath"; case .resize: return "arrow.up.left.and.arrow.down.right"
        case .instagram: return "camera"; case .frames, .extractImages: return "photo.on.rectangle"
        case .info: return "info.circle"; case .open: return "arrow.up.right"; case .copyLink: return "link"
        case .extractText, .subtitles: return "text.alignleft"; case .createArchive, .extract: return "archivebox"
        default: return "arrow.down.circle"
        }
    }
    var immediate: Bool { self == .open || self == .copyLink }
    var hasOptions: Bool { ![.open,.copyLink,.download,.info,.extract,.extractText,.extractImages].contains(self) }
    var isDownload: Bool { [.download, .video, .audio, .smallVideo, .lecture, .podcast, .subtitles].contains(self) }
}
enum ActionResolver {
    static func actions(for kind: ContentKind) -> [SmartAction] {
        switch kind {
        case .mediaURL: return [.video, .audio, .transcribe, .smallVideo, .lecture, .podcast, .subtitles, .open]
        case .website: return [.open, .copyLink, .video, .audio, .transcribe]
        case .directURL: return [.download, .open, .copyLink]
        case .video: return [.compress, .convert, .extractAudio, .transcribe, .frames, .info]
        case .audio: return [.transcribe, .convert, .compress, .info]
        case .image: return [.compress, .resize, .convert, .instagram, .info]
        case .pdf: return [.compress, .extractText, .info]
        case .archive: return [.extract, .createArchive, .info]
        case .folder: return [.createArchive, .info]
        case .text: return []
        }
    }
    static func actions(for content: DetectedContent) -> [SmartAction] {
        guard SmartPreferences.enabled,!content.references.isEmpty,content.references.count==content.kinds.count,
              content.references.allSatisfy({$0.url.isFileURL || ContentDetector.validURL($0.url.absoluteString) != nil}) else { return [] }
        let choices = zip(content.references,content.kinds).map { reference,kind -> [SmartAction] in
            if kind == .directURL {
                let media=ContentDetector.fileKind(reference.url.pathExtension)
                if [.image,.audio,.video].contains(media) { return [.download]+actions(for:media)+[.open,.copyLink] }
            }
            return actions(for:kind)
        }
        let heterogeneous=Set(content.processingKinds).count>1
        let remote=content.references.contains { !$0.url.isFileURL }
        var available = (choices.first ?? []).filter { a in
            choices.allSatisfy { $0.contains(a) } &&
            (!heterogeneous || [.info,.open,.copyLink,.download,.transcribe,.createArchive].contains(a)) &&
            (!remote || SmartPreferences.mediaDownloads || [.download,.open,.copyLink].contains(a)) &&
            (![SmartAction.transcribe, .lecture, .podcast].contains(a) || SmartPreferences.transcription) &&
            (a != .extract || content.references.allSatisfy { ["zip","tar","gz","tgz"].contains($0.url.pathExtension.lowercased()) }) &&
            (a != .extractAudio || SmartPreferences.audioExtraction) &&
            (![SmartAction.compress, .smallVideo, .instagram].contains(a) || SmartPreferences.compression)
        }
        if content.references.allSatisfy({$0.url.isFileURL}),!available.contains(.createArchive) {
            available.append(.createArchive)
        }
        return available
    }

}

@MainActor
final class ClipboardMonitor {
    static let shared = ClipboardMonitor()
    private var timer: Timer?
    private var change = NSPasteboard.general.changeCount
    var onContent: ((DetectedContent) -> Void)?
    static let privateTypes = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword", "com.typeit4me.clipping"]
    static func isPrivate(types: [String], source: String?) -> Bool {
        if types.contains(where: { privateTypes.contains($0) }) { return true }
        let excluded = SmartPreferences.excludedApps
        return source.map { excluded.contains($0) } ?? false
    }
    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in Task { @MainActor in self?.poll() } }
        timer.tolerance = 0.035
        RunLoop.main.add(timer, forMode: .common); self.timer = timer
    }
    func stop() { timer?.invalidate(); timer = nil }
    func suppressCurrentWrite() { change = NSPasteboard.general.changeCount }
    func ingest(_ content: DetectedContent, suggest: Bool = true) {
        guard !content.references.isEmpty || !content.text.isEmpty else { return }
        CopyHistory.shared.add(content)
        if suggest && !ActionResolver.actions(for: content).isEmpty { onContent?(content) }
    }
    private func poll() {
        let board = NSPasteboard.general
        guard board.changeCount != change else { return }
        change = board.changeCount
        guard SmartPreferences.enabled else { return }
        guard !Self.isPrivate(types: (board.types ?? []).map(\.rawValue), source: NSWorkspace.shared.frontmostApplication?.bundleIdentifier) else { return }
        var urls = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if urls.isEmpty,board.types?.contains(.URL)==true {
            urls = ((board.readObjects(forClasses:[NSURL.self],options:[:]) as? [URL]) ?? []).filter { !$0.isFileURL && ContentDetector.validURL($0.absoluteString) != nil }
        }
        if urls.isEmpty,board.string(forType:.string)==nil,let type=board.availableType(from:[.png,.tiff]),let data=board.data(forType:type),data.count<=32*1024*1024 {
            let stamp=change
            Task {
                do {
                    let url=try await Task.detached(priority:.utility) {
                        let root=try StorageManager.directory(StorageManager.support.appendingPathComponent("ClipboardAssets"))
                        let files=try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)
                        guard files.reduce(Int64(0),{$0+StorageManager.size($1)})+Int64(data.count)<=256*1024*1024 else { throw ToolkitError.tooLarge }
                        let url=root.appendingPathComponent(UUID().uuidString).appendingPathExtension(type == .png ? "png":"tiff")
                        try data.write(to:url,options:.atomic);return url
                    }.value
                    guard self.change==stamp,NSPasteboard.general.changeCount==stamp else { try? FileManager.default.removeItem(at:url);return };self.ingest(ToolkitContent([url]))
                } catch { /* A clipboard read must not interrupt the active app. */ }
            };return
        }
        let content = ContentDetector.detect(text: String((board.string(forType: .string) ?? "").prefix(20000)), urls: urls)
        guard !content.text.isEmpty || !content.references.isEmpty else { return }
        ingest(content)
    }
}
