import Foundation

@MainActor
final class DictationController {
    enum State: String { case idle, recording, recognizing, writing }

    private let recorder = AudioRecorder()
    var recognize: ([Float]) async throws -> String
    private let insert: (String) async throws -> Void
    private var timeout: Task<Void, Never>?
    private var work: Task<Void, Never>?
    private(set) var state = State.idle {
        didSet { stateChanged?(state) }
    }
    var stateChanged: ((State) -> Void)?
    var reportError: ((String) -> Void)?
    var transcriptChanged: ((String) -> Void)?

    init(recognize: @escaping ([Float]) async throws -> String,
         insert: @escaping (String) async throws -> Void) {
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
        switch state {
        case .idle, .writing:
            return
        case .recording:
            timeout?.cancel()
            timeout = nil
            _ = recorder.stop()
        case .recognizing:
            work?.cancel()
            work = nil
        }
        state = .idle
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
                try await insert(text)
            } catch {
                if let error = error as? AudioInputError, error.noSpeech { return }
                if !Task.isCancelled { reportError?(error.localizedDescription) }
            }
        }
        work = task
        return task
    }
}
