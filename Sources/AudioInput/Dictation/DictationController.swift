import Foundation

@MainActor
final class DictationController {
    enum State: String { case idle, recording, recognizing, refining, rewriting, writing }

    private let recorder = AudioRecorder()
    var recognize: ([Float]) async throws -> String
    private let insert: (String) async throws -> InsertionOutcome
    private let sleep: (Duration) async throws -> Void
    private var timeout: Task<Void, Never>?
    private var recordingID: UInt64 = 0
    private var work: Task<Void, Never>?
    private var workID: UInt64 = 0
    private var applyingRefineResult = false
    var isWriting: Bool { state == .writing || applyingRefineResult }
    private(set) var state = State.idle {
        didSet { stateChanged?(state) }
    }
    var stateChanged: ((State) -> Void)?
    var reportError: ((String) -> Void)?
    var transcriptChanged: ((String) -> Void)?
    var completed: (([Float], String, InsertionOutcome) -> Void)?
    var onCancelled: (() -> Void)?

    init(recognize: @escaping ([Float]) async throws -> String,
         insert: @escaping (String) async throws -> InsertionOutcome,
         sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.recognize = recognize
        self.insert = insert
        self.sleep = sleep
    }

    func start() {
        guard state == .idle else { return }
        recordingID &+= 1
        let currentRecording = recordingID
        do {
            try recorder.start { [weak self] in
                guard let self, self.recordingID == currentRecording, self.state == .recording else { return }
                self.stop(emptyRecordingMessage: "音频设备切换后无法继续录音。请检查系统声音输入后重试。")
            }
        } catch {
            reportError?(error.localizedDescription)
            return
        }
        state = .recording
        armTimeout(for: currentRecording) { [weak self] in
            self?.stop()
        }
    }

    private func armTimeout(for generation: UInt64, onFire: @escaping @MainActor () -> Void) {
        timeout?.cancel()
        let sleep = self.sleep
        timeout = Task { [weak self] in
            do {
                try await sleep(.seconds(AudioRecorder.maxSeconds))
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.recordingID == generation, self.state == .recording else { return }
            self.timeout = nil
            onFire()
        }
    }

    func stop(emptyRecordingMessage: String = "No usable microphone audio was captured.") {
        guard state == .recording else { return }
        recordingID &+= 1
        timeout?.cancel()
        timeout = nil
        let samples = recorder.stop()
        guard !samples.isEmpty else {
            reportError?(emptyRecordingMessage)
            state = .idle
            return
        }
        _ = transcribe(samples)
    }

    func cancel(recordingOnly: Bool = false) {
        if recordingOnly && state != .recording { return }
        switch state {
        case .idle, .writing:
            return
        case .recording:
            recordingID &+= 1
            timeout?.cancel()
            timeout = nil
            _ = recorder.stop()
        case .recognizing, .refining, .rewriting:
            work?.cancel()
            // Finish selection and clipboard cleanup before another take can start.
            if applyingRefineResult { return }
            workID &+= 1
            work = nil
        }
        state = .idle
        onCancelled?()
    }

    func transcribe(_ samples: [Float]) -> Task<Void, Never>? {
        guard state == .recording || state == .idle else { return nil }
        let recognize = self.recognize
        workID &+= 1
        let currentWork = workID
        state = .recognizing
        let task = Task {
            defer {
                if workID == currentWork {
                    work = nil
                    state = .idle
                }
            }
            do {
                try Task.checkCancellation()
                guard workID == currentWork else { return }
                let text = try await recognize(samples)
                try Task.checkCancellation()
                guard workID == currentWork else { return }
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                transcriptChanged?(text)
                state = .writing
                do {
                    let outcome = try await insert(text)
                    completed?(samples, text, outcome)
                } catch {
                    completed?(samples, text, .unverified(.failed))
                    throw error
                }
            } catch is CancellationError {
            } catch {
                if let error = error as? AudioInputError, error.noSpeech { return }
                if !Task.isCancelled, workID == currentWork { reportError?(error.localizedDescription) }
            }
        }
        work = task
        return task
    }

    func refine(
        run: @escaping @MainActor () async throws -> SupplementRecognition.Result,
        apply: @escaping @MainActor (SupplementRecognition.Result) async -> Void
    ) -> Task<Void, Never>? {
        runTransform(state: .refining, run: run, apply: apply)
    }

    func rewrite<T>(
        run: @escaping @MainActor () async throws -> T,
        apply: @escaping @MainActor (T) async -> Void
    ) -> Task<Void, Never>? {
        runTransform(state: .rewriting, run: run, apply: apply)
    }

    private func runTransform<T>(
        state activeState: State,
        run: @escaping @MainActor () async throws -> T,
        apply: @escaping @MainActor (T) async -> Void
    ) -> Task<Void, Never>? {
        guard state == .idle else { return nil }
        workID &+= 1
        let currentWork = workID
        state = activeState
        let task = Task {
            defer {
                if workID == currentWork {
                    applyingRefineResult = false
                    work = nil
                    state = .idle
                }
            }
            do {
                try Task.checkCancellation()
                guard workID == currentWork else { return }
                let result = try await run()
                try Task.checkCancellation()
                guard workID == currentWork else { return }
                applyingRefineResult = true
                await apply(result)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled, workID == currentWork { reportError?(error.localizedDescription) }
            }
        }
        work = task
        return task
    }

    static func selfCheck() async throws {
        // 1. Direct task cancellation before recognition must not invoke recognizer or stick in .recognizing.
        do {
            var recognized = 0
            let controller = DictationController(recognize: { _ in
                recognized += 1
                return "unexpected"
            }, insert: { _ in .copiedToClipboard })
            guard let task = controller.transcribe([1]) else {
                throw AudioInputError("Could not start transcribe task for cancellation check.")
            }
            task.cancel()
            await task.value
            guard recognized == 0, controller.state == .idle else {
                throw AudioInputError("Cancelled transcribe task must not invoke recognizer or remain busy.")
            }
        }

        // 2. Direct task cancellation before refine must not invoke run/apply or stick in .refining.
        do {
            var ran = 0
            var applied = 0
            let controller = DictationController(recognize: { _ in "" }, insert: { _ in .copiedToClipboard })
            guard let task = controller.refine(run: {
                ran += 1
                return SupplementRecognition.Result(text: "unexpected", failures: [])
            }, apply: { _ in
                applied += 1
            }) else {
                throw AudioInputError("Could not start refine task for cancellation check.")
            }
            task.cancel()
            await task.value
            guard ran == 0, applied == 0, controller.state == .idle, !controller.isWriting else {
                throw AudioInputError("Cancelled refine task must not run or remain busy.")
            }
        }

        // 3. Stale recording timeout waking after a new recording starts must not stop the new recording.
        do {
            let (sleeps, yieldSleep) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
            let controller = DictationController(recognize: { _ in "" }, insert: { _ in .copiedToClipboard }, sleep: { _ in
                await withCheckedContinuation { yieldSleep.yield($0) }
            })
            var sleepIterator = sleeps.makeAsyncIterator()
            var fired: [UInt64] = []

            controller.state = .recording
            controller.recordingID &+= 1
            let firstID = controller.recordingID
            controller.armTimeout(for: firstID) { fired.append(firstID) }
            guard let firstTimeout = controller.timeout, let firstWakeup = await sleepIterator.next() else {
                throw AudioInputError("First recording timeout did not arm.")
            }

            // Simulate first timeout returning normally right as recording 1 ends and recording 2 begins.
            firstWakeup.resume()
            controller.recordingID &+= 1
            let secondID = controller.recordingID
            controller.armTimeout(for: secondID) { fired.append(secondID) }
            guard let secondTimeout = controller.timeout, let secondWakeup = await sleepIterator.next() else {
                throw AudioInputError("Second recording timeout did not arm.")
            }
            await firstTimeout.value
            guard fired.isEmpty, controller.state == .recording else {
                throw AudioInputError("Stale recording timeout must not stop a newer recording.")
            }

            secondWakeup.resume()
            await secondTimeout.value
            guard fired == [secondID] else {
                throw AudioInputError("Active recording timeout did not fire.")
            }
            controller.state = .idle
        }
    }
}
