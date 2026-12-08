import Foundation

@MainActor
final class RefineTakeStore {
    static let lifetime: TimeInterval = 5 * 60
    static let shortcutLifetime: TimeInterval = 20

    struct Take {
        let source: Configuration.Source
        var samples: [Float]?
        let transcript: String
        let capturedAt: TimeInterval
        let insertion: InsertionOutcome
    }

    typealias Lease = UUID

    private let clock: () -> TimeInterval
    private let sleep: (Duration) async throws -> Void
    private var take: Take?
    private var activeLease: Lease?
    private var expiry: Task<Void, Never>?
    private var expiryID: UInt64 = 0
    var onAvailabilityChange: (() -> Void)?

    init(
        clock: @escaping () -> TimeInterval = RefineTakeStore.continuousSeconds,
        sleep: @escaping (Duration) async throws -> Void = { try await ContinuousClock().sleep(for: $0) }
    ) {
        self.clock = clock
        self.sleep = sleep
    }

    /// Monotonic continuous time (including system sleep), matching `ContinuousClock`.
    private nonisolated static func continuousSeconds() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
    }

    func current(now: TimeInterval? = nil, forShortcut: Bool = false) -> Take? {
        let now = now ?? clock()
        prune(now: now)
        if forShortcut, let take, now - take.capturedAt >= Self.shortcutLifetime { return nil }
        return take
    }

    func record(
        source: Configuration.Source = .local, samples: [Float]?, transcript: String, insertion: InsertionOutcome,
        now: TimeInterval? = nil
    ) {
        activeLease = nil
        expire(notify: false)
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            onAvailabilityChange?()
            return
        }
        let audio = source == .local && samples?.isEmpty == false ? samples : nil
        let capturedAt = now ?? clock()
        let timerStart = clock()
        take = Take(source: source, samples: audio, transcript: transcript, capturedAt: capturedAt, insertion: insertion)
        expiryID &+= 1
        let currentExpiry = expiryID
        let sleep = self.sleep
        expiry = Task { [weak self] in
            while let self, !Task.isCancelled, self.expiryID == currentExpiry {
                let elapsed = self.clock() - timerStart
                if elapsed < 0 || elapsed >= Self.lifetime {
                    self.prune(now: capturedAt + elapsed)
                    return
                }
                do { try await sleep(.seconds(Self.lifetime - elapsed)) } catch { return }
            }
        }
        onAvailabilityChange?()
    }

    func begin(now: TimeInterval? = nil) -> (Take, Lease)? {
        guard activeLease == nil, let take = current(now: now ?? clock()) else { return nil }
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
        expiryID &+= 1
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
        guard store.current(now: start + Self.shortcutLifetime - 0.001, forShortcut: true) != nil,
              store.current(now: start + Self.shortcutLifetime, forShortcut: true) == nil,
              let menuLease = store.begin(now: start + Self.shortcutLifetime)?.1 else {
            throw AudioInputError("Shortcut expiry must leave the take available for manual enhancement.")
        }
        store.release(menuLease)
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

        // Unified continuous clock: expiry across sleep, early wakeup reschedule, and replacement ownership.
        do {
            var fakeNow = 1_000.0
            var requestedSleeps: [Duration] = []
            let (sleeps, yieldSleep) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
            let timedStore = RefineTakeStore(clock: { fakeNow }, sleep: { duration in
                requestedSleeps.append(duration)
                await withCheckedContinuation { yieldSleep.yield($0) }
            })
            var sleepIterator = sleeps.makeAsyncIterator()
            var timedChanges = 0
            timedStore.onAvailabilityChange = { timedChanges += 1 }

            // 1. Early wakeup reschedules for the remaining duration; full continuous lifetime expires
            // while preserving an active refine lease.
            timedStore.record(samples: [0.1], transcript: "休眠唤醒", insertion: .copiedToClipboard)
            guard let lease = timedStore.begin()?.1,
                  let expiryTask = timedStore.expiry,
                  let firstSleep = await sleepIterator.next() else {
                throw AudioInputError("RefineTakeStore did not schedule an expiry sleep.")
            }
            fakeNow += 180
            firstSleep.resume()
            guard let secondSleep = await sleepIterator.next() else {
                throw AudioInputError("RefineTakeStore did not reschedule after an early expiry wakeup.")
            }
            guard timedStore.current() != nil,
                  requestedSleeps == [.seconds(300), .seconds(120)] else {
                throw AudioInputError("Early wakeup expired the take prematurely or slept an unexpected duration.")
            }
            fakeNow += 120
            secondSleep.resume()
            await expiryTask.value
            guard timedChanges == 2, timedStore.take == nil else {
                throw AudioInputError("Expiry timer itself did not prune the take or publish availability change.")
            }
            guard timedStore.current() == nil, timedStore.begin() == nil, timedStore.isValid(lease) else {
                throw AudioInputError("Expiry timer did not block new refines or keep the active refine lease.")
            }

            // 2. Stale expiry task waking right as a replacement take is recorded must not expire the replacement.
            timedStore.record(samples: [0.2], transcript: "旧段", insertion: .copiedToClipboard)
            guard let staleExpiry = timedStore.expiry, let staleSleep = await sleepIterator.next() else {
                throw AudioInputError("RefineTakeStore did not schedule expiry for replacement race check.")
            }
            fakeNow += Self.lifetime
            staleSleep.resume()
            timedStore.record(samples: [0.3], transcript: "新段", insertion: .copiedToClipboard)
            await staleExpiry.value
            guard timedStore.current()?.transcript == "新段" else {
                throw AudioInputError("Stale expiry task must not drop a replacement take.")
            }
            timedStore.clear()
        }
    }
}
