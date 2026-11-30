import Foundation
import WmuxCore

// WmuxSelfTest — checks for WmuxCore (no XCTest with Command Line Tools).
// Env: WMUX_FAKE_URL (use a running fake daemon), WMUX_SKIP_SSH, WMUX_SKIP_KEYCHAIN.

setvbuf(stdout, nil, _IOLBF, 0)
print("WmuxSelfTest — client protocol \(clientProtocolVersion)")

testBaseURL()
testJSONValue()
testSSE()
testEvents()
testModels()
testPairLink()
testOrdering()
testLayouts()
testTurns()
testL10n()
testEgg()
await testRemoteWmux()
testComputerStore()
await testClientMock()
await testWatchdog()

let fake = FakeDaemon()
if let fake {
    await testEndToEnd(fake)
    await testSSHLive(fake)
    fake.stop()
}

let h = Harness.shared
print("")
print("passed: \(h.passed)  failed: \(h.failed.count)  skipped: \(h.skipped.count)")
for s in h.skipped { print("  skipped \(s)") }
if !h.failed.isEmpty {
    print("FAILURES:")
    for f in h.failed { print("  \(f)") }
    exit(1)
}
print("ALL OK")
exit(0)
