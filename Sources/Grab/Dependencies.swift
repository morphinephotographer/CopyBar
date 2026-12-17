import Foundation
import Combine

// Only these publishers can supply automatic executable updates.
enum EngineDependency: String, CaseIterable, Identifiable, Codable, Sendable {
    case ytdlp = "yt-dlp", ffmpeg, ffprobe, whisper = "whisper-cli", deno
    var id: String { rawValue }
    var repository: String? {
        switch self { case .ytdlp: return "yt-dlp/yt-dlp"; case .deno: return "denoland/deno"; case .whisper: return nil; default: return nil }
    }
}
actor DependencyManager {
    static let shared = DependencyManager()
    static var engineDirectory: URL { StorageManager.support.appendingPathComponent("Engines", isDirectory: true) }
    static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }
    private var installations: [EngineDependency: Task<URL, Error>] = [:]
    func executable(_ dependency: EngineDependency) throws -> URL {
        let directory = Self.engineDirectory.appendingPathComponent(dependency.rawValue, isDirectory: true)
        let bundled=Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/" + dependency.rawValue)
        let candidates = dependency == .whisper ? [bundled] : [directory.appendingPathComponent(dependency.rawValue),bundled]
        guard let result = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else { throw ToolkitError(.missingEngine) }
        return result
    }
    func version(_ dependency: EngineDependency) async -> String? {
        if dependency == .whisper, (try? executable(dependency)) != nil { return "whisper.cpp 1.8.2" }
        guard let url = try? executable(dependency), let result = try? await ProcessRunner.run(url, [dependency == .ffmpeg || dependency == .ffprobe ? "-version" : "--version"], maxOutput: 65536) else { return nil }
        return String(decoding: result.data, as: UTF8.self).split(whereSeparator: \.isNewline).first.map(String.init) ?? dependency.rawValue
    }
    func install(_ dependency: EngineDependency) async throws -> URL {
        if dependency == .whisper { return try executable(dependency) }
        if let existing = installations[dependency] { return try await existing.value }
        let task = Task { try await self.performInstall(dependency) }
        installations[dependency] = task
        defer { installations[dependency] = nil }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
    private func performInstall(_ dependency: EngineDependency) async throws -> URL {
        guard let repository = dependency.repository else { return try await installFFmpeg(dependency) }
        let api = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
        let (data, response) = try await URLSession.shared.data(from: api)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ToolkitError(.verification) }
        struct Release: Decodable { var tag_name: String; var assets: [Asset] }
        struct Asset: Decodable { var name: String; var browser_download_url: URL; var digest: String? }
        let release = try JSONDecoder().decode(Release.self, from: data)
        let name: String
        switch dependency {
        case .ytdlp: name = "yt-dlp_macos"
        case .deno: name = "deno-\(Self.architecture == "arm64" ? "aarch64" : "x86_64")-apple-darwin.zip"
        default: throw ToolkitError(.missingEngine)
        }
        guard let asset = release.assets.first(where: { $0.name == name }),
              asset.browser_download_url.scheme == "https", asset.browser_download_url.host == "github.com",
              asset.browser_download_url.path.hasPrefix("/\(repository)/releases/download/"),
              let digest = asset.digest, digest.hasPrefix("sha256:"), digest.count == 71 else { throw ToolkitError(.verification) }
        let root = try StorageManager.directory(StorageManager.cache.appendingPathComponent("Install-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = try await NativeDownloadEngine().fetch(asset.browser_download_url, directory: root)
        guard try StorageManager.sha256(archive) == String(digest.dropFirst(7)) else { throw ToolkitError(.verification) }
        let unpacked = root.appendingPathComponent("unpacked")
        try await Self.unpack(archive,isZIP:name.hasSuffix(".zip"),executableName:dependency.rawValue,into:unpacked)
        let enumerator = FileManager.default.enumerator(at: unpacked, includingPropertiesForKeys: [.isRegularFileKey])
        var executable: URL?
        while let item = enumerator?.nextObject() as? URL {
            if item.lastPathComponent == dependency.rawValue { executable = item; break }
        }
        guard let executable else { throw ToolkitError(.verification) }
        return try await activate(executable,dependency:dependency)
    }
    private func installFFmpeg(_ dependency:EngineDependency) async throws -> URL {
        guard dependency == .ffmpeg || dependency == .ffprobe else { throw ToolkitError.invalid }
        let arch=Self.architecture == "arm64" ? "arm64":"amd64"
        let page=URL(string:"https://ffmpeg.martin-riedl.de/")!
        let (html,pageResponse)=try await URLSession.shared.data(from:page)
        guard (pageResponse as? HTTPURLResponse)?.statusCode==200,pageResponse.url==page,html.count<=2*1024*1024,
              let text=String(data:html,encoding:.utf8) else { throw ToolkitError.verification }
        let resolved=try Self.releaseArchiveURL(html:text,architecture:arch,dependency:dependency)
        let checksumURL=resolved.appendingPathExtension("sha256")
        let (data,response)=try await URLSession.shared.data(from:checksumURL)
        guard let response=response as? HTTPURLResponse,response.statusCode==200,response.url==checksumURL,
              let checksum=String(data:data,encoding:.utf8)?.split(whereSeparator:{$0.isWhitespace}).first,checksum.count==64,checksum.allSatisfy({$0.isHexDigit}) else { throw ToolkitError.verification }
        let root=try StorageManager.directory(StorageManager.cache.appendingPathComponent("Install-"+UUID().uuidString));defer { try? FileManager.default.removeItem(at:root) }
        let download=try await NativeDownloadEngine().fetch(resolved,directory:root)
        guard try StorageManager.sha256(download)==String(checksum).lowercased() else { throw ToolkitError.verification }
        let zip=root.appendingPathComponent(UUID().uuidString+".zip");try FileManager.default.moveItem(at:download,to:zip)
        let unpacked=root.appendingPathComponent("unpacked");try await Self.unpack(zip,isZIP:true,executableName:dependency.rawValue,into:unpacked)
        let enumerator=FileManager.default.enumerator(at:unpacked,includingPropertiesForKeys:[.isRegularFileKey]);var binary:URL?
        while let file=enumerator?.nextObject() as? URL { if file.lastPathComponent==dependency.rawValue { binary=file;break } }
        guard let binary else { throw ToolkitError.verification };return try await activate(binary,dependency:dependency)
    }
    static func releaseArchiveURL(html:String,architecture:String,dependency:EngineDependency) throws -> URL {
        guard ["arm64","amd64"].contains(architecture),[EngineDependency.ffmpeg,.ffprobe].contains(dependency),
              let section=html.range(of:"<h2>Download Release Build</h2>") else { throw ToolkitError.verification }
        let release=String(html[section.upperBound...])
        let pattern="/download/macos/"+architecture+"/[A-Za-z0-9._-]+/"+dependency.rawValue+"\\.zip(?=\")"
        guard let match=release.range(of:pattern,options:.regularExpression),
              let url=URL(string:"https://ffmpeg.martin-riedl.de"+release[match]) else { throw ToolkitError.verification }
        return url
    }
    // The archive engine owns creation and cleanup of a fresh extraction directory.
    static func unpack(_ source:URL,isZIP:Bool,executableName:String,into destination:URL) async throws {
        guard !FileManager.default.fileExists(atPath:destination.path) else { throw ToolkitError.invalid }
        if isZIP { try await ArchiveEngine.extract(source,into:destination) }
        else {
            _ = try StorageManager.directory(destination)
            do { try StorageManager.copyStreamed(source,to:destination.appendingPathComponent(executableName)) }
            catch { try? FileManager.default.removeItem(at:destination);throw error }
        }
    }
    private func activate(_ binary:URL,dependency:EngineDependency) async throws -> URL {
        _ = try StorageManager.directory(Self.engineDirectory)
        let install=Self.engineDirectory.appendingPathComponent(dependency.rawValue),previous=Self.engineDirectory.appendingPathComponent(dependency.rawValue+".previous")
        let staged=Self.engineDirectory.appendingPathComponent(".\(dependency.rawValue)-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at:staged) }
        try FileManager.default.copyItem(at:binary.deletingLastPathComponent(),to:staged)
        let executable=staged.appendingPathComponent(dependency.rawValue)
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:executable.path)
        _ = try await ProcessRunner.run(URL(fileURLWithPath:"/usr/bin/codesign"),["--verify","--strict",executable.path])
        if FileManager.default.fileExists(atPath:previous.path) { try FileManager.default.removeItem(at:previous) }
        if FileManager.default.fileExists(atPath:install.path) { try FileManager.default.moveItem(at:install,to:previous) }
        do { try FileManager.default.moveItem(at:staged,to:install) }
        catch { if FileManager.default.fileExists(atPath:previous.path) { try? FileManager.default.moveItem(at:previous,to:install) };throw error }
        return try self.executable(dependency)
    }
    func mediaToolsDirectory() throws -> URL {
        let binaries=[try executable(.ffmpeg),try executable(.ffprobe)]
        let root=try StorageManager.directory(Self.engineDirectory.appendingPathComponent("MediaTools"))
        for binary in binaries {
            let link=root.appendingPathComponent(binary.lastPathComponent)
            if FileManager.default.fileExists(atPath:link.path) || (try? link.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink)==true { try FileManager.default.removeItem(at:link) }
            try FileManager.default.createSymbolicLink(at:link,withDestinationURL:binary)
        };return root
    }
    func importExecutable(_ source: URL, dependency: EngineDependency, sha256: String) async throws {
        guard dependency != .whisper,sha256.count == 64, try StorageManager.sha256(source) == sha256.lowercased() else { throw ToolkitError(.verification) }
        _ = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--verify", "--strict", source.path])
        let root = try StorageManager.directory(Self.engineDirectory.appendingPathComponent(dependency.rawValue))
        let destination = root.appendingPathComponent(dependency.rawValue)
        let pending = root.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: pending) }
        try FileManager.default.copyItem(at: source, to: pending)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: pending.path)
        if FileManager.default.fileExists(atPath: destination.path) { _ = try FileManager.default.replaceItemAt(destination, withItemAt: pending, backupItemName: dependency.rawValue + ".previous") }
        else { try FileManager.default.moveItem(at: pending, to: destination) }
    }
    func rollback(_ dependency: EngineDependency) throws {
        guard dependency != .whisper else { throw ToolkitError.invalid }
        let destination = Self.engineDirectory.appendingPathComponent(dependency.rawValue)
        let previous = Self.engineDirectory.appendingPathComponent(dependency.rawValue + ".previous")
        guard FileManager.default.fileExists(atPath: previous.path) else { throw ToolkitError(.unavailable) }
        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
        try FileManager.default.moveItem(at: previous, to: destination)
    }
    func remove(_ dependency: EngineDependency) throws { guard dependency != .whisper else { throw ToolkitError.invalid };try FileManager.default.removeItem(at: Self.engineDirectory.appendingPathComponent(dependency.rawValue)) }
}

struct WhisperModel: Identifiable, Sendable {
    let id: String
    let bytes: Int64
    var filename: String { "ggml-\(id).bin" }
    // SHA-256 from the publisher's model file pages. Do not mistake Xet's
    // chunk-store hash for the SHA-256 of the downloaded model.
    static let revision="0b364b566045a405be7225ee1e415a073e04da77"
    var digest:String {
        switch id {
        case "small":return "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b"
        case "small-q5_1":return "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb"
        case "medium":return "6c14d5adee5f86394037b4e4e8b59f1673b6cee10e3cf0b11bbdbee79c156208"
        case "large-v3-turbo":return "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69"
        case "large-v3-turbo-q5_0":return "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"
        case "large-v3":return "64d182b440b98d5203c4f9bd541544d84c605196c4f7b845dfa11fb23594d1e2"
        default:return ""
        }
    }
    func accepts(size:Int64)->Bool { size>=bytes*9/10 && size<=bytes*11/10 }
    var downloadURL:URL { URL(string:"https://huggingface.co/ggerganov/whisper.cpp/resolve/\(Self.revision)/\(filename)")! }
    static let available: [Self] = [.init(id: "small", bytes: 488_000_000), .init(id: "small-q5_1", bytes: 190_000_000), .init(id: "medium", bytes: 1_530_000_000), .init(id: "large-v3-turbo", bytes: 1_620_000_000), .init(id: "large-v3-turbo-q5_0", bytes: 574_000_000), .init(id: "large-v3", bytes: 3_100_000_000)]
}
struct ModelReceipt: Codable, Equatable, Sendable {
    let bytes:Int64
    let sha256:String
    var valid:Bool { bytes>1_000_000 && sha256.count==64 && sha256.allSatisfy({$0.isASCII && $0.isHexDigit}) }
    func accepts(size:Int64) -> Bool { valid && size==bytes }
}
actor ModelManager {
    static let shared = ModelManager()
    static var directory: URL { StorageManager.support.appendingPathComponent("Models") }
    private var downloads:[String:Task<Void,Error>]=[:]
    private let root:URL
    init(root:URL=ModelManager.directory) { self.root=root }
    private func paths(_ id:String) throws -> (WhisperModel,URL,URL) {
        guard let model=WhisperModel.available.first(where:{$0.id==id}) else { throw ToolkitError.invalid }
        let target=root.appendingPathComponent(model.filename)
        return (model,target,target.appendingPathExtension("receipt.json"))
    }
    func url(_ id: String) throws -> URL {
        let (model,target,receipt)=try paths(id)
        let size=StorageManager.size(target)
        if FileManager.default.fileExists(atPath:receipt.path) {
            guard let data=try? Data(contentsOf:receipt),let value=try? JSONDecoder().decode(ModelReceipt.self,from:data),value.accepts(size:size),value.sha256==model.digest else { throw ToolkitError.verification }
        } else {
            // Older versions already verified the downloads, but did not write a receipt.
            // A clearly truncated legacy model must not be treated as installed.
            guard model.accepts(size:size) else { throw ToolkitError.missingModel }
            guard try StorageManager.sha256(target)==model.digest else { throw ToolkitError.verification }
            try StorageManager.atomicJSON(ModelReceipt(bytes:size,sha256:model.digest),to:receipt)
        }
        return target
    }
    func ensure(_ id:String,progress:@escaping @Sendable (DownloadProgress)->Void) async throws -> URL {
        if let installed=try? url(id) { return installed }
        try await download(id,progress:progress)
        try Task.checkCancellation()
        return try url(id)
    }
    func download(_ id:String,progress:@escaping @Sendable (DownloadProgress)->Void) async throws {
        if let current=downloads[id] { try await current.value;try Task.checkCancellation();return }
        let task=Task { try await self.performDownload(id,progress:progress) }
        downloads[id]=task
        defer { downloads[id]=nil }
        try await withTaskCancellationHandler { try await task.value } onCancel:{ task.cancel() }
        try Task.checkCancellation()
    }
    private func performDownload(_ id:String,progress:@escaping @Sendable (DownloadProgress)->Void) async throws {
        let (model,target,receiptURL)=try paths(id)
        let directory=try StorageManager.directory(root)
        let expected=ModelReceipt(bytes:model.bytes,sha256:model.digest)
        guard expected.valid else { throw ToolkitError.verification }
        try StorageManager.checkSpace(at:directory,required:expected.bytes)
        let staging=directory.appendingPathComponent(".Downloads").appendingPathComponent(id)
        let identity=staging.appendingPathComponent("model-receipt.json")
        let previous=(try? Data(contentsOf:identity)).flatMap { try? JSONDecoder().decode(ModelReceipt.self,from:$0) }
        if previous != expected,FileManager.default.fileExists(atPath:staging.path) { try FileManager.default.removeItem(at:staging) }
        _ = try StorageManager.directory(staging)
        try StorageManager.atomicJSON(expected,to:identity)
        // The same model and immutable digest share the resume directory across retries.
        let candidates=try FileManager.default.contentsOfDirectory(at:staging,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey])
        let completed=candidates.first { file in
            let values=try? file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            return values?.isRegularFile==true && values?.isSymbolicLink != true && model.accepts(size:StorageManager.size(file))
        }
        let file:URL
        if let completed { file=completed }
        else { file=try await NativeDownloadEngine().fetch(model.downloadURL,directory:staging,progress:progress) }
        try Task.checkCancellation()
        let verified=try model.accepts(size:StorageManager.size(file)) && StorageManager.sha256(file)==expected.sha256
        guard verified else { try? FileManager.default.removeItem(at:staging);throw ToolkitError.verification }
        // Publish only verified bytes; failed or paused downloads leave the previous model untouched.
        if FileManager.default.fileExists(atPath:target.path) { _ = try FileManager.default.replaceItemAt(target,withItemAt:file) }
        else { try FileManager.default.moveItem(at:file,to:target) }
        let verifiedReceipt=ModelReceipt(bytes:StorageManager.size(target),sha256:model.digest)
        try StorageManager.atomicJSON(verifiedReceipt,to:receiptURL)
        try? FileManager.default.removeItem(at:staging)
        progress(.init(fraction:1,bytesPerSecond:0,received:verifiedReceipt.bytes,expected:verifiedReceipt.bytes))
    }
    func remove(_ id:String) throws {
        guard downloads[id]==nil else { throw ToolkitError.invalid }
        let (_,target,receipt)=try paths(id)
        try FileManager.default.removeItem(at:target)
        try? FileManager.default.removeItem(at:receipt)
    }
}
