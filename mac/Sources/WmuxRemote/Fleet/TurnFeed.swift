import Foundation
import Observation
import WmuxCore

/// One pane's conversation for the reading view (`GET /api/sessions/<id>/turns`): the first read
/// is a snapshot of the tail, later reads (on a `transcript.nudge`, a reconnect) ask only for what
/// was appended after the cursor, and "Load older" pages back. Port of the Android ChatFeed.
@MainActor
@Observable
final class TurnFeed {
    let sessionId: String
    private(set) var log = TurnLog()
    private(set) var loaded = false
    private(set) var loading = false
    private(set) var loadingOlder = false
    /// `available: false` — the reason (`not-claude`, `no-hook`, …).
    private(set) var unavailableReason: String?
    /// 403 `transcript-disabled:` — the computer does not share conversations.
    private(set) var disabled = false
    private(set) var error: String?
    /// Bumped when rows were appended at the end (the view scrolls down).
    private(set) var appendEpoch = 0

    @ObservationIgnored private let client: () -> WmuxClient?
    @ObservationIgnored private var inFlight = false
    @ObservationIgnored private var again = false

    init(sessionId: String, client: @escaping () -> WmuxClient?) {
        self.sessionId = sessionId
        self.client = client
    }

    /// What is new (the whole tail on the first call).
    func refresh() {
        if inFlight { again = true; return }
        guard let c = client() else { return }
        inFlight = true
        loading = !loaded
        let cursor = loaded ? log.cursor : nil
        Task {
            await read(c, cursor: cursor, dir: nil)
            inFlight = false
            loading = false
            if again {
                again = false
                refresh()
            }
        }
    }

    /// Throw everything away and read the tail again.
    func reload() {
        loaded = false
        log = TurnLog()
        refresh()
    }

    func loadOlder() {
        guard !loadingOlder, log.hasOlder, let cur = log.olderCursor, let c = client() else { return }
        loadingOlder = true
        Task {
            await read(c, cursor: cur, dir: "back")
            loadingOlder = false
        }
    }

    private func read(_ c: WmuxClient, cursor: String?, dir: String?) async {
        do {
            let page = try await c.turns(sessionId: sessionId, cursor: cursor, dir: dir)
            disabled = false
            error = nil
            guard page.available else {
                unavailableReason = page.reason ?? "unavailable"
                loaded = true
                return
            }
            unavailableReason = nil
            let lastBefore = log.events.last?.id
            let countBefore = log.events.count
            log.merge(page)
            loaded = true
            if log.events.last?.id != lastBefore || log.events.count != countBefore && page.mode != "older" { appendEpoch += 1 }
        } catch let e as WmuxAPIError where e.isTranscriptDisabled {
            disabled = true
            loaded = true
        } catch is CancellationError {
        } catch {
            self.error = ErrorText.describe(error)
        }
    }
}
