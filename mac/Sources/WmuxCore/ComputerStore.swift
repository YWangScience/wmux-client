import Foundation
import Security

/// How the app reaches a computer's wmux web server.
public enum Transport: Codable, Hashable, Sendable {
    /// Straight to the base URL (Tailscale serve `https://….ts.net`, or `http://100.x:7681`).
    case direct(baseURL: URL)
    /// System ssh + a local port forward to the daemon's loopback web port.
    case ssh(SSHTarget)

    private enum CodingKeys: String, CodingKey { case kind, baseURL, ssh }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? nil
        if kind == "ssh", let t = try? c.decode(SSHTarget.self, forKey: .ssh) {
            self = .ssh(t)
        } else if let u = try? c.decode(URL.self, forKey: .baseURL) {
            self = .direct(baseURL: u)
        } else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "unknown transport"))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .direct(let u):
            try c.encode("direct", forKey: .kind)
            try c.encode(u, forKey: .baseURL)
        case .ssh(let t):
            try c.encode("ssh", forKey: .kind)
            try c.encode(t, forKey: .ssh)
        }
    }
}

/// One paired wmux computer. The device token lives in the Keychain, not here.
public struct Computer: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var transport: Transport
    public var addedAt: Date

    public init(id: String = UUID().uuidString, name: String, transport: Transport, addedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.transport = transport
        self.addedAt = addedAt
    }

    private enum CodingKeys: String, CodingKey { case id, name, transport, addedAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? id
        transport = try c.decode(Transport.self, forKey: .transport)
        addedAt = (try? c.decodeIfPresent(Date.self, forKey: .addedAt)) ?? Date(timeIntervalSince1970: 0)
    }

    public var ssh: SSHTarget? { if case .ssh(let t) = transport { return t }; return nil }

    /// Short default name for a base URL: `mac.tail1234.ts.net` → `mac`.
    public static func defaultName(for baseURL: URL) -> String {
        let h = baseURL.host ?? baseURL.absoluteString
        return h.split(separator: ".").first.map(String.init) ?? h
    }
}

/// Generic-password Keychain items, one per computer (account = computer id).
public struct KeychainTokens: Sendable {
    public let service: String

    public init(service: String = "io.github.wmuxandroid.remote") { self.service = service }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public func get(_ account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    @discardableResult
    public func set(_ value: String?, for account: String) -> Bool {
        guard let v = value else { return delete(account) }
        let data = Data(v.utf8)
        let upd = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if upd == errSecSuccess { return true }
        var add = query(account)
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "wmux Remote device token"
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    public func delete(_ account: String) -> Bool {
        let s = SecItemDelete(query(account) as CFDictionary)
        return s == errSecSuccess || s == errSecItemNotFound
    }
}

/// Device tokens in `tokens.json` next to `computers.json`, mode 0600 (readable by this user only,
/// like `~/.ssh` keys).
///
/// Not the Keychain: a Keychain item's access list trusts the exact code signature that created it,
/// and this app is ad-hoc signed, so every update (a new signature) made macOS ask for the login
/// password again before the token could be read. Tokens written by earlier versions are migrated
/// out of the Keychain on first read.
public final class FileTokens: @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()

    public init(url: URL) { self.url = url }

    private func load() -> [String: String] {
        guard let d = try? Data(contentsOf: url),
              let m = try? JSONDecoder().decode([String: String].self, from: d) else { return [:] }
        return m
    }

    private func save(_ m: [String: String]) {
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let d = try? JSONEncoder().encode(m) else { return }
        // Write a private temp file, then move it over the old one (atomic, never world-readable).
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".tokens.\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: tmp.path, contents: d, attributes: [.posixPermissions: 0o600]) else { return }
        if fm.fileExists(atPath: url.path) {
            _ = try? fm.replaceItemAt(url, withItemAt: tmp)
        } else {
            try? fm.moveItem(at: tmp, to: url)
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public func get(_ id: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return load()[id]
    }

    public func set(_ token: String?, for id: String) {
        lock.lock(); defer { lock.unlock() }
        var m = load()
        if let token, !token.isEmpty { m[id] = token } else { m.removeValue(forKey: id) }
        save(m)
    }
}

/// Computers (JSON in `~/Library/Application Support/wmux Remote/computers.json`), their device
/// tokens (`tokens.json`, see [FileTokens]) and per-computer local state (pane order, pane aliases,
/// font size).
/// Thread-safe; posts `ComputerStore.didChange` after every write.
public final class ComputerStore: @unchecked Sendable {
    public static let didChange = Notification.Name("WmuxCore.ComputerStore.didChange")

    /// Per-computer local state.
    public struct Settings: Codable, Hashable, Sendable {
        public var paneOrder: PaneOrder?
        public var aliases: [String: String]?
        public var fontSize: Double?
        public var eventsCursor: String?
        public init() {}
    }

    private struct FileModel: Codable {
        var version = 1
        var computers: [Computer] = []
        var settings: [String: Settings] = [:]
        var fontSize: Double?
        var lastOpenedId: String?

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
            // A single unreadable computer must not lose the others.
            if let raw = try? c.decodeIfPresent([JSONValue].self, forKey: .computers) {
                let dec = JSONDecoder()
                dec.dateDecodingStrategy = .iso8601
                computers = raw.compactMap { v in
                    (try? JSONEncoder().encode(v)).flatMap { try? dec.decode(Computer.self, from: $0) }
                }
            }
            settings = (try? c.decodeIfPresent([String: Settings].self, forKey: .settings)) ?? [:]
            fontSize = try? c.decodeIfPresent(Double.self, forKey: .fontSize)
            lastOpenedId = try? c.decodeIfPresent(String.self, forKey: .lastOpenedId)
        }
    }

    public let fileURL: URL
    /// Only read, to migrate tokens stored by earlier versions.
    public let keychain: KeychainTokens
    public let tokens: FileTokens
    private let lock = NSLock()
    private var model: FileModel

    /// - Parameters:
    ///   - directory: defaults to `~/Library/Application Support/wmux Remote`.
    ///   - keychainService: Keychain service name for the device tokens.
    public init(directory: URL? = nil, keychainService: String = "io.github.wmuxandroid.remote") {
        let dir = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("wmux Remote", isDirectory: true)
        fileURL = dir.appendingPathComponent("computers.json")
        keychain = KeychainTokens(service: keychainService)
        tokens = FileTokens(url: dir.appendingPathComponent("tokens.json"))
        model = Self.load(fileURL)
    }

    private static func load(_ url: URL) -> FileModel {
        guard let d = try? Data(contentsOf: url) else { return FileModel() }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode(FileModel.self, from: d)) ?? FileModel()
    }

    private func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try enc.encode(model).write(to: fileURL, options: [.atomic])
        } catch {
            NSLog("wmux Remote: could not save %@: %@", fileURL.path, String(describing: error))
        }
    }

    private func mutate(_ f: (inout FileModel) -> Void) {
        lock.lock()
        f(&model)
        save()
        lock.unlock()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    private func read<T>(_ f: (FileModel) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return f(model)
    }

    // MARK: computers

    public func list() -> [Computer] { read { $0.computers } }
    public var computers: [Computer] { list() }

    public func computer(_ id: String) -> Computer? { read { $0.computers.first { $0.id == id } } }

    /// Add, or replace the computer with the same id.
    public func add(_ c: Computer) {
        mutate { m in
            if let i = m.computers.firstIndex(where: { $0.id == c.id }) { m.computers[i] = c } else { m.computers.append(c) }
        }
    }

    /// Replace the computer with the same id (no-op when unknown).
    public func update(_ c: Computer) {
        mutate { m in
            if let i = m.computers.firstIndex(where: { $0.id == c.id }) { m.computers[i] = c }
        }
    }

    /// Remove the computer, its token and its local state.
    public func remove(_ id: String) {
        // Only the file: touching a legacy Keychain item can raise a password prompt, and computer
        // ids are never reused, so a leftover legacy item is never read again.
        tokens.set(nil, for: id)
        mutate { m in
            m.computers.removeAll { $0.id == id }
            m.settings.removeValue(forKey: id)
            if m.lastOpenedId == id { m.lastOpenedId = nil }
        }
    }

    /// Move a computer to a new position in the list.
    public func move(_ id: String, to index: Int) {
        mutate { m in
            guard let i = m.computers.firstIndex(where: { $0.id == id }) else { return }
            let c = m.computers.remove(at: i)
            m.computers.insert(c, at: max(0, min(index, m.computers.count)))
        }
    }

    /// The computer opened most recently (reopened on launch).
    public var lastOpenedId: String? {
        get { read { m in m.lastOpenedId.flatMap { id in m.computers.contains { $0.id == id } ? id : nil } } }
        set { mutate { $0.lastOpenedId = newValue } }
    }

    // MARK: tokens (tokens.json; Keychain only as a one-time migration source)

    public func token(for id: String) -> String? {
        if let t = tokens.get(id) { return t }
        // Written by an earlier version: move it to the file (this read may be the last Keychain
        // prompt), and from then on never touch the Keychain for this computer again.
        guard let legacy = keychain.get(id) else { return nil }
        tokens.set(legacy, for: id)
        return legacy
    }
    public func hasToken(_ id: String) -> Bool { token(for: id) != nil }

    /// Store (or with nil, forget) the device token.
    public func setToken(_ token: String?, for id: String) {
        tokens.set(token, for: id)
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// Base URL + token for a direct computer (SSH computers get their URL from the tunnel).
    public func endpoint(for id: String) -> ServerEndpoint? {
        guard let c = computer(id), case .direct(let u) = c.transport else { return nil }
        return ServerEndpoint(baseURL: u, token: token(for: id))
    }

    // MARK: per-computer local state

    public func settings(for id: String) -> Settings { read { $0.settings[id] ?? Settings() } }

    private func edit(_ id: String, _ f: (inout Settings) -> Void) {
        mutate { m in
            var s = m.settings[id] ?? Settings()
            f(&s)
            m.settings[id] = s
        }
    }

    /// Local Fleet order for a computer.
    public func paneOrder(for id: String) -> PaneOrder { settings(for: id).paneOrder ?? PaneOrder() }
    public func setPaneOrder(_ o: PaneOrder, for id: String) { edit(id) { $0.paneOrder = o.isEmpty ? nil : o } }

    /// Local pane names (session id → alias), shown instead of the daemon's name.
    public func aliases(for id: String) -> [String: String] { settings(for: id).aliases ?? [:] }
    public func setAliases(_ a: [String: String], for id: String) { edit(id) { $0.aliases = a.isEmpty ? nil : a } }

    /// Set (or with nil / blank, clear) one pane's alias.
    public func setAlias(_ alias: String?, sessionId: String, for id: String) {
        edit(id) { s in
            var a = s.aliases ?? [:]
            let clean = alias.map(sanitizePaneName) ?? ""
            if clean.isEmpty { a.removeValue(forKey: sessionId) } else { a[sessionId] = clean }
            s.aliases = a.isEmpty ? nil : a
        }
    }

    /// Terminal font size (px) chosen for one computer; nil = use the global `fontSize`.
    public func fontSize(for id: String) -> Double? { settings(for: id).fontSize }
    public func setFontSize(_ px: Double?, for id: String) { edit(id) { $0.fontSize = px } }

    /// Global terminal font size (px); 0 when never set.
    public var fontSize: Double {
        get { read { $0.fontSize ?? 0 } }
        set { mutate { $0.fontSize = newValue > 0 ? newValue : nil } }
    }

    /// Persisted `/api/events` cursor, to resume after a relaunch.
    public func eventsCursor(for id: String) -> String? { settings(for: id).eventsCursor }
    public func setEventsCursor(_ c: String?, for id: String) {
        lock.lock()
        let same = model.settings[id]?.eventsCursor == c
        lock.unlock()
        if !same { edit(id) { $0.eventsCursor = c } }
    }
}
