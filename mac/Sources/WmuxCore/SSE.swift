import Foundation

/// One dispatched Server-Sent Event. `id` is the last-event-ID buffer at dispatch time;
/// `hasOwnId` is true when this event itself carried an `id:` line.
public struct SSEEvent: Hashable, Sendable {
    public var event: String
    public var data: String
    public var id: String?
    public var hasOwnId: Bool

    public init(event: String, data: String, id: String? = nil, hasOwnId: Bool = false) {
        self.event = event
        self.data = data
        self.id = id
        self.hasOwnId = hasOwnId
    }
}

/// Line-oriented SSE parser (WHATWG EventSource rules). `feedLine` takes lines without their
/// terminator; `feed` / `feedBytes` take raw chunks and split on CR, LF and CRLF (a CRLF split
/// across chunks is one terminator). Comments (`: ping`) are ignored. One per connection.
public final class SSEParser {
    public private(set) var lastEventId: String?
    /// Server-suggested reconnection delay (`retry:`), if any.
    public private(set) var retryMs: Int?

    private var eventType: String?
    private var data = ""
    private var hasData = false
    private var ownId = false
    private var line: [UInt8] = []
    private var skipLF = false

    public init(lastEventId: String? = nil) {
        self.lastEventId = lastEventId
    }

    public func feedLine(_ raw: String) -> SSEEvent? {
        let l = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
        if l.isEmpty { return dispatch() }
        if l.hasPrefix(":") { return nil }
        let field: Substring
        var value: Substring
        if let colon = l.firstIndex(of: ":") {
            field = l[..<colon]
            value = l[l.index(after: colon)...]
            if value.hasPrefix(" ") { value = value.dropFirst() }
        } else {
            field = Substring(l)
            value = ""
        }
        switch field {
        case "event": eventType = String(value)
        case "data":
            if hasData { data += "\n" }
            data += value
            hasData = true
        case "id":
            if !value.contains("\u{0}") {
                lastEventId = String(value)
                ownId = true
            }
        case "retry":
            if let n = Int(value) { retryMs = n }
        default: break
        }
        return nil
    }

    /// Feed one byte of the stream; returns an event when a line completes one.
    @inline(__always)
    public func feedByte(_ b: UInt8) -> SSEEvent? {
        if skipLF {
            skipLF = false
            if b == 0x0A { return nil }
        }
        if b == 0x0A || b == 0x0D {
            if b == 0x0D { skipLF = true }
            let text = String(decoding: line, as: UTF8.self)
            line.removeAll(keepingCapacity: true)
            return feedLine(text)
        }
        line.append(b)
        return nil
    }

    /// Feed a chunk of bytes possibly containing several lines; returns every completed event.
    public func feedBytes<S: Sequence>(_ bytes: S) -> [SSEEvent] where S.Element == UInt8 {
        var out: [SSEEvent] = []
        for b in bytes { if let e = feedByte(b) { out.append(e) } }
        return out
    }

    /// Feed a chunk of text possibly containing several lines; returns every completed event.
    public func feed(_ text: String) -> [SSEEvent] { feedBytes(text.utf8) }

    private func dispatch() -> SSEEvent? {
        let type = eventType
        eventType = nil
        let hadOwnId = ownId
        ownId = false
        guard hasData else {
            data = ""
            return nil
        }
        let ev = SSEEvent(event: (type?.isEmpty ?? true) ? "message" : type!, data: data, id: lastEventId, hasOwnId: hadOwnId)
        data = ""
        hasData = false
        return ev
    }
}

/// What one SSE connection attempt produced.
enum SSESignal {
    /// 2xx received: the stream is live even before the first event.
    case open
    case frame(SSEEvent)
    /// Non-2xx: the parsed error. The connection is over.
    case httpError(WmuxAPIError)
    /// Server closed the body cleanly.
    case ended
    /// Network failure / idle timeout.
    case failed(Error)
}

/// Open one SSE connection and deliver its signals to `onSignal` (return false to stop reading).
/// Returns after `.httpError`, `.ended` or `.failed`, or when `onSignal` returned false.
/// Cancelling the calling task cancels the HTTP request (and so closes the connection).
func sseConnect(_ session: URLSession, _ request: URLRequest, _ onSignal: (SSESignal) -> Bool) async {
    var dataTask: URLSessionDataTask?
    do {
        let (bytes, response) = try await session.bytes(for: request)
        let task = bytes.task
        dataTask = task
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if !(200..<300).contains(status) {
            var body = Data()
            for try await b in bytes {
                body.append(b)
                if body.count > 64 * 1024 { break }
            }
            task.cancel()
            _ = onSignal(.httpError(WmuxAPIError.from(status: status, data: body)))
            return
        }
        guard onSignal(.open) else { task.cancel(); return }
        let parser = SSEParser()
        try await withTaskCancellationHandler {
            for try await b in bytes {
                if let ev = parser.feedByte(b), !onSignal(.frame(ev)) {
                    task.cancel()
                    return
                }
            }
        } onCancel: {
            task.cancel()
        }
        if Task.isCancelled { return }
        _ = onSignal(.ended)
    } catch {
        dataTask?.cancel()
        if Task.isCancelled { return }
        _ = onSignal(.failed(error))
    }
}

/// Exponential backoff with ±20% jitter: 0.5 s, 1 s, 2 s, 4 s, 8 s, capped at `capMs`.
public func backoffMs(attempt: Int, capMs: Int = 10_000) -> Int {
    let base = min(500 << max(0, min(attempt, 10)), capMs)
    let jitter = Int(Double(base) * 0.2 * (Double.random(in: 0..<1) * 2 - 1))
    return max(250, min(capMs, base + jitter))
}
