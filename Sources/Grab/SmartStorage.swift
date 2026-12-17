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
    // Persist the intended destination before exposing the file. If a crash
    // happens after rename but before the queue records the output, retry
    // recognizes those same bytes instead of allocating a duplicate name.
    struct ExportReceipt:Codable {
        var source:URL
        var destination:URL
        var partialName:String
    }
    static func publishRecoverably(_ staged:URL,category:String,root:URL,journal:URL,preferred:URL?=nil) throws -> URL {
        try Task.checkCancellation()
        let dir=try directory(root.appendingPathComponent(category,isDirectory:true)).standardizedFileURL
        let values=try staged.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
        guard values.isSymbolicLink != true else { throw ToolkitError.invalid }
        // Directory exports retain the existing safe atomic behavior; their
        // recursive identity is not yet journaled.
        guard values.isRegularFile==true else { return try publish(staged,category:category,root:root) }
        guard size(staged)>0 else { throw ToolkitError.verification }
        let source=staged.standardizedFileURL
        func validTarget(_ target:URL)->Bool {
            target.isFileURL && target.standardizedFileURL.deletingLastPathComponent()==dir &&
            !target.lastPathComponent.hasPrefix(".") && target.lastPathComponent==safeName(target.lastPathComponent)
        }
        var intended:URL?
        if let data=try? Data(contentsOf:journal),let receipt=try? JSONDecoder().decode(ExportReceipt.self,from:data),
           validTarget(receipt.destination),receipt.partialName.hasPrefix(".CopyBar-"),receipt.partialName.hasSuffix(".partial"),
           !receipt.partialName.contains("/"),!receipt.partialName.contains("\\") {
            let target=receipt.destination,partial=dir.appendingPathComponent(receipt.partialName)
            // Only remove a private, UUID-named temporary file from this journal.
            let token=String(receipt.partialName.dropFirst(9).dropLast(8))
            if UUID(uuidString:token) != nil { try? fm.removeItem(at:partial) }
            if receipt.source.standardizedFileURL==source {
                if fm.fileExists(atPath:target.path) {
                    let v=try target.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
                    if v.isRegularFile==true,v.isSymbolicLink != true,size(target)==size(staged),
                       try sha256(target)==sha256(staged) { return target }
                    // Existing different bytes belong to the user. Never replace.
                } else { intended=target }
            }
        }
        if intended==nil,let preferred,validTarget(preferred),!fm.fileExists(atPath:preferred.path) { intended=preferred }
        try checkSpace(at:dir,required:max(10_000_000,size(staged)))
        let hidden=dir.appendingPathComponent(".CopyBar-"+UUID().uuidString+".partial")
        defer { try? fm.removeItem(at:hidden) }
        for _ in 0..<100 {
            let target=intended ?? unique(in:dir,name:staged.lastPathComponent)
            intended=nil
            // Journal and data writes precede the rename. A retry can replay
            // an interrupted copy or verify a completed destination.
            try atomicJSON(ExportReceipt(source:source,destination:target,partialName:hidden.lastPathComponent),to:journal)
            if !fm.fileExists(atPath:hidden.path) { try copyStreamed(staged,to:hidden) }
            try Task.checkCancellation()
            do { try fm.moveItem(at:hidden,to:target);return target }
            catch let error as NSError where error.code==NSFileWriteFileExistsError { continue }
        }
        throw ToolkitError.processFailed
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
