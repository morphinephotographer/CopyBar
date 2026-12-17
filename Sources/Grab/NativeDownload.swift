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

// URLSession finishes cancellation through two independent callbacks. Do not
// release the queue slot until both have finished writing their resume data.
struct DownloadCompletionGate {
    private(set) var cancellationRequested = false
    private(set) var delegateCompleted = false
    private(set) var resumeCallbackCompleted = false
    var isReady: Bool { delegateCompleted && (!cancellationRequested || resumeCallbackCompleted) }
    mutating func requestCancellation() { cancellationRequested = true }
    mutating func completeDelegate() { delegateCompleted = true }
    mutating func completeResumeCallback() { resumeCallbackCompleted = true }
}

struct DownloadProgress: Sendable { var fraction: Double; var bytesPerSecond: Double; var received: Int64; var expected: Int64 }
final class NativeDownloadEngine: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var session: URLSession?
    private var download: URLSessionDownloadTask?
    private var continuation: CheckedContinuation<URL, Error>?
    private var finished: Result<URL, Error>?
    private var gate = DownloadCompletionGate()
    private var delegateResult: Result<URL, Error>?
    private var wroteResumeData = false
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
                if gate.cancellationRequested { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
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
        return result
    }
    private func cancel() {
        lock.lock()
        if gate.cancellationRequested || gate.delegateCompleted { lock.unlock(); return }
        gate.requestCancellation()
        let task = download
        lock.unlock()
        task?.cancel(byProducingResumeData: { [self] data in
            lock.lock()
            saveResumeDataLocked(data)
            gate.completeResumeCallback()
            lock.unlock()
            completeIfReady()
        })
    }
    // Called only under lock. A new attempt cannot read the file until both
    // cancellation callbacks have finished, including a callback with nil data.
    private func saveResumeDataLocked(_ data: Data?) {
        guard let data, !data.isEmpty else { return }
        do {
            try data.write(to: resumeFile, options: .atomic)
            wroteResumeData = true
        } catch {
            // A retry can still restart cleanly if resume data cannot be saved.
        }
    }
    private func completeIfReady() {
        lock.lock()
        guard gate.isReady, let delegateResult, let c = continuation else { lock.unlock(); return }
        // If the transfer already produced a verified file, let the workflow
        // record that checkpoint before honoring a concurrent pause/cancel.
        let result: Result<URL, Error>
        if case .success = delegateResult {
            result = delegateResult
            try? FileManager.default.removeItem(at: resumeFile)
        } else {
            result = gate.cancellationRequested ? .failure(CancellationError()) : delegateResult
            if case .failure = finished { try? FileManager.default.removeItem(at: resumeFile) }
            else if !wroteResumeData { try? FileManager.default.removeItem(at: resumeFile) }
        }
        continuation = nil
        let session = self.session
        self.session = nil
        download = nil
        lock.unlock()
        c.resume(with: result)
        session?.finishTasksAndInvalidate()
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
        lock.lock()
        if case .failure = finished {
            // HTTP/size/policy failures must not preserve rejected response data.
            wroteResumeData = false
            try? FileManager.default.removeItem(at: resumeFile)
        } else if let error = error as NSError? {
            saveResumeDataLocked(error.userInfo[NSURLSessionDownloadTaskResumeData] as? Data)
        }
        delegateResult = finished ?? .failure(error ?? ToolkitError(.verification))
        gate.completeDelegate()
        lock.unlock()
        completeIfReady()
    }
}
