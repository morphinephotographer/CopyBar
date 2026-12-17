import Foundation
import Darwin

private final class ProcessControl: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    func launch(_ child: Process) throws {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled else { throw CancellationError() }
        process = child
        try child.run()
    }
    func cancel() {
        lock.lock(); cancelled = true; let child = process; lock.unlock()
        guard let child, child.isRunning else { return }
        child.interrupt()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if child.isRunning { child.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 4) {
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }
    }
}
struct ProcessOutput: Sendable { var data: Data; var status: Int32 }
enum ProcessRunner {
    // No shell expansion; each argument remains a single argv element.
    static func run(_ executable: URL, _ arguments: [String], directory: URL? = nil,
                    maxOutput: Int = 4 * 1024 * 1024,captureOutput:Bool=true, onLaunch: @escaping @Sendable () -> Void = {}, progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> ProcessOutput {
        let control = ProcessControl()
        let result: ProcessOutput = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let child = Process(); child.executableURL = executable; child.arguments = arguments; child.currentDirectoryURL = directory
                    var env = ProcessInfo.processInfo.environment
                    env["PATH"] = executable.deletingLastPathComponent().path + ":/usr/bin:/bin:/usr/sbin:/sbin"
                    env["LC_ALL"] = "en_US.UTF-8"
                    env["COPYFILE_DISABLE"] = "1"
                    // Disable configuration inherited from arbitrary tools/projects.
                    env.removeValue(forKey: "PYTHONPATH"); env.removeValue(forKey: "DYLD_INSERT_LIBRARIES")
                    child.environment = env
                    let out = Pipe(), err = Pipe(); child.standardOutput = out; child.standardError = err
                    child.standardInput = FileHandle.nullDevice
                    do {
                        try control.launch(child)
                        onLaunch()
                        let group = DispatchGroup()
                        let buffer = OutputBuffer(limit: maxOutput)
                        for (pipe, stdout) in [(out, true), (err, false)] {
                            group.enter()
                            DispatchQueue.global(qos: .utility).async {
                                defer { group.leave() }
                                var pending = Data()
                                while let data = try? pipe.fileHandleForReading.read(upToCount: 16384), !data.isEmpty {
                                    if stdout && captureOutput { buffer.append(data) }
                                    pending.append(data)
                                    while let newline = pending.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                                        let line = String(decoding: pending[..<newline], as: UTF8.self)
                                        pending.removeSubrange(...newline)
                                        progress(line)
                                    }
                                    if pending.count > 16384 { pending.removeAll(keepingCapacity: true) }
                                }
                                if !pending.isEmpty { progress(String(decoding: pending, as: UTF8.self)) }
                            }
                        }
                        child.waitUntilExit(); group.wait()
                        if buffer.overflow { continuation.resume(throwing: ToolkitError(.verification)) }
                        else { continuation.resume(returning: ProcessOutput(data: buffer.value, status: child.terminationStatus)) }
                    } catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { control.cancel() }
        try Task.checkCancellation()
        guard result.status == 0 else { throw ToolkitError(.processFailed) }
        return result
    }
}
private final class OutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()
    private var exceeded = false
    private let limit: Int
    init(limit: Int) { self.limit = limit }
    func append(_ data: Data) { lock.lock(); defer { lock.unlock() }; if bytes.count + data.count <= limit { bytes.append(data) } else { exceeded = true } }
    var value: Data { lock.lock(); defer { lock.unlock() }; return bytes }
    var overflow: Bool { lock.lock(); defer { lock.unlock() }; return exceeded }
}
