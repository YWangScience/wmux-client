import Foundation

/// What the desktop's "Pair a phone…" QR encodes, and what a user may type by hand:
/// `https://my-mac.tail1234.ts.net/pair?code=ABCD2345` (origin = base URL, code redeemed with
/// `GET /api/pair?code=`). The "connect another computer" link (`/pair#wmux-desktop-code=…`)
/// pairs a *computer*, not a client device; it is refused.
public enum PairLink {
    /// Server alphabet: base-32 without the ambiguous 0/O/1/I glyphs.
    public static let codePattern = "^[A-HJ-NP-Z2-9]{8}$"
    public static let desktopFragmentKey = "wmux-desktop-code"

    public enum Parsed: Hashable, Sendable {
        /// `baseURL` is nil when only a bare code was given.
        case client(baseURL: URL?, code: String?)
        /// A link meant for another wmux desktop app.
        case computerLink
        case invalid
    }

    public static func isValidCode(_ c: String) -> Bool {
        c.range(of: codePattern, options: .regularExpression) != nil
    }

    /// Normalise a typed code: trim, drop spaces/dashes, uppercase. Nil if it isn't a valid code.
    public static func normalizeCode(_ input: String) -> String? {
        let c = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "").uppercased()
        return isValidCode(c) ? c : nil
    }

    /// Filter as-you-type: uppercase, keep only alphabet chars, max 8.
    public static func filterCodeInput(_ input: String) -> String {
        String(input.uppercased().filter { c in
            guard let a = c.asciiValue else { return false }
            let ok = (a >= 65 && a <= 90) || (a >= 50 && a <= 57)
            return ok && c != "O" && c != "I"
        }.prefix(8))
    }

    public static func parse(_ raw: String) -> Parsed {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return .invalid }
        if let c = normalizeCode(text) { return .client(baseURL: nil, code: c) }
        guard let comps = URLComponents(string: text.contains("://") ? text : "https://" + text),
              let scheme = comps.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = comps.host, !host.isEmpty else { return .invalid }
        if let f = comps.percentEncodedFragment, f.contains(desktopFragmentKey + "=") { return .computerLink }
        var origin = "\(scheme)://"
        origin += (host.contains(":") && !host.hasPrefix("[")) ? "[\(host)]" : host.lowercased()
        if let p = comps.port { origin += ":\(p)" }
        guard let base = URL(string: origin) else { return .invalid }
        let code = comps.queryItems?.first(where: { $0.name == "code" })?.value.flatMap(normalizeCode)
        return .client(baseURL: base, code: code)
    }
}

/// QR/link → (base URL, code), only when both are present and the link is a client pairing link.
public func parsePairLink(_ text: String) -> (baseURL: URL, code: String)? {
    if case .client(let u?, let c?) = PairLink.parse(text) { return (u, c) }
    return nil
}
