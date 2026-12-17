import Foundation
import zlib

struct ArchiveEntry: Sendable { var name: String; var size: Int64; var isDirectory: Bool }
enum ArchiveEngine {
    static let maxExpanded: Int64 = 10 * 1024 * 1024 * 1024
    static func validatePath(_ name: String) throws {
        guard !name.isEmpty, name.utf8.count < 4096, !name.hasPrefix("/"), !name.contains("\\"), !name.contains(":"),
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              !name.split(separator: "/", omittingEmptySubsequences: false).contains("..") else { throw ToolkitError(.unsafeArchive) }
    }
    static func inspectZIP(_ url: URL) throws -> [ArchiveEntry] {
        let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
        let length = StorageManager.size(url)
        guard length >= 22 else { throw ToolkitError(.unsafeArchive) }
        try file.seek(toOffset: UInt64(max(0, length - 65557)))
        let tail = try file.readToEnd() ?? Data()
        func u16(_ d: Data, _ o: Int) -> Int { Int(d[o]) | Int(d[o+1]) << 8 }
        func u32(_ d: Data, _ o: Int) -> Int64 { (0..<4).reduce(0) { $0 | Int64(d[o+$1]) << (8*$1) } }
        guard let end = stride(from: tail.count - 22, through: 0, by: -1).first(where: { tail[$0] == 0x50 && tail[$0+1] == 0x4b && tail[$0+2] == 5 && tail[$0+3] == 6 }) else { throw ToolkitError(.unsafeArchive) }
        let count = u16(tail, end + 10), size = u32(tail, end + 12), offset = u32(tail, end + 16)
        guard u16(tail,end+4) == 0, u16(tail,end+6) == 0, count == u16(tail,end+8), count < 10000,
              size < 64_000_000, offset + size <= length, count != 65535 else { throw ToolkitError(.unsafeArchive) }
        try file.seek(toOffset: UInt64(offset))
        let central = try file.read(upToCount: Int(size)) ?? Data()
        var cursor = 0, total: Int64 = 0, entries: [ArchiveEntry] = [], names = Set<String>()
        for _ in 0..<count {
            try Task.checkCancellation()
            guard cursor + 46 <= central.count, u32(central,cursor) == 0x02014b50 else { throw ToolkitError(.unsafeArchive) }
            let compressed = u32(central,cursor+20), expanded = u32(central,cursor+24)
            let n = u16(central,cursor+28), e = u16(central,cursor+30), c = u16(central,cursor+32)
            let external = u32(central,cursor+38), local = u32(central,cursor+42)
            let type = (external >> 16) & 0xf000
            guard cursor+46+n+e+c <= central.count, expanded != 0xffffffff, local + 30 < offset,
                  [0,0x8000,0x4000].contains(type), u16(central,cursor+8) & 1 == 0,
                  expanded <= maxExpanded, expanded <= max(1024*1024, compressed * 200) else { throw ToolkitError(.unsafeArchive) }
            let raw = central.subdata(in: cursor+46..<cursor+46+n)
            guard let name = String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1) else { throw ToolkitError(.unsafeArchive) }
            try validatePath(name)
            let normalized = name.precomposedStringWithCanonicalMapping.lowercased().split(separator: "/").filter { $0 != "." }.joined(separator: "/")
            guard !normalized.isEmpty, names.insert(normalized).inserted else { throw ToolkitError(.unsafeArchive) }
            try file.seek(toOffset: UInt64(local)); let header = try file.read(upToCount: 30) ?? Data()
            guard header.count == 30, u32(header,0) == 0x04034b50, u16(header,26) == n,
                  local + 30 + Int64(n + u16(header,28)) + compressed <= offset,
                  try file.read(upToCount: n) == raw else { throw ToolkitError(.unsafeArchive) }
            total += expanded; guard total <= maxExpanded else { throw ToolkitError(.unsafeArchive) }
            entries.append(ArchiveEntry(name: name, size: expanded, isDirectory: name.hasSuffix("/")))
            cursor += 46+n+e+c
        }
        guard cursor==central.count else { throw ToolkitError(.unsafeArchive) }; return entries
    }
    static func inspectTAR(_ url: URL) throws -> [ArchiveEntry] {
        let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
        var entries: [ArchiveEntry] = [], total: Int64 = 0, names = Set<String>(),headers=0
        while let header = try file.read(upToCount: 512), header.count == 512 {
            if header.allSatisfy({ $0 == 0 }) { break }
            func field(_ start: Int, _ count: Int) -> String { String(decoding: header[start..<start+count].prefix(while: { $0 != 0 }), as: UTF8.self) }
            let prefix = field(345,155), short = field(0,100)
            let name = prefix.isEmpty ? short : prefix + "/" + short
            try validatePath(name)
            headers+=1
            let normalized=name.precomposedStringWithCanonicalMapping.lowercased().split(separator:"/").filter { $0 != "." }.joined(separator:"/")
            guard let size = Int64(field(124,12).trimmingCharacters(in: .whitespaces), radix: 8), size >= 0, size <= maxExpanded,
                  [0,48,53].contains(header[156]), headers < 10000,
                  normalized.isEmpty ? (header[156]==53 && size==0) : names.insert(normalized).inserted else { throw ToolkitError(.unsafeArchive) }
            let check = header.enumerated().reduce(0) { $0 + ((148..<156).contains($1.offset) ? 32 : Int($1.element)) }
            guard Int(field(148,8).trimmingCharacters(in: .whitespaces), radix: 8) == check else { throw ToolkitError(.unsafeArchive) }
            total += size; guard total <= maxExpanded else { throw ToolkitError(.unsafeArchive) }
            if !normalized.isEmpty { entries.append(.init(name: name, size: size, isDirectory: header[156] == 53)) }
            let next = try file.offset() + UInt64((size+511)/512*512)
            guard next <= UInt64(StorageManager.size(url)) else { throw ToolkitError(.unsafeArchive) }
            try file.seek(toOffset: next)
        }
        guard headers>0 else { throw ToolkitError(.unsafeArchive) }; return entries
    }
    static func extract(_ source: URL, into destination: URL) async throws {
        guard !FileManager.default.fileExists(atPath:destination.path) else { throw ToolkitError.invalid }
        var complete=false
        defer { if !complete { try? FileManager.default.removeItem(at:destination) } }
        let ext=source.pathExtension.lowercased()
        if ["gz","tgz"].contains(ext) {
            _ = try StorageManager.directory(destination)
            let isTar=ext=="tgz" || source.deletingPathExtension().pathExtension.lowercased()=="tar"
            let unpacked=isTar ? destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tar"):destination.appendingPathComponent(StorageManager.safeName(source.deletingPathExtension().lastPathComponent))
            defer { if isTar { try? FileManager.default.removeItem(at:unpacked) } }
            try inflateGZIP(source,to:unpacked)
            if isTar {
                try await extractContainer(unpacked,into:destination)
            }
        } else {
            guard ["zip","tar"].contains(ext) else { throw ToolkitError.unavailable }
            try await extractContainer(source,into:destination)
        }
        try Task.checkCancellation();complete=true
    }
    private static func inflateGZIP(_ source:URL,to destination:URL) throws {
        let header=try FileHandle(forReadingFrom:source);defer { try? header.close() }
        guard try header.read(upToCount:2)==Data([0x1f,0x8b]),let input=gzopen(source.path,"rb") else { throw ToolkitError(.unsafeArchive) }
        defer { gzclose(input) }
        guard FileManager.default.createFile(atPath:destination.path,contents:nil,attributes:[.posixPermissions:0o600]) else { throw ToolkitError.processFailed }
        let output=try FileHandle(forWritingTo:destination);defer { try? output.close() }
        let limit=min(maxExpanded,max(1024*1024,StorageManager.size(source)*200))
        var buffer=[UInt8](repeating:0,count:1024*1024),total:Int64=0
        while true {
            try Task.checkCancellation()
            let count=gzread(input,&buffer,UInt32(buffer.count))
            guard count>=0 else { throw ToolkitError(.unsafeArchive) }
            if count==0 { break }
            total+=Int64(count);guard total<=limit else { throw ToolkitError(.unsafeArchive) }
            try StorageManager.checkSpace(at:destination.deletingLastPathComponent(),required:Int64(count)+32_000_000)
            try output.write(contentsOf:Data(buffer.prefix(Int(count))))
        }
        var status:Int32=Z_OK;_ = gzerror(input,&status)
        guard gzeof(input) != 0,status==Z_OK || status==Z_STREAM_END else { throw ToolkitError(.unsafeArchive) }
        try output.synchronize()
    }
    private static func extractContainer(_ source: URL, into destination: URL) async throws {
        let zip = source.pathExtension.lowercased() == "zip"
        let entries = try zip ? inspectZIP(source) : inspectTAR(source)
        _ = try StorageManager.directory(destination)
        try StorageManager.checkSpace(at: destination, required: entries.reduce(0) { $0 + $1.size } + 32_000_000)
        if zip { _ = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", "--noextattr", source.path, destination.path]) }
        else { _ = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/tar"), ["-xf", source.path, "--no-same-owner", "--no-same-permissions", "-C", destination.path]) }
        let root = destination.resolvingSymlinksInPath().path + "/"
        let enumerator = FileManager.default.enumerator(at: destination, includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
        var size: Int64 = 0, count = 0
        while let item = enumerator?.nextObject() as? URL {
            try Task.checkCancellation()
            let properties = try item.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
            guard properties.isSymbolicLink != true, item.resolvingSymlinksInPath().path.hasPrefix(root) else { throw ToolkitError(.unsafeArchive) }
            count += 1; size += Int64(properties.fileSize ?? 0)
            guard count <= 20000, size <= maxExpanded else { throw ToolkitError(.unsafeArchive) }
        }
    }
    static func create(_ sources: [URL], format: String, into destination: URL) async throws -> URL {
        guard !sources.isEmpty, ["zip","tar","tgz"].contains(format) else { throw ToolkitError(.invalid) }
        let staging = try StorageManager.directory(destination.appendingPathComponent("archive-input-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: staging) }
        var entries=0,total:Int64=0
        for source in sources {
            try Task.checkCancellation()
            let values = try source.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey,.isRegularFileKey,.fileSizeKey])
            guard values.isSymbolicLink != true,values.isDirectory==true || values.isRegularFile==true else { throw ToolkitError(.unsafeArchive) }
            entries+=1;total+=Int64(values.isRegularFile==true ? values.fileSize ?? 0:0)
            if values.isDirectory == true {
                let enumerator = FileManager.default.enumerator(at: source, includingPropertiesForKeys: [.isSymbolicLinkKey])
                while let url = enumerator?.nextObject() as? URL {
                    try Task.checkCancellation();entries+=1
                    let item=try url.resourceValues(forKeys:[.isSymbolicLinkKey,.isRegularFileKey,.isDirectoryKey,.fileSizeKey])
                    guard entries<10000,item.isSymbolicLink != true,item.isDirectory==true || item.isRegularFile==true else { throw ToolkitError(.unsafeArchive) }
                    let bytes=Int64(item.isRegularFile==true ? item.fileSize ?? 0:0)
                    guard bytes<=maxExpanded-total else { throw ToolkitError(.unsafeArchive) };total+=bytes
                }
            }
            guard entries<10000,total<=maxExpanded else { throw ToolkitError(.unsafeArchive) }
            try StorageManager.checkSpace(at: staging, required: max(32_000_000, total))
            try StorageManager.copyStreamed(source,to:StorageManager.unique(in: staging, name: source.lastPathComponent))
        }
        let output = destination.appendingPathComponent("Archive." + format)
        try? FileManager.default.removeItem(at:output)
        var complete=false;defer { if !complete { try? FileManager.default.removeItem(at:output) } }
        if format == "zip" { _ = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-c", "-k", "--norsrc", "--noextattr", staging.path, output.path]) }
        else { _ = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/tar"), ["--format=ustar",format == "tgz" ? "-czf" : "-cf", output.path, "-C", staging.path, "."]) }
        try Task.checkCancellation();complete=true;return output
    }
}
