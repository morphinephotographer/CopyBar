import Foundation

enum DownloadFailure: LocalizedError, Equatable {
    case http(Int), sizeLimit

    var errorDescription: String? {
        switch self {
        case .http(403): return tr("Access denied (HTTP 403).", "Сервер запретил доступ (HTTP 403).", "Сервер заборонив доступ (HTTP 403).")
        case .http(404): return tr("File not found (HTTP 404).", "Файл не найден (HTTP 404).", "Файл не знайдено (HTTP 404).")
        case .http(let status): return tr("Download failed", "Не удалось скачать файл", "Не вдалося завантажити файл") + " (HTTP \(status))."
        case .sizeLimit: return tr("File exceeds the 50 GiB limit.", "Размер файла превышает лимит 50 ГиБ.", "Розмір файлу перевищує ліміт 50 ГіБ.")
        }
    }
}

struct DownloadProgress: Sendable { var fraction: Double; var bytesPerSecond: Double; var received: Int64; var expected: Int64 }
final class NativeDownloadEngine: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var session: URLSession?
    private var download: URLSessionDownloadTask?
    private var continuation: CheckedContinuation<URL, Error>?
    private var finished: Result<URL, Error>?
    private var cancelled = false
    private var staging: URL!
    private var resumeFile: URL!
    private var started = Date()
    private var callback: @Sendable (DownloadProgress) -> Void = { _ in }
    static let maximumBytes: Int64 = 50 * 1024 * 1024 * 1024

    static func failure(status: Int, received: Int64, expected: Int64) -> DownloadFailure? {
        guard (200...299).contains(status) else { return .http(status) }
        return max(received, expected) > maximumBytes ? .sizeLimit : nil
    }

    func fetch(_ url: URL, directory: URL, progress: @escaping @Sendable (DownloadProgress) -> Void = { _ in }) async throws -> URL {
        guard ContentDetector.validURL(url.absoluteString) != nil else { throw ToolkitError(.invalid) }
        _ = try StorageManager.directory(directory); try StorageManager.checkSpace(at: directory)
        staging = directory; resumeFile = directory.appendingPathComponent("download.resume"); callback = progress
        let identity=directory.appendingPathComponent("download-source.json")
        let previous=(try? Data(contentsOf:identity)).flatMap { try? JSONDecoder().decode(URL.self,from:$0) }
        if previous != url { try? FileManager.default.removeItem(at:resumeFile) }
        try StorageManager.atomicJSON(url,to:identity)
        let result: URL = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                lock.lock()
                if cancelled { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
                self.continuation = continuation
                let config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = 45; config.timeoutIntervalForResource = 86400
                config.httpMaximumConnectionsPerHost = 2
                let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
                self.session = session
                if let data = try? Data(contentsOf: resumeFile), !data.isEmpty { download = session.downloadTask(withResumeData: data) }
                else { download = session.downloadTask(with: url) }
                download?.resume(); lock.unlock()
            }
        } onCancel: { self.cancel() }
        try Task.checkCancellation(); return result
    }
    private func cancel() {
        lock.lock(); cancelled = true; let task = download; lock.unlock()
        task?.cancel { [weak self] data in
            if let self, let data { try? data.write(to: self.resumeFile, options: .atomic) }
        }
    }
    private func complete(_ result: Result<URL, Error>) {
        lock.lock(); let c = continuation; continuation = nil; let session = self.session; self.session = nil; lock.unlock()
        c?.resume(with: result); session?.finishTasksAndInvalidate()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let destination=response.value(forHTTPHeaderField:"Location").flatMap { URL(string:$0,relativeTo:response.url)?.absoluteURL }
        guard let destination,ContentDetector.validURL(destination.absoluteString) != nil,
              task.originalRequest?.url?.scheme != "https" || destination.scheme=="https",
              request.url.flatMap({ContentDetector.validURL($0.absoluteString)}) != nil else { finished = .failure(ToolkitError.invalid);completionHandler(nil);return }
        completionHandler(request)
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        do {
            if case .failure = finished { return }
            let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
            if let error = Self.failure(status: status, received: totalBytesWritten, expected: totalBytesExpectedToWrite) {
                throw error
            }
            if totalBytesWritten % (32 * 1024 * 1024) < bytesWritten { try StorageManager.checkSpace(at: staging, required: 64 * 1024 * 1024) }
        } catch { finished = .failure(error); downloadTask.cancel(); return }
        callback(DownloadProgress(fraction: totalBytesExpectedToWrite > 0 ? min(0.99, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) : 0,
                                  bytesPerSecond: Double(totalBytesWritten) / max(0.1, Date().timeIntervalSince(started)), received: totalBytesWritten, expected: totalBytesExpectedToWrite))
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            if case .failure = finished { return }
            guard let response = downloadTask.response as? HTTPURLResponse else { throw ToolkitError(.verification) }
            let actual = StorageManager.size(location)
            if let error = Self.failure(status: response.statusCode, received: actual, expected: response.expectedContentLength) {
                throw error
            }
            guard actual > 0 else { throw ToolkitError.verification }
            if response.expectedContentLength > 0, response.value(forHTTPHeaderField: "Content-Encoding") == nil,
               response.statusCode != 206, actual != response.expectedContentLength { throw ToolkitError(.verification) }
            let destination = StorageManager.unique(in: staging, name: response.suggestedFilename ?? downloadTask.originalRequest?.url?.lastPathComponent ?? "Download")
            try FileManager.default.moveItem(at: location, to: destination)
            try? FileManager.default.removeItem(at: resumeFile)
            finished = .success(destination)
        } catch { finished = .failure(error) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error as NSError?, let data = error.userInfo[NSURLSessionDownloadTaskResumeData] as? Data { try? data.write(to: resumeFile, options: .atomic) }
        lock.lock(); let cancelled = self.cancelled; lock.unlock()
        if cancelled { complete(.failure(CancellationError())) }
        else if let finished { complete(finished) }
        else { complete(.failure(error ?? ToolkitError(.verification))) }
    }
}
