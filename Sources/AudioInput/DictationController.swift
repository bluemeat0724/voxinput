import Foundation

@MainActor
final class DictationController {
    enum State: String { case idle, recording, recognizing, refining, writing }

    private let recorder = AudioRecorder()
    var recognize: ([Float]) async throws -> String
    private let insert: (String) async throws -> InsertionOutcome
    private var timeout: Task<Void, Never>?
    private var work: Task<Void, Never>?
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
        _ samples: [Float],
        recognize: @escaping ([Float]) async throws -> String,
        apply: @escaping (String) async -> Void
    ) -> Task<Void, Never>? {
        guard state == .idle else { return nil }
        state = .refining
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
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    reportError?("未识别到语音。原文已保留。")
                    return
                }
                await apply(trimmed)
            } catch is CancellationError {
            } catch let error as AudioInputError where error.noSpeech {
                if !Task.isCancelled { reportError?("未识别到语音。原文已保留。") }
            } catch {
                if !Task.isCancelled { reportError?(error.localizedDescription) }
            }
        }
        work = task
        return task
    }
}
