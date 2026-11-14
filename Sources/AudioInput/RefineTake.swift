import Foundation

@MainActor
final class RefineTakeStore {
    static let lifetime: TimeInterval = 5 * 60

    struct Take {
        let id: UUID
        let samples: [Float]
        let transcript: String
        let capturedAt: TimeInterval
        let credential: InsertionCredential?
    }

    struct Lease: Equatable {
        let id: UUID
        let generation: UInt64
    }

    private var take: Take?
    private var generation: UInt64 = 0
    private var inflight: Set<UUID> = []
    private var expiry: Task<Void, Never>?
    var onAvailabilityChange: (() -> Void)?

    var isAvailable: Bool { current() != nil }

    func current(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Take? {
        prune(now: now)
        return take
    }

    func record(
        samples: [Float], transcript: String, credential: InsertionCredential?,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        invalidate(notify: false)
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !samples.isEmpty, !text.isEmpty else {
            onAvailabilityChange?()
            return
        }
        generation += 1
        take = Take(id: UUID(), samples: samples, transcript: transcript, capturedAt: now, credential: credential)
        scheduleExpiry(from: now)
        onAvailabilityChange?()
    }

    func begin(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> (Take, Lease)? {
        guard inflight.isEmpty, let take = current(now: now) else { return nil }
        inflight.insert(take.id)
        return (take, Lease(id: take.id, generation: generation))
    }

    func isValid(_ lease: Lease) -> Bool {
        lease.generation == generation && inflight.contains(lease.id)
    }

    func release(_ lease: Lease) {
        inflight.remove(lease.id)
    }

    func clear() {
        invalidate(notify: true)
    }

    private func scheduleExpiry(from now: TimeInterval) {
        expiry?.cancel()
        guard let take else { return }
        let remaining = Self.lifetime - (now - take.capturedAt)
        guard remaining > 0 else {
            prune(now: now)
            return
        }
        expiry = Task { [weak self] in
            let nanoseconds = UInt64(remaining * 1_000_000_000)
            do { try await Task.sleep(nanoseconds: nanoseconds) } catch { return }
            self?.prune(now: ProcessInfo.processInfo.systemUptime)
        }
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

    /// New recording, lock, sleep, or quit: late in-flight results must not be written back.
    private func invalidate(notify: Bool) {
        expiry?.cancel()
        expiry = nil
        let changed = take != nil || !inflight.isEmpty
        take = nil
        inflight.removeAll()
        generation += 1
        if notify, changed { onAvailabilityChange?() }
    }

    static func selfCheck() async throws {
        let store = RefineTakeStore()
        var changes = 0
        store.onAvailabilityChange = { changes += 1 }

        let start = 1_000.0
        store.record(samples: [0.1, 0.2], transcript: "你好🎉", credential: nil, now: start)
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

        store.record(samples: [0.25], transcript: "并发", credential: nil, now: start)
        guard let open = store.begin(now: start) else {
            throw AudioInputError("Could not lease a take to check overlapping refines.")
        }
        guard store.begin(now: start + 1) == nil else {
            throw AudioInputError("A second refine must not start while one is already in flight.")
        }
        store.release(open.1)

        store.record(samples: [0.3], transcript: "第一段", credential: nil, now: start)
        guard let previous = store.begin(now: start + 1) else {
            throw AudioInputError("Could not lease a take that is still within its lifetime.")
        }
        store.record(samples: [0.4], transcript: "第二段", credential: nil, now: start + 2)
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

        store.record(samples: [0.5], transcript: "时钟回拨", credential: nil, now: start)
        guard store.current(now: start - 1) == nil else {
            throw AudioInputError("A clock or uptime regression must not extend a take's lifetime.")
        }
        store.record(samples: [], transcript: "空音频", credential: nil, now: start)
        guard store.current(now: start) == nil else {
            throw AudioInputError("An empty recording should not be retained for refine.")
        }
        store.record(samples: [0.7], transcript: "   ", credential: nil, now: start)
        guard store.current(now: start) == nil else {
            throw AudioInputError("A blank transcript should not be retained for refine.")
        }
    }
}
