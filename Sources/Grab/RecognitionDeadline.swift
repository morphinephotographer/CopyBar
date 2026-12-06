import Foundation

struct RecognitionTimeout: Error {}

/// A system recognition request may ignore task cancellation. Resume its caller
/// on timeout/cancel without waiting for that request to return; discard late results.
private final class RecognitionCompletion<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var result: Result<Value, Error>?
    private var continuation: CheckedContinuation<Value, Error>?
    private var tasks: [Task<Void, Never>] = []

    func install(_ continuation: CheckedContinuation<Value, Error>) {
        lock.lock()
        if let result {
            lock.unlock()
            continuation.resume(with: result)
        } else {
            self.continuation = continuation
            lock.unlock()
        }
    }

    func track(_ task: Task<Void, Never>) {
        lock.lock()
        if finished { lock.unlock(); task.cancel() }
        else { tasks.append(task); lock.unlock() }
    }

    func finish(_ result: Result<Value, Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        self.result = result
        let continuation = self.continuation
        self.continuation = nil
        let tasks = self.tasks
        self.tasks.removeAll()
        lock.unlock()
        tasks.forEach { $0.cancel() }
        continuation?.resume(with: result)
    }
}

func withRecognitionDeadline<Value>(seconds: Double,
    operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
    let completion = RecognitionCompletion<Value>()
    return try await withTaskCancellationHandler {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            completion.install(continuation)
            completion.track(Task {
                do {
                    try Task.checkCancellation()
                    let value = try await operation()
                    try Task.checkCancellation()
                    completion.finish(.success(value))
                } catch { completion.finish(.failure(error)) }
            })
            completion.track(Task {
                do {
                    try await Task.sleep(for: .seconds(seconds))
                    completion.finish(.failure(RecognitionTimeout()))
                } catch { /* Finished or cancelled before the deadline. */ }
            })
        }
    } onCancel: { completion.finish(.failure(CancellationError())) }
}
