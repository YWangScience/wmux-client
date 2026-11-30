import Foundation
import Darwin

/// A scripted HTTP/1.1 server on 127.0.0.1 (the MockWebServer of the Kotlin tests): responses are
/// served in enqueue order, one per connection (`Connection: close`), requests are recorded.
final class MockServer: @unchecked Sendable {
    struct Response {
        var status: Int
        var body: String
        var contentType = "application/json"
        /// Send this many body bytes, wait `delay` seconds, then the rest.
        var throttleAfter: Int?
        var delay: Double = 0

        static func json(_ status: Int, _ body: String) -> Response { Response(status: status, body: body) }
        static func sse(_ body: String) -> Response { Response(status: 200, body: body, contentType: "text/event-stream") }
    }

    struct Request {
        var method: String
        var path: String
        var headers: [String: String]
        var body: Data
        func header(_ n: String) -> String? { headers[n.lowercased()] }
        var bodyText: String { String(decoding: body, as: UTF8.self) }
    }

    let port: Int
    private let fd: Int32
    private let lock = NSLock()
    private var queue: [Response] = []
    private var requests: [Request] = []
    private let sem = DispatchSemaphore(value: 0)
    private var stopped = false

    init() {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        listen(fd, 16)
        var out = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &out) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        port = Int(UInt16(bigEndian: out.sin_port))
        self.fd = fd
        let t = Thread { [self] in acceptLoop() }
        t.start()
    }

    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }

    func enqueue(_ r: Response) { lock.lock(); queue.append(r); lock.unlock() }

    /// Next recorded request (waits up to 5 s).
    func take() -> Request? {
        guard sem.wait(timeout: .now() + 5) == .success else { return nil }
        lock.lock(); defer { lock.unlock() }
        return requests.isEmpty ? nil : requests.removeFirst()
    }

    func shutdown() {
        lock.lock(); stopped = true; lock.unlock()
        close(fd)
    }

    private func acceptLoop() {
        while true {
            let c = accept(fd, nil, nil)
            if c < 0 {
                lock.lock(); let s = stopped; lock.unlock()
                if s { return } else { continue }
            }
            var one: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            Thread { [self] in serve(c) }.start()
        }
    }

    private func serve(_ c: Int32) {
        defer { close(c) }
        var buf = Data()
        var tmp = [UInt8](repeating: 0, count: 16384)
        var headerEnd: Range<Data.Index>?
        while headerEnd == nil {
            let n = recv(c, &tmp, tmp.count, 0)
            if n <= 0 { return }
            buf.append(contentsOf: tmp[0..<n])
            headerEnd = buf.range(of: Data("\r\n\r\n".utf8))
        }
        let head = String(decoding: buf[..<headerEnd!.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        var headers: [String: String] = [:]
        for l in lines {
            guard let i = l.firstIndex(of: ":") else { continue }
            headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        var body = Data(buf[headerEnd!.upperBound...])
        let want = Int(headers["content-length"] ?? "0") ?? 0
        while body.count < want {
            let n = recv(c, &tmp, tmp.count, 0)
            if n <= 0 { break }
            body.append(contentsOf: tmp[0..<n])
        }
        let req = Request(method: String(requestLine.first ?? ""), path: requestLine.count > 1 ? String(requestLine[1]) : "",
                          headers: headers, body: body)
        lock.lock()
        requests.append(req)
        let resp = queue.isEmpty ? Response.json(500, "{\"error\":\"no mock response\"}") : queue.removeFirst()
        lock.unlock()
        sem.signal()

        let bodyData = Data(resp.body.utf8)
        var h = "HTTP/1.1 \(resp.status) X\r\nContent-Type: \(resp.contentType)\r\nConnection: close\r\n"
        if resp.contentType != "text/event-stream" { h += "Content-Length: \(bodyData.count)\r\n" }
        h += "\r\n"
        write(c, Data(h.utf8))
        if let cut = resp.throttleAfter, cut < bodyData.count {
            write(c, bodyData.prefix(cut))
            Thread.sleep(forTimeInterval: resp.delay)
            write(c, bodyData.dropFirst(cut))
        } else {
            write(c, bodyData)
        }
    }

    private func write(_ c: Int32, _ d: Data) {
        d.withUnsafeBytes { p in
            var off = 0
            while off < d.count {
                let n = send(c, p.baseAddress! + off, d.count - off, 0)
                if n <= 0 { return }
                off += n
            }
        }
    }
}
