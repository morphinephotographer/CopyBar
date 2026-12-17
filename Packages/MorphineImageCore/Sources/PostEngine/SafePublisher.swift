import Foundation
import Darwin
public enum SafePublisher {
    /// Existing directories are valid for subsequent photos and later batches.
    public static func prepareDestination(_ destination: URL) throws {
        try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:true)
    }

    public static func publish(_ data: Data, source: URL, destination: URL, width: Int, token: CancellationToken) throws -> URL {
        let folder=destination.resolvingSymlinksInPath()
        var directory:ObjCBool=false
        guard FileManager.default.fileExists(atPath:folder.path,isDirectory:&directory),directory.boolValue else { throw PostError.io("Папка экспорта недоступна. Выберите её в Настройках.") }
        let temporary=folder.appendingPathComponent(".post-\(UUID().uuidString).tmp")
        let fd=Darwin.open(temporary.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,S_IRUSR|S_IWUSR)
        guard fd>=0 else { throw PostError.io("Не удалось создать временный файл: \(String(cString:strerror(errno))).") }
        var descriptorOpen=true
        defer { if descriptorOpen { Darwin.close(fd) };try? FileManager.default.removeItem(at:temporary) }
        try data.withUnsafeBytes { b in
            var offset=0
            while offset<b.count { try token.check();let n=Darwin.write(fd,b.baseAddress!.advanced(by:offset),min(b.count-offset,1_048_576));if n<0 && errno==EINTR {continue};guard n>0 else {throw PostError.io("Ошибка записи: \(String(cString:strerror(errno))).")};offset+=n }
        }
        guard fsync(fd)==0 else { throw PostError.io("Не удалось завершить запись. Проверьте свободное место.") }
        Darwin.close(fd);descriptorOpen=false
        // Verify the on-volume temporary is exactly the already-inspected JPEG bytes.
        guard try Data(contentsOf:temporary,options:.mappedIfSafe) == data else { throw PostError.io("Проверка временного файла не пройдена. JPEG не опубликован.") }
        try token.check()
        let name=source.deletingPathExtension().lastPathComponent
        let volumeLimit=pathconf(folder.path,_PC_NAME_MAX)
        let nameLimit=volumeLimit > 0 ? Int(volumeLimit) : 255
        for index in 0..<10000 {
            try token.check()
            let suffix=index==0 ? "" : "-\(index+1)"
            let ending="-post-\(width)\(suffix).jpg"
            // Reserve room for the export suffix without splitting Unicode characters.
            var stem=""
            for character in name {
                let candidate=stem+String(character)
                if candidate.utf8.count+ending.utf8.count > nameLimit {break}
                stem=candidate
            }
            let output=folder.appendingPathComponent("\(stem.isEmpty ? "photo" : stem)\(ending)")
            // RENAME_EXCL refuses existing files, including symlinks, atomically.
            if renamex_np(temporary.path,output.path,UInt32(RENAME_EXCL))==0 { return output }
            if errno==EEXIST { continue }
            throw PostError.io("Не удалось опубликовать JPEG без замены файлов: \(String(cString:strerror(errno))).")
        }
        throw PostError.io("Слишком много одноимённых файлов.")
    }
}
