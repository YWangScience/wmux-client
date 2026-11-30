import Foundation

/// Result of a finished child process.
public struct ProcessOutput: Hashable, Sendable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String
    /// True when the process was killed because it ran past its timeout.
    public var timedOut: Bool

    public init(exitCode: Int32, stdout: String, stderr: String, timedOut: Bool = false) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }
}

/// Thread-safe byte sink for a pipe.
final class PipeCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buf = Data()
    private let limit: Int

    init(limit: Int = 1 << 20) { self.limit = limit }

    func append(_ d: Data) {
        lock.lock()
        if buf.count < limit { buf.append(d.prefix(limit - buf.count)) }
        lock.unlock()
    }

    var data: Data { lock.lock(); defer { lock.unlock() }; return buf }
    var text: String { String(decoding: data, as: UTF8.self) }
}

enum ProcessRunner {
    /// Run `executable` with `arguments` (no shell involved), feed `stdin`, collect output.
    /// The child is terminated on timeout or when the calling task is cancelled.
    static func run(_ executable: String, _ arguments: [String], stdin: Data? = nil,
                    timeout: TimeInterval, environment: [String: String]? = nil) async throws -> ProcessOutput {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        if let env = environment { p.environment = env }
        let outPipe = Pipe(), errPipe = Pipe(), inPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        p.standardInput = stdin == nil ? FileHandle.nullDevice : inPipe
        let out = PipeCollector(), err = PipeCollector()
        let group = DispatchGroup()
        for (pipe, sink) in [(outPipe, out), (errPipe, err)] {
            group.enter()
            pipe.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                if d.isEmpty {
                    h.readabilityHandler = nil
                    group.leave()
                } else {
                    sink.append(d)
                }
            }
        }
        let timedOut = Flag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<ProcessOutput, Error>) in
                p.terminationHandler = { proc in
                    // Wait for both pipes to drain (EOF) before reporting.
                    DispatchQueue.global().async {
                        _ = group.wait(timeout: .now() + 5)
                        cont.resume(returning: ProcessOutput(exitCode: proc.terminationStatus, stdout: out.text,
                                                             stderr: err.text, timedOut: timedOut.value))
                    }
                }
                do {
                    try p.run()
                } catch {
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    cont.resume(throwing: error)
                    return
                }
                if let input = stdin {
                    DispatchQueue.global().async {
                        let h = inPipe.fileHandleForWriting
                        try? h.write(contentsOf: input)
                        try? h.close()
                    }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    if p.isRunning {
                        timedOut.set()
                        p.terminate()
                    }
                }
            }
        } onCancel: {
            if p.isRunning { p.terminate() }
        }
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var v = false
    func set() { lock.lock(); v = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return v }
}
