import Foundation

/// Builds one `POST /api/input` body from the typed chunks queued while the previous POST was in
/// flight, so fast typing over a slow link costs one round trip per burst instead of one per key.
/// Port of the Android `InputCoalescer`:
/// - order is kept; chunks are concatenated front to back;
/// - a chunk that is exactly one Esc (`\u{1b}`) or one Ctrl-C (`\u{03}`) always goes alone: the
///   daemon lets exactly those two bodies through while a plan dialog holds the pane (contract §6),
///   and glued to other keys they would be refused with them;
/// - a body never grows past `maxBytes` (the daemon's input limit), unless one chunk alone is bigger.
/// A refused body (409) is dropped by the caller; later chunks are never merged into it.
public enum InputCoalescer {
    /// The daemon's request limit for `/api/input` (64 KiB).
    public static let maxBodyBytes = 64 * 1024

    /// Removes and returns the next body from the head of `queue`; nil when it is empty.
    public static func takeBatch(_ queue: inout [Data], maxBytes: Int = maxBodyBytes) -> Data? {
        guard !queue.isEmpty else { return nil }
        let first = queue.removeFirst()
        if isLoneCancel(first) { return first }
        var out = first
        while let next = queue.first, !isLoneCancel(next), out.count + next.count <= maxBytes {
            out.append(next)
            queue.removeFirst()
        }
        return out
    }

    public static func isLoneCancel(_ d: Data) -> Bool { d.count == 1 && (d.first == 0x1b || d.first == 0x03) }
}
