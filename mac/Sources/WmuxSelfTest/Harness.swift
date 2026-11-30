import Foundation

/// Minimal test harness (no XCTest with Command Line Tools).
final class Harness: @unchecked Sendable {
    static let shared = Harness()
    private let lock = NSLock()
    private(set) var passed = 0
    private(set) var failed: [String] = []
    private(set) var skipped: [String] = []
    var section = ""

    func begin(_ name: String) {
        section = name
        print("── \(name)")
    }

    func check(_ cond: Bool, _ what: @autoclosure () -> String = "check", file: StaticString = #fileID, line: UInt = #line) {
        lock.lock(); defer { lock.unlock() }
        if cond {
            passed += 1
        } else {
            let msg = "[\(section)] \(what()) (\(file):\(line))"
            failed.append(msg)
            print("  FAIL \(msg)")
        }
    }

    func eq<T: Equatable>(_ a: T, _ b: T, _ what: @autoclosure () -> String = "", file: StaticString = #fileID, line: UInt = #line) {
        check(a == b, "\(what()) expected \(String(describing: b)), got \(String(describing: a))", file: file, line: line)
    }

    func skip(_ what: String) {
        lock.lock(); skipped.append("[\(section)] \(what)"); lock.unlock()
        print("  SKIP \(what)")
    }

    /// Run `body`; a thrown error is a failure.
    func run(_ what: String, file: StaticString = #fileID, line: UInt = #line, _ body: () async throws -> Void) async {
        do { try await body() } catch { check(false, "\(what) threw \(error)", file: file, line: line) }
    }

    /// Expect `body` to throw an error matching `match`.
    func expectThrow<T>(_ what: String, file: StaticString = #fileID, line: UInt = #line,
                        _ body: () async throws -> T, _ match: (Error) -> Bool) async {
        do {
            _ = try await body()
            check(false, "\(what): expected an error", file: file, line: line)
        } catch {
            check(match(error), "\(what): unexpected error \(error)", file: file, line: line)
        }
    }
}

let T = Harness.shared

/// Run with a deadline; nil on timeout.
func withDeadline<R: Sendable>(_ seconds: Double, _ body: @escaping @Sendable () async throws -> R) async throws -> R? {
    try await withThrowingTaskGroup(of: R?.self) { g in
        g.addTask { try await body() }
        g.addTask { try await Task.sleep(nanoseconds: UInt64(seconds * 1e9)); return nil }
        let first = try await g.next()!
        g.cancelAll()
        return first
    }
}

/// Collect up to `max` elements (or until the stream ends / deadline passes).
func collect<E: Sendable>(_ stream: AsyncStream<E>, max: Int = .max, seconds: Double = 10,
                          until stop: @escaping @Sendable (E) -> Bool = { _ in false }) async -> [E] {
    let box = Box<[E]>([])
    _ = try? await withDeadline(seconds) {
        for await e in stream {
            box.mutate { $0.append(e) }
            if box.value.count >= max || stop(e) { break }
        }
        return true
    }
    return box.value
}

final class Box<V>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: V
    init(_ v: V) { self.v = v }
    var value: V { lock.lock(); defer { lock.unlock() }; return v }
    func mutate(_ f: (inout V) -> Void) { lock.lock(); f(&v); lock.unlock() }
}
