import Foundation

enum MediaFailure:LocalizedError,Sendable {
    case access,unavailable,format,network,subtitles
    var errorDescription:String? {
        switch self {
        case .access:return tr("The site restricted access or requires sign-in. Try another publicly available source.","Сайт ограничил доступ или требует входа. Попробуйте другой общедоступный источник.","Сайт обмежив доступ або вимагає входу. Спробуйте інше загальнодоступне джерело.")
        case .unavailable:return tr("This media is unavailable or this URL is unsupported.","Материал недоступен или эта ссылка не поддерживается.","Матеріал недоступний або це посилання не підтримується.")
        case .format:return tr("The selected format or resolution is unavailable. Load the source formats and choose another option.","Выбранный формат или разрешение недоступны. Загрузите список форматов и выберите другой вариант.","Вибраний формат або роздільність недоступні. Завантажте список форматів і виберіть інший варіант.")
        case .network:return tr("The media server could not be reached. Check your connection and retry.","Не удалось связаться с сервером медиа. Проверьте соединение и повторите попытку.","Не вдалося зв’язатися із сервером медіа. Перевірте з’єднання та повторіть спробу.")
        case .subtitles:return tr("No subtitles were found for the selected language. Load the available languages and choose another one.","Для выбранного языка субтитры не найдены. Загрузите список доступных языков и выберите другой.","Для вибраної мови субтитри не знайдені. Завантажте список доступних мов і виберіть іншу.")
        }
    }
}
final class MediaDiagnostics:@unchecked Sendable {
    private let lock=NSLock()
    private var stored:MediaFailure?
    func record(_ line:String) {
        guard line.hasPrefix("ERROR:") else { return }
        let text=line.lowercased(),failure:MediaFailure?
        if ["sign in","sign-in","not a bot","private video","age-restricted","http error 403"].contains(where:text.contains) { failure = .access }
        else if ["requested format","no video formats"].contains(where:text.contains) { failure = .format }
        else if ["unsupported url","video unavailable","video is unavailable","has been removed","not available","http error 404"].contains(where:text.contains) { failure = .unavailable }
        else if ["unable to download","timed out","network is unreachable","name resolution"].contains(where:text.contains) { failure = .network }
        else { failure=nil }
        lock.lock();defer { lock.unlock() };if let failure { stored=failure }
    }
    var issue:MediaFailure? { lock.lock();defer { lock.unlock() };return stored }
}

struct MediaMetadata: Decodable, Sendable {
    struct Format: Decodable, Identifiable, Sendable {
        var format_id: String; var ext: String?; var height: Int?; var format_note: String?; var acodec: String?; var vcodec: String?; var language: String?
        var id: String { format_id }
        var title: String { [height.map { "\($0)p" }, ext, language, format_note].compactMap { $0 }.joined(separator: " · ") }
    }
    var title: String?
    var duration: Double?
    var thumbnail: URL?
    var formats: [Format]?
    var subtitles: [String: [Subtitle]]?
    var automatic_captions:[String:[Subtitle]]?
    var subtitleLanguages:[String] { Array(Set((subtitles ?? [:]).keys).union((automatic_captions ?? [:]).keys)).sorted() }
    struct Subtitle: Decodable, Sendable { var ext: String? }
}
enum MediaDownloadEngine {
    static func downloadFolder(job: UUID?, playlist: Bool) -> String {
        guard let job else { return "Attempt-" + UUID().uuidString }
        return (playlist ? "Playlist-" : "Single-") + job.uuidString
    }

    static func playlistArguments(_ options:ActionOptions) throws -> [String] {
        _ = try options.validated()
        return options.playlist ? ["--yes-playlist","--playlist-start","\(options.firstPlaylistItem)","--playlist-end","\(options.lastPlaylistItem)"]:["--no-playlist"]
    }
    static func ensure(_ dependency:EngineDependency) async throws -> URL {
        if let executable=try? await DependencyManager.shared.executable(dependency) { return executable }
        return try await DependencyManager.shared.install(dependency)
    }
    static func selectionArguments(action:SmartAction,options:ActionOptions) throws -> [String] {
        _ = try options.validated()
        switch action {
        case .subtitles:return ["--skip-download","--write-subs","--write-auto-subs","--sub-langs",options.subtitleLanguage,"--sub-format","srt/vtt/best"]
        case .audio,.podcast:
            let format=action == .podcast ? "mp3":(options.format.isEmpty ? "m4a":options.format)
            guard ["m4a","mp3","wav","aac","flac","opus","ogg"].contains(format) else { throw ToolkitError.invalid }
            return ["--format","bestaudio/best","--extract-audio","--audio-format",format == "ogg" ? "vorbis":format,"--audio-quality","\(options.bitrate)K","--postprocessor-args","ExtractAudio+ffmpeg_o:-ar \(options.sampleRate) -ac \(options.channels) -map_metadata \(options.preserveMetadata ? "0":"-1")"]
        case .transcribe,.lecture:return ["--format","bestaudio/best"]
        case .video,.smallVideo:
            let height=max(144,min(4320,options.maxHeight))
            let formatID=options.playlist ? "":options.formatID
            let selection=formatID.isEmpty ? "bestvideo[height<=?\(height)]+bestaudio/best[height<=?\(height)]":"\(formatID)[acodec=none]+bestaudio/\(formatID)"
            var args=["--format",selection,"--merge-output-format",options.format == "mkv" ? "mkv":"mp4"]
            if !options.audioTrack.isEmpty { args += ["--format-sort","lang:"+options.audioTrack] }
            return args
        default:throw ToolkitError.invalid
        }
    }
    static func resultFiles(in directory:URL,subtitles:Bool) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey]).filter { file in
            let values=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            guard values.isRegularFile==true,values.isSymbolicLink != true,StorageManager.size(file)>0 else { return false }
            if subtitles { return ["srt","vtt","ass","ssa","ttml","srv1","srv2","srv3","json3","lrc"].contains(file.pathExtension.lowercased()) }
            return [.video,.audio].contains(ContentDetector.kind(file))
        }.sorted { $0.lastPathComponent<$1.lastPathComponent }
    }

    static func completedPlaylistFiles(manifest:URL, directory:URL) throws -> [URL] {
        guard FileManager.default.fileExists(atPath:manifest.path) else { return [] }
        let eligible=Set(try resultFiles(in:directory,subtitles:false).map { $0.standardizedFileURL.path })
        let lines=try String(contentsOf:manifest,encoding:.utf8).split(whereSeparator: \.isNewline)
        var paths=Set<String>()
        for line in lines {
            let path=try JSONDecoder().decode(String.self,from:Data(line.utf8))
            guard eligible.contains(path) else { throw ToolkitError.verification }
            paths.insert(path)
        }
        return paths.sorted().map { URL(fileURLWithPath:$0) }
    }

    static func baseArguments(source:URL) async throws -> [String] {
        var args = ["--ignore-config", "--no-cache-dir", "--no-warnings","--socket-timeout","30","--retries","3","--fragment-retries","3"]
        if let directory = try? await DependencyManager.shared.mediaToolsDirectory() { args += ["--ffmpeg-location", directory.path] }
        let host=source.host?.lowercased() ?? ""
        if host=="youtu.be" || host=="youtube.com" || host.hasSuffix(".youtube.com") { _ = try await ensure(.deno) }
        if let runtime = try? await DependencyManager.shared.executable(.deno) { args += ["--js-runtimes", "deno:" + runtime.path] }
        return args
    }
    static func metadata(_ url: URL) async throws -> MediaMetadata {
        guard ContentDetector.validURL(url.absoluteString) != nil else { throw ToolkitError(.invalid) }
        let executable = try await ensure(.ytdlp)
        let args = try await baseArguments(source:url) + ["--skip-download", "--no-playlist", "--dump-single-json", "--", url.absoluteString]
        let diagnostics=MediaDiagnostics(),output:ProcessOutput
        do { output=try await ProcessRunner.run(executable,args,maxOutput:16*1024*1024) { diagnostics.record($0) } }
        catch is CancellationError { throw CancellationError() }
        catch { throw diagnostics.issue ?? error }
        return try JSONDecoder().decode(MediaMetadata.self, from: output.data)
    }
    static func download(_ url: URL, action: SmartAction, options: ActionOptions, into directory: URL, resumeJob:UUID?=nil,
                         progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        guard ContentDetector.validURL(url.absoluteString) != nil else { throw ToolkitError(.invalid) }
        _ = try options.validated()
        let executable = try await ensure(.ytdlp)
        let selection=try selectionArguments(action:action,options:options)
        if action != .subtitles {
            _ = try await ensure(.ffmpeg);_ = try await ensure(.ffprobe)
        }
        let resumeID = action != .subtitles ? resumeJob : nil
        let folder = downloadFolder(job: resumeID, playlist: options.playlist)
        let directory=directory.appendingPathComponent(folder).standardizedFileURL
        let manifest=directory.appendingPathComponent("completed-"+UUID().uuidString+".jsonl")
        defer { if resumeID != nil { try? FileManager.default.removeItem(at:manifest) } }

        _ = try StorageManager.directory(directory); try StorageManager.checkSpace(at: directory)
        var args = try await baseArguments(source:url) + ["--newline", "--no-mtime", "--no-overwrites", "--restrict-filenames", "--paths", directory.path,
            "--output", options.playlist ? "%(playlist_index)03d - %(title).110B [%(id)s].%(ext)s":"%(title).120B [%(id)s].%(ext)s", "--progress-template", "download:CBPROGRESS:%(progress._percent_str)s", "--max-filesize", String(NativeDownloadEngine.maximumBytes)]
        args += try playlistArguments(options)
        if resumeID != nil {
            args += ["--continue","--no-simulate","--print-to-file","after_move:%(filepath)j",manifest.path]
        }
        args += selection
        args += ["--", url.absoluteString]
        let diagnostics=MediaDiagnostics()
        do { _ = try await ProcessRunner.run(executable, args, directory: directory,captureOutput:false) { line in
            diagnostics.record(line)
            guard line.hasPrefix("CBPROGRESS:") else { return }
            if let percent = Double(line.dropFirst(11).replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)) { progress(min(0.99, max(0, percent / 100))) }
        } }
        catch is CancellationError { throw CancellationError() }
        catch { throw diagnostics.issue ?? error }
        let urls=try resumeID == nil ? resultFiles(in:directory,subtitles:action == .subtitles) : completedPlaylistFiles(manifest:manifest,directory:directory)
        guard !urls.isEmpty else { if action == .subtitles { throw MediaFailure.subtitles };throw ToolkitError(.unavailable) }
        if [.video,.smallVideo].contains(action),options.playlist || options.formatID.isEmpty {
            let probe=try await DependencyManager.shared.executable(.ffprobe)
            struct Probe:Decodable { struct Stream:Decodable { var height:Int? };var streams:[Stream] }
            for file in urls {
                let result=try await ProcessRunner.run(probe,["-v","error","-select_streams","v","-show_entries","stream=height","-of","json",file.path])
                let streams=try JSONDecoder().decode(Probe.self,from:result.data).streams
                guard !streams.isEmpty,streams.allSatisfy({($0.height ?? Int.max)<=max(144,min(4320,options.maxHeight))}) else { throw ToolkitError.unavailable }
            }
        }
        return urls.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
