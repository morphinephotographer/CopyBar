import Foundation
import CryptoKit

enum StorageManager {
    static let fm = FileManager.default
    static var support: URL { fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("CopyBar", isDirectory: true) }
    static var cache: URL { fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("CopyBar", isDirectory: true) }
    static var output: URL {
        if let path = UserDefaults.standard.string(forKey: "smartOutput"), !path.isEmpty { return URL(fileURLWithPath: path, isDirectory: true) }
        return fm.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appendingPathComponent("CopyBar", isDirectory: true)
    }
    static func directory(_ url: URL) throws -> URL { try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]); return url }
    static func checkSpace(at url: URL, required: Int64 = 100_000_000) throws {
        let attributes = try fm.attributesOfFileSystem(forPath: url.path)
        if let free = attributes[.systemFreeSize] as? NSNumber, free.int64Value < required { throw ToolkitError(.noSpace) }
    }
    static func safeName(_ name: String) -> String {
        let clean = name.components(separatedBy: CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))).joined(separator: "_").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return clean.isEmpty ? "CopyBar" : String(clean.prefix(160))
    }
    static func size(_ url: URL) -> Int64 { ((try? fm.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0 }
    static func unique(in directory: URL, name: String) -> URL {
        let first = directory.appendingPathComponent(safeName(name))
        var candidate = first; var count = 1
        while fm.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent(first.deletingPathExtension().lastPathComponent + " (\(count))").appendingPathExtension(first.pathExtension)
            count += 1
        }
        return candidate
    }
    // Atomic same-volume move, rename never overwrites user files.
    static func publish(_ staged: URL, category: String, name: String? = nil, root: URL? = nil) throws -> URL {
        try Task.checkCancellation()
        let dir = try directory((root ?? output).appendingPathComponent(category, isDirectory: true))
        let isDir = (try? staged.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        guard isDir || size(staged) > 0 else { throw ToolkitError(.verification) }
        try checkSpace(at: dir, required: max(10_000_000, isDir ? 0 : size(staged)))
        let hidden = dir.appendingPathComponent(".\(UUID().uuidString).partial")
        defer { try? fm.removeItem(at: hidden) }
        try copyStreamed(staged,to:hidden)
        try Task.checkCancellation()
        for _ in 0..<100 {
            let target = unique(in: dir, name: name ?? staged.lastPathComponent)
            do { try fm.moveItem(at: hidden, to: target); return target }
            catch let error as NSError where error.code == NSFileWriteFileExistsError { continue }
        }
        throw ToolkitError(.processFailed)
    }
    static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty { try Task.checkCancellation(); hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    static func atomicJSON<T: Encodable>(_ value: T, to url: URL) throws {
        _ = try directory(url.deletingLastPathComponent())
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(value).write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

typealias FileStorage=StorageManager
typealias Toolkit=StorageManager
extension StorageManager {
    static func checkSpace(_ url:URL,required:Int64) throws { try checkSpace(at:url,required:required) }
    static func copyStreamed(_ source:URL,to destination:URL) throws {
        let values=try source.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey,.isRegularFileKey])
        guard values.isSymbolicLink != true else { throw ToolkitError.invalid }
        if values.isDirectory==true {
            _ = try directory(destination)
            for file in try fm.contentsOfDirectory(at:source,includingPropertiesForKeys:nil) { try Task.checkCancellation();try copyStreamed(file,to:destination.appendingPathComponent(file.lastPathComponent)) }
            return
        }
        guard values.isRegularFile==true,fm.createFile(atPath:destination.path,contents:nil,attributes:[.posixPermissions:0o600]) else { throw ToolkitError.invalid }
        let input=try FileHandle(forReadingFrom:source),output=try FileHandle(forWritingTo:destination)
        defer { try? input.close();try? output.close() }
        while let bytes=try input.read(upToCount:1024*1024),!bytes.isEmpty { try Task.checkCancellation();try output.write(contentsOf:bytes) }
        try output.synchronize()
    }
}
