import Foundation

@MainActor
final class RefineTakeStore {
    static let lifetime: TimeInterval = 5 * 60

    struct Take {
        let source: Configuration.Source
        var samples: [Float]?
        let transcript: String
        let capturedAt: TimeInterval
        let insertion: InsertionOutcome
    }

    typealias Lease = UUID

    private var take: Take?
    private var activeLease: Lease?
    private var expiry: Task<Void, Never>?
    var onAvailabilityChange: (() -> Void)?

    func current(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Take? {
        prune(now: now)
        return take
    }

    func record(
        source: Configuration.Source = .local, samples: [Float]?, transcript: String, insertion: InsertionOutcome,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        activeLease = nil
        expire(notify: false)
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            onAvailabilityChange?()
            return
        }
        let audio = source == .local && samples?.isEmpty == false ? samples : nil
        take = Take(source: source, samples: audio, transcript: transcript, capturedAt: now, insertion: insertion)
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(Self.lifetime)) } catch { return }
            self?.prune(now: ProcessInfo.processInfo.systemUptime)
        }
        onAvailabilityChange?()
    }

    func begin(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> (Take, Lease)? {
        guard activeLease == nil, let take = current(now: now) else { return nil }
        let lease = Lease()
        activeLease = lease
        return (take, lease)
    }

    func isValid(_ lease: Lease) -> Bool {
        activeLease == lease
    }

    func release(_ lease: Lease) {
        if isValid(lease) { activeLease = nil }
    }

    func consume(_ lease: Lease) {
        if isValid(lease) { expire(notify: true) }
    }

    func clear() {
        activeLease = nil
        expire(notify: true)
    }

    func discardAudio() {
        guard take?.samples != nil else { return }
        take?.samples = nil
        onAvailabilityChange?()
    }

    private func prune(now: TimeInterval) {
        guard let take else { return }
        let age = now - take.capturedAt
        if age < 0 || age >= Self.lifetime { expire(notify: true) }
    }

    /// Stops new triggers and drops the live take. An in-flight lease can still finish.
    private func expire(notify: Bool) {
        expiry?.cancel()
        expiry = nil
        let changed = take != nil
        take = nil
        if notify, changed { onAvailabilityChange?() }
    }

    static func selfCheck() async throws {
        let store = RefineTakeStore()
        var changes = 0
        store.onAvailabilityChange = { changes += 1 }

        let start = 1_000.0
        store.record(samples: [0.1, 0.2], transcript: "你好🎉", insertion: .copiedToClipboard, now: start)
        guard store.current(now: start) != nil, store.current(now: start + Self.lifetime - 0.001) != nil else {
            throw AudioInputError("A fresh local take should remain available before five minutes.")
        }
        guard let first = store.begin(now: start + 1) else {
            throw AudioInputError("Could not begin a refine lease for a valid take.")
        }
        guard store.isValid(first.1), first.0.transcript == "你好🎉" else {
            throw AudioInputError("The refine lease should stay valid while the take is kept.")
        }
        guard store.current(now: start + Self.lifetime) == nil, store.begin(now: start + Self.lifetime) == nil else {
            throw AudioInputError("An expired take must not start a new refine.")
        }
        guard store.isValid(first.1) else {
            throw AudioInputError("Expiry must not discard write-back for a refine that already started.")
        }
        store.release(first.1)
        guard !store.isValid(first.1) else {
            throw AudioInputError("A finished refine lease must not be applied a second time.")
        }
        guard changes >= 2 else {
            throw AudioInputError("Expiry should publish an availability change.")
        }

        store.record(samples: [0.25], transcript: "并发", insertion: .copiedToClipboard, now: start)
        guard let open = store.begin(now: start) else {
            throw AudioInputError("Could not lease a take to check overlapping refines.")
        }
        guard store.begin(now: start + 1) == nil else {
            throw AudioInputError("A second refine must not start while one is already in flight.")
        }
        store.release(open.1)
        guard let retried = store.begin(now: start + 1), retried.1 != open.1 else {
            throw AudioInputError("Retrying a take must acquire a new lease.")
        }
        store.release(open.1)
        store.consume(open.1)
        guard store.isValid(retried.1), store.current(now: start + 1) != nil else {
            throw AudioInputError("Stale cleanup must not release or consume a retry.")
        }
        store.consume(retried.1)
        store.release(retried.1)
        guard store.begin(now: start + 1) == nil else {
            throw AudioInputError("An issued write must prevent submitting the take again.")
        }

        store.record(samples: [0.3], transcript: "第一段", insertion: .copiedToClipboard, now: start)
        guard let previous = store.begin(now: start + 1) else {
            throw AudioInputError("Could not lease a take that is still within its lifetime.")
        }
        store.record(samples: [0.4], transcript: "第二段", insertion: .copiedToClipboard, now: start + 2)
        guard !store.isValid(previous.1), store.current(now: start + 2)?.transcript == "第二段" else {
            throw AudioInputError("Recording a new take should invalidate the previous refine lease.")
        }

        guard let inflight = store.begin(now: start + 2) else {
            throw AudioInputError("Could not lease the replacement take.")
        }
        store.clear()
        guard !store.isValid(inflight.1), store.current(now: start + 3) == nil else {
            throw AudioInputError("Clearing the store should drop the audio and reject late write-back.")
        }

        store.record(samples: [0.5], transcript: "时钟回拨", insertion: .copiedToClipboard, now: start)
        guard store.current(now: start - 1) == nil else {
            throw AudioInputError("A clock or uptime regression must not extend a take's lifetime.")
        }
        store.record(samples: [], transcript: "空音频", insertion: .copiedToClipboard, now: start)
        guard let textOnly = store.current(now: start), textOnly.samples == nil else {
            throw AudioInputError("Empty audio should leave a text-only take.")
        }
        store.record(samples: [0.7], transcript: "保留文字", insertion: .copiedToClipboard, now: start)
        store.discardAudio()
        guard let retained = store.current(now: start + 1), retained.transcript == "保留文字",
              retained.samples == nil, retained.capturedAt == start else {
            throw AudioInputError("Dropping supplemental audio must preserve the transcript and its expiry.")
        }
        store.record(source: .deepSeek, samples: [0.7], transcript: "云端", insertion: .copiedToClipboard, now: start)
        guard let cloud = store.current(now: start), cloud.source == .deepSeek, cloud.samples == nil else {
            throw AudioInputError("A cloud take should only retain its source and transcript.")
        }
        store.record(samples: [0.7], transcript: "   ", insertion: .copiedToClipboard, now: start)
        guard store.current(now: start) == nil else {
            throw AudioInputError("A blank transcript should not be retained for refine.")
        }
    }
}
