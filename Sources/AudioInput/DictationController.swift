import Foundation

@MainActor
final class DictationController {
    enum State: String { case idle, recording, recognizing, refining, writing }

    private let recorder = AudioRecorder()
    var recognize: ([Float]) async throws -> String
    private let insert: (String) async throws -> InsertionOutcome
    private var timeout: Task<Void, Never>?
    private var work: Task<Void, Never>?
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
         insert: @escaping (String) async throws -> InsertionOutcome) {
        self.recognize = recognize
        self.insert = insert
    }

    func start() {
        guard state == .idle else { return }
        do {
            try recorder.start { [weak self] in
                self?.stop(emptyRecordingMessage: "音频设备切换后无法继续录音。请检查系统声音输入后重试。")
            }
        } catch {
            reportError?(error.localizedDescription)
            return
        }
        state = .recording
        timeout = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(AudioRecorder.maxSeconds))
                self?.stop()
            } catch {}
        }
    }

    func stop(emptyRecordingMessage: String = "No usable microphone audio was captured.") {
        guard state == .recording else { return }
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
        let announce = state == .recording || state == .recognizing || state == .refining
        switch state {
        case .idle, .writing:
            return
        case .recording:
            timeout?.cancel()
            timeout = nil
            _ = recorder.stop()
        case .recognizing, .refining:
            work?.cancel()
            // Finish selection and clipboard cleanup before another take can start.
            if applyingRefineResult { return }
            work = nil
        }
        state = .idle
        if announce { onCancelled?() }
    }

    func transcribe(_ samples: [Float]) -> Task<Void, Never>? {
        guard state == .recording || state == .idle else { return nil }
        let recognize = self.recognize
        state = .recognizing
        let task = Task {
            defer {
                if !Task.isCancelled {
                    work = nil
                    state = .idle
                }
            }
            do {
                let text = try await recognize(samples)
                try Task.checkCancellation()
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
            } catch {
                if let error = error as? AudioInputError, error.noSpeech { return }
                if !Task.isCancelled { reportError?(error.localizedDescription) }
            }
        }
        work = task
        return task
    }

    func refine(
        run: @escaping @MainActor () async throws -> SupplementRecognition.Result,
        apply: @escaping @MainActor (SupplementRecognition.Result) async -> Void
    ) -> Task<Void, Never>? {
        guard state == .idle else { return nil }
        state = .refining
        let task = Task {
            var applying = false
            defer {
                if !Task.isCancelled || applying {
                    applyingRefineResult = false
                    work = nil
                    state = .idle
                }
            }
            do {
                try Task.checkCancellation()
                let result = try await run()
                try Task.checkCancellation()
                applying = true
                applyingRefineResult = true
                await apply(result)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { reportError?(error.localizedDescription) }
            }
        }
        work = task
        return task
    }
}
