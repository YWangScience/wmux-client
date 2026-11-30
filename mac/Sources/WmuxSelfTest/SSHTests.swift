import Foundation
import WmuxCore

struct FakeExec: RemoteExec {
    let calls = Box<[String]>([])
    let reply: @Sendable (String) -> ProcessOutput
    func exec(_ command: String, stdin: Data?, timeout: TimeInterval) async throws -> ProcessOutput {
        calls.mutate { $0.append(command) }
        return reply(command)
    }
}

func isSSH(_ e: Error, _ f: (SSHError) -> Bool) -> Bool { (e as? SSHError).map(f) ?? false }

func testRemoteWmux() async {
    T.begin("device names")
    for ok in ["OPPO-Pad-Mini", "pad", "a", "Pad_Mini.2", String(repeating: "x", count: 48), "9lives"] {
        T.check(DeviceNames.isValid(ok), "valid: \(ok)")
    }
    for bad in ["", "-rf", ".hidden", "a b", "a;b", "a&&b", "$(id)", "`id`", "a|b", "a'b", "a\"b", "a\nb",
                String(repeating: "x", count: 49), "패드", "a/b", "a\\b", "%OS%", "a>b", "a*b"] {
        T.check(!DeviceNames.isValid(bad), "invalid: \(bad)")
    }
    T.eq(DeviceNames.sanitize("OPPO Pad Mini"), "OPPO-Pad-Mini")
    T.eq(DeviceNames.sanitize("--rf"), "rf")
    T.eq(DeviceNames.sanitize("패드"), "mac")
    T.eq(DeviceNames.sanitize("a; b"), "a-b")
    T.eq(DeviceNames.sanitize("Yu's MacBook Pro"), "Yu-s-MacBook-Pro")
    T.check(DeviceNames.isValid(DeviceNames.sanitize(String(repeating: "x", count: 100))))
    T.check(DeviceNames.isValid(DeviceNames.defaultForThisMac), "this Mac's default name is valid")

    T.begin("remote wmux")
    do {
        let fake = FakeExec { _ in ProcessOutput(exitCode: 0, stdout: "", stderr: "") }
        await T.expectThrow("invalid name", { try await RemoteWmux(exec: fake).pair(.posix, deviceName: "x; rm -rf ~") }) {
            isSSH($0) { if case .invalidInput = $0 { return true }; return false }
        }
        T.eq(fake.calls.value.count, 0, "nothing ran for an invalid name")
    }
    T.eq(RemoteWmux.classifyShell(":OS %OS%\n"), .posix)
    T.eq(RemoteWmux.classifyShell("zsh:1: unrecognized modifier `O'\n"), .posix)
    T.eq(RemoteWmux.classifyShell("$env:OS Windows_NT\r\n"), .cmd)
    T.eq(RemoteWmux.classifyShell("Windows_NT\r\n%OS%\r\n"), .powershell)
    let cmd = RemoteWmux.cmdLine("web pair --name Pad --json")
    T.check(cmd.hasPrefix("if exist \"%LOCALAPPDATA%\\wmux\\bin\\wmux.cmd\""), "cmd line prefix")
    T.check(cmd.hasSuffix("else (wmux web pair --name Pad --json)"), "cmd line suffix")
    let ps = RemoteWmux.powershellLine("daemon status --json")
    T.check(ps.contains("Join-Path $env:LOCALAPPDATA 'wmux\\bin\\wmux.cmd'"), "ps join-path")
    T.check(ps.contains("& $w daemon status --json"), "ps invocation")
    let p = RemoteWmux.parsePair("note: something {not json}\n{\n  \"code\": \"ABCD2345\",\n  \"expiresAt\": 1700000000000,\n  \"port\": 7681,\n  \"allowInput\": true\n}\n")
    T.eq(p?.code, "ABCD2345"); T.eq(p?.port, 7681); T.eq(p?.allowInput, true); T.eq(p?.expiresAt, 1_700_000_000_000)
    T.check(RemoteWmux.parsePair(#"{"code":"ABCD1234","port":7681}"#) == nil, "bad code alphabet")
    T.check(RemoteWmux.parsePair(#"{"code":"ABCD2345","port":70000}"#) == nil, "bad port")
    T.check(RemoteWmux.parsePair(#"{"ok":false,"error":"x"}"#) == nil, "refusal is not a pair")
    T.check(RemoteWmux.parsePair("garbage") == nil, "garbage")
    func st(_ s: String) -> DaemonStatus { RemoteWmux.parseStatus(RemoteWmux.lastJSONObject(s)!) }
    T.check((try? RemoteWmux.checkServing(st(#"{"running":true,"web":{"running":true,"port":7681,"allowInput":false}}"#))) != nil, "serving")
    func gate(_ s: String, _ m: (SSHError) -> Bool, _ what: String) {
        do { try RemoteWmux.checkServing(st(s)); T.check(false, "\(what): expected error") } catch { T.check(isSSH(error, m), "\(what): \(error)") }
    }
    gate(#"{"ok":false,"running":false,"error":"ENOENT"}"#, { if case .webNotRunning = $0 { return true }; return false }, "daemon down")
    gate(#"{"running":true,"web":{"running":false}}"#, { if case .webNotRunning = $0 { return true }; return false }, "web down")
    gate(#"{"running":true,"version":"3.0.0"}"#, { $0 == .pairUnsupported }, "old CLI")
    T.eq(RemoteWmux.classifyPairRefusal("another pairing is in progress — cancel it first"), .pairBusy)
    if case .webNotRunning = RemoteWmux.classifyPairRefusal("wmux web is not running — start it first with `wmux web`") {} else { T.check(false, "refusal: not running") }
    if case .insecureTransport(let m) = RemoteWmux.classifyPairRefusal("refusing to mint a device credential: this server is bound to 0.0.0.0 over plain HTTP") {
        T.check(m.hasPrefix("refusing to mint"), "insecure message kept")
    } else { T.check(false, "refusal: insecure") }
    if case .commandFailed = RemoteWmux.classifyPairRefusal("pairing is unavailable — the device roster could not be loaded") {} else { T.check(false, "refusal: other") }
    T.check(RemoteWmux.looksNotFound(ProcessOutput(exitCode: 127, stdout: "wmux-not-found\n", stderr: "")))
    T.check(RemoteWmux.looksNotFound(ProcessOutput(exitCode: 9009, stdout: "", stderr: "'wmux' is not recognized as an internal or external command")))
    T.check(RemoteWmux.looksNotFound(ProcessOutput(exitCode: 1, stdout: "", stderr: "wmux : The term 'wmux' is not recognized as the name of a cmdlet")))
    T.check(!RemoteWmux.looksNotFound(ProcessOutput(exitCode: 1, stdout: "{\"ok\":false}", stderr: "")))

    // Full pair flow over a scripted exec: probe → status → pair.
    do {
        let fake = FakeExec { cmd in
            if cmd == RemoteWmux.probeCommand { return ProcessOutput(exitCode: 0, stdout: ":OS %OS%\n", stderr: "") }
            if cmd == "sh -s -- status" { return ProcessOutput(exitCode: 0, stdout: #"{"running":true,"web":{"running":true,"port":7681,"allowInput":true}}"#, stderr: "") }
            if cmd == "sh -s -- pair Office-Mac" { return ProcessOutput(exitCode: 0, stdout: #"{"code":"ABCD2345","expiresAt":1,"port":7681,"allowInput":true}"#, stderr: "") }
            return ProcessOutput(exitCode: 2, stdout: "bad-mode", stderr: "")
        }
        let r = RemoteWmux(exec: fake)
        await T.run("scripted pair") {
            let shell = try await r.detectShell()
            T.eq(shell, .posix)
            let pr = try await r.pair(shell, deviceName: "Office-Mac")
            T.eq(pr.code, "ABCD2345"); T.eq(pr.port, 7681)
        }
        T.eq(fake.calls.value, [RemoteWmux.probeCommand, "sh -s -- status", "sh -s -- pair Office-Mac"])
        let nf = FakeExec { _ in ProcessOutput(exitCode: 127, stdout: "wmux-not-found\n", stderr: "") }
        await T.expectThrow("not found", { try await RemoteWmux(exec: nf).status(.posix) }) { isSSH($0) { $0 == .wmuxNotFound } }
        let busy = FakeExec { cmd in
            cmd.hasSuffix("status")
                ? ProcessOutput(exitCode: 0, stdout: #"{"running":true,"web":{"running":true,"port":7681}}"#, stderr: "")
                : ProcessOutput(exitCode: 1, stdout: #"{"ok":false,"error":"another pairing is in progress"}"#, stderr: "")
        }
        await T.expectThrow("busy", { try await RemoteWmux(exec: busy).pair(.posix, deviceName: "m") }) { isSSH($0) { $0 == .pairBusy } }
    }

    // The real POSIX script under /bin/sh against a fake ~/.wmux/runtime/current.
    do {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("wmux-home-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let rt = home.appendingPathComponent(".wmux/runtime/current")
        try? FileManager.default.createDirectory(at: rt.appendingPathComponent("node/bin"), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: rt.appendingPathComponent("resources/cli-bundle"), withIntermediateDirectories: true)
        try? "// cli".write(to: rt.appendingPathComponent("resources/cli-bundle/index.js"), atomically: true, encoding: .utf8)
        let node = rt.appendingPathComponent("node/bin/node")
        try? "#!/bin/sh\nprintf 'node:%s|' \"$@\"\n".write(to: node, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: node.path)
        func runScript(_ args: [String]) async -> String {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-s", "--"] + args
            p.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
            let out = Pipe(), inp = Pipe()
            p.standardOutput = out; p.standardError = out; p.standardInput = inp
            try? p.run()
            try? inp.fileHandleForWriting.write(contentsOf: Data(RemoteWmux.posixScript.utf8))
            try? inp.fileHandleForWriting.close()
            let d = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return String(decoding: d, as: UTF8.self)
        }
        let rtPath = home.path + "/.wmux/runtime/current"
        T.eq(await runScript(["pair", "OPPO-Pad-Mini"]),
             "node:\(rtPath)/resources/cli-bundle/index.js|node:web|node:pair|node:--name|node:OPPO-Pad-Mini|node:--json|")
        let s = await runScript(["status"])
        T.check(s.hasSuffix("node:daemon|node:status|node:--json|"), "status via script: \(s)")
        try? FileManager.default.removeItem(at: rt)
        let nf = await runScript(["status"])
        T.check(nf.contains("wmux-not-found") || nf.contains("node:") == false, "not found without runtime: \(nf)")
    }

    T.begin("ssh stderr mapping")
    T.eq(classifySSHStderr("No ED25519 host key is known for gpu and you have requested strict checking.\r\nHost key verification failed.\r\n"), .hostKeyUnknown(""))
    if case .hostKeyChanged? = classifySSHStderr("""
    @@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
    @    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @
    @@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
    Host key for gpu has changed and you have requested strict checking.
    Host key verification failed.
    """) {} else { T.check(false, "host key changed") }
    if case .authFailed? = classifySSHStderr("user@10.0.0.5: Permission denied (publickey,password).") {} else { T.check(false, "auth") }
    if case .connectFailed? = classifySSHStderr("ssh: Could not resolve hostname nope.invalid: nodename nor servname provided, or not known") {} else { T.check(false, "dns") }
    if case .connectFailed? = classifySSHStderr("ssh: connect to host 10.0.0.9 port 22: Connection refused") {} else { T.check(false, "refused") }
    if case .connectFailed? = classifySSHStderr("ssh: connect to host 10.0.0.9 port 22: Operation timed out") {} else { T.check(false, "timeout") }
    T.eq(classifySSHStderr("channel 2: open failed: administratively prohibited: open failed"), .forwardingRefused)
    T.eq(classifySSHStderr(""), nil)
    T.eq(classifySSHStderr("some remote program output"), nil)
    T.check(SSHTarget.isValidHost("user@host.example") && SSHTarget.isValidHost("gpu") && SSHTarget.isValidHost("[::1]"))
    T.check(!SSHTarget.isValidHost("-oProxyCommand=evil") && !SSHTarget.isValidHost("a b") && !SSHTarget.isValidHost("") && !SSHTarget.isValidHost("a;b"))
    await T.expectThrow("option-looking host refused", {
        try await SystemSSH(target: SSHTarget(host: "-oProxyCommand=touch /tmp/pwned")).exec("true", stdin: nil, timeout: 5)
    }) { isSSH($0) { if case .invalidInput = $0 { return true }; return false } }
}

func testComputerStore() {
    T.begin("computer store")
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wmux-store-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let service = "io.github.wmuxandroid.remote.selftest"
    let s = ComputerStore(directory: dir, keychainService: service)
    T.eq(s.list(), [])
    let a = Computer(id: "c1", name: "Mac", transport: .direct(baseURL: URL(string: "https://mac.ts.net")!))
    let b = Computer(id: "c2", name: "GPU", transport: .ssh(SSHTarget(host: "user@gpu", port: 2222, remoteWebPort: 7681)))
    s.add(a); s.add(b)
    var a2 = a; a2.name = "Mac mini"; s.update(a2)
    s.setPaneOrder(PaneOrder(groups: ["w1"], panes: ["s1", "s2"]), for: "c1")
    s.setAliases(["s1": "build"], for: "c1")
    s.setAlias("  tests\n", sessionId: "s2", for: "c1")
    s.fontSize = 14
    s.setFontSize(12, for: "c2")
    s.lastOpenedId = "c2"
    let reloaded = ComputerStore(directory: dir, keychainService: service)
    T.eq(reloaded.list().map(\.name), ["Mac mini", "GPU"])
    T.eq(reloaded.list()[1].transport, .ssh(SSHTarget(host: "user@gpu", port: 2222, remoteWebPort: 7681)))
    T.eq(reloaded.paneOrder(for: "c1"), PaneOrder(groups: ["w1"], panes: ["s1", "s2"]))
    T.eq(reloaded.aliases(for: "c1"), ["s1": "build", "s2": "tests"])
    T.eq(reloaded.fontSize, 14); T.eq(reloaded.fontSize(for: "c2"), 12); T.eq(reloaded.fontSize(for: "c1"), nil)
    T.eq(reloaded.lastOpenedId, "c2")
    T.eq(reloaded.endpoint(for: "c1")?.baseURL.absoluteString, "https://mac.ts.net")
    T.eq(reloaded.paneOrder(for: "nope"), PaneOrder())

    // Tokens live in tokens.json (0600), never in computers.json.
    s.setToken("dev1.secret", for: "c1")
    T.eq(reloaded.token(for: "c1"), "dev1.secret", "token from tokens.json")
    s.setToken("dev1.secret2", for: "c1")
    T.eq(s.token(for: "c1"), "dev1.secret2", "token updated")
    let perms = (try? FileManager.default.attributesOfItem(atPath: s.tokens.url.path)[.posixPermissions] as? NSNumber)?.intValue
    T.eq(perms, 0o600, "tokens.json is private (0600)")
    T.check(!FileManager.default.contents(atPath: s.fileURL.path).map { String(decoding: $0, as: UTF8.self).contains("secret") }!,
            "token never written to computers.json")
    s.remove("c1")
    T.eq(s.token(for: "c1"), nil, "token removed with the computer")
    if ProcessInfo.processInfo.environment["WMUX_SKIP_KEYCHAIN"] != nil {
        T.skip("keychain migration (WMUX_SKIP_KEYCHAIN)")
    } else {
        // A token an earlier version left in the Keychain moves to the file on first read.
        _ = s.keychain.set("legacy.secret", for: "c2")
        T.eq(s.tokens.get("c2"), nil)
        T.eq(s.token(for: "c2"), "legacy.secret", "legacy Keychain token read")
        T.eq(s.tokens.get("c2"), "legacy.secret", "legacy token migrated to tokens.json")
        _ = s.keychain.set(nil, for: "c2")
    }
    s.remove("c2")
    T.eq(ComputerStore(directory: dir, keychainService: service).list(), [])
    // Corrupt / foreign entries do not lose the rest.
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try? Data(#"{"computers":[{"id":"x"},{"id":"ok","name":"OK","transport":{"kind":"direct","baseURL":"http://h:1"},"future":1}],"unknown":true}"#.utf8)
        .write(to: dir.appendingPathComponent("computers.json"))
    T.eq(ComputerStore(directory: dir, keychainService: service).list().map(\.id), ["ok"])
}
