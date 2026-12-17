import Foundation

enum SmartPreferences {
    static let defaults: [String: Any] = [
        "smartEnabled": true, "smartFloating": true, "smartDuration": 6.0, "smartMedia": true,
        "smartAudio": true, "smartCompression": true, "smartTranscription": true, "smartSpeechCompletion": true, "smartDrop": true,
        "smartHardware": true, "smartVideoFormat": "mp4", "smartAudioFormat": "m4a",
        "smartPreset": "balanced", "smartModel": "small", "smartLanguage": "auto", "smartParallel": 2,
        "smartCleanup": true, "smartUpdates": false,
        "smartExcluded": "com.agilebits.onepassword7\ncom.1password.1password\ncom.bitwarden.desktop\ncom.apple.Passwords\norg.keepassxc.keepassxc"
    ]
    static func register() { UserDefaults.standard.register(defaults: defaults) }
    static var enabled: Bool { UserDefaults.standard.object(forKey: "smartEnabled") as? Bool ?? true }
    static var mediaDownloads: Bool { UserDefaults.standard.object(forKey: "smartMedia") as? Bool ?? true }
    static var audioExtraction: Bool { UserDefaults.standard.object(forKey: "smartAudio") as? Bool ?? true }
    static var transcription: Bool { UserDefaults.standard.object(forKey: "smartTranscription") as? Bool ?? true }
    static var compression: Bool { UserDefaults.standard.object(forKey: "smartCompression") as? Bool ?? true }
    static var excludedApps: Set<String> {
        Set((UserDefaults.standard.string(forKey: "smartExcluded") ?? defaults["smartExcluded"] as! String).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) })
    }
}
enum MediaPreset: String, CaseIterable, Codable, Sendable { case original, high, balanced, small, target, instagram, telegram, custom
    var title: String {
        switch self {
        case .original: return S.original; case .high: return tr("High quality", "Высокое качество", "Висока якість")
        case .balanced: return tr("Balanced", "Баланс", "Баланс"); case .small: return tr("Small file", "Небольшой файл", "Невеликий файл")
        case .target: return tr("Target size", "Заданный размер", "Заданий розмір"); case .instagram: return "Instagram"; case .telegram: return "Telegram"
        case .custom: return tr("Custom", "Свой", "Власний")
        }
    }
}
struct ActionOptions: Codable, Equatable, Sendable {
    var format = ""
    var preset = MediaPreset.balanced
    var width = 1440
    var quality = 85
    var targetMB = 25
    var bitrate = 192
    var fps = 0
    var sampleRate = 48000
    var channels = 2
    var codec = "h264"
    var preserveMetadata = true
    var convertSRGB = false
    var hardware = true
    var language = "auto"
    var model = "small"
    var playlist = false
    // Optional fields preserve decoding of tasks saved before playlist ranges.
    var playlistStart:Int? = nil
    var playlistEnd:Int? = nil
    var firstPlaylistItem:Int { playlistStart ?? 1 }
    var lastPlaylistItem:Int { playlistEnd ?? 100 }
    var subtitleLanguage = "en"
    var maxHeight = 1080
    var audioTrack = ""
    var formatID = ""
    var frameInterval = 10.0
    var customSteps: [SmartAction] = []
    func validated() throws -> Self {
        guard (0...16384).contains(width),(1...100).contains(quality),(1...100000).contains(targetMB),
              (!playlist || ((1...100).contains(firstPlaylistItem) && (1...100).contains(lastPlaylistItem) && firstPlaylistItem<=lastPlaylistItem)),
              (32...512).contains(bitrate),(0...120).contains(fps),(8000...192000).contains(sampleRate),(1...8).contains(channels),
              frameInterval.isFinite,(1...86400).contains(frameInterval),customSteps.count<=10,
              ["auto","en","ru","uk"].contains(language),format.range(of:"^[a-zA-Z0-9]*$",options:.regularExpression) != nil,
              formatID.isEmpty || formatID.range(of:"^[a-zA-Z0-9._+-]+$",options:.regularExpression) != nil,
              audioTrack.isEmpty || audioTrack.range(of:"^[a-zA-Z0-9-]+$",options:.regularExpression) != nil,
              subtitleLanguage.range(of:"^[a-zA-Z0-9,-]+$",options:.regularExpression) != nil else { throw ToolkitError(.invalid) }
        return self
    }
    static func suggested(for action:SmartAction,content:DetectedContent,defaults:UserDefaults = .standard) -> Self {
        var value=Self()
        value.preset=MediaPreset(rawValue:defaults.string(forKey:"smartPreset") ?? "balanced") ?? .balanced
        value.language=defaults.string(forKey:"smartLanguage") ?? "auto"
        value.model=defaults.string(forKey:"smartModel") ?? "small"
        value.hardware=defaults.object(forKey:"smartHardware") as? Bool ?? true
        let kind=content.processingKind
        let imageFormats=["jpg","jpeg","png","heic","tif","tiff"]
        let videoFormats=["mp4","mov","mkv","webm","avi"]
        let audioFormats=["m4a","mp3","wav","aiff","flac","ogg","opus"]
        let videoDefault=defaults.string(forKey:"smartVideoFormat") ?? "mp4"
        let audioDefault=defaults.string(forKey:"smartAudioFormat") ?? "m4a"
        if action == .instagram {
            value.width=1440;value.quality=99;value.convertSRGB=true;value.preserveMetadata=false
        } else if action == .convert {
            let supported=kind == .image ? imageFormats:kind == .audio ? audioFormats:videoFormats
            let fallback=kind == .image ? "jpg":kind == .audio ? audioDefault:videoDefault
            let last=defaults.string(forKey:"smartLastFormat."+kind.rawValue) ?? fallback
            let normalized=last == "jpeg" ? "jpg":last == "tif" ? "tiff":last
            value.format=supported.contains(normalized) ? normalized:(supported.contains(fallback) ? fallback:supported[0])
            if kind == .image { value.width=0 }
        } else if [.video,.smallVideo].contains(action) {
            value.format=["mp4","mkv"].contains(videoDefault) ? videoDefault:"mp4"
        } else if [.audio,.extractAudio].contains(action) {
            value.format=audioFormats.contains(audioDefault) ? audioDefault:"m4a"
        } else if [.compress,.resize].contains(action),kind == .image {
            value.format=content.references.allSatisfy { imageFormats.contains($0.url.pathExtension.lowercased()) } ? "":"png"
            if action == .compress { value.width=0 }
        } else if action == .createArchive { value.format="zip" }
        return value
    }
    static var current: Self {
        var value = Self()
        let d = UserDefaults.standard
        value.preset = MediaPreset(rawValue: d.string(forKey: "smartPreset") ?? "balanced") ?? .balanced
        value.language = d.string(forKey: "smartLanguage") ?? "auto"
        value.model = d.string(forKey: "smartModel") ?? "small"
        value.hardware = d.object(forKey: "smartHardware") as? Bool ?? true
        return value
    }
}
