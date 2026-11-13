import AVFoundation
import Foundation

@MainActor
final class AudioRecorder {
    nonisolated static let sampleRate = 16_000
    nonisolated static let maxSeconds = 120
    private var engine: AVAudioEngine?
    private var capture: Capture?
    private var deviceChange: (any NSObjectProtocol)?
    private var recordingID: UUID?

    func start(interrupted: @escaping @MainActor @Sendable () -> Void) throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let output = AVAudioFormat(standardFormatWithSampleRate: Double(Self.sampleRate), channels: 1),
              let converter = AVAudioConverter(from: format, to: output) else {
            throw AudioInputError("No usable microphone input.")
        }
        let capture = Capture(converter: converter, format: output, limit: Self.sampleRate * Self.maxSeconds)
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { @Sendable buffer, _ in
            capture.append(buffer)
        }
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        self.engine = engine
        self.capture = capture
        let id = UUID()
        recordingID = id
        deviceChange = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.recordingID == id { interrupted() }
            }
        }
    }

    func stop() -> [Float] {
        recordingID = nil
        if let deviceChange { NotificationCenter.default.removeObserver(deviceChange) }
        deviceChange = nil
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        engine = nil
        let samples = capture?.finish() ?? []
        capture = nil
        return samples
    }

    private final class Capture: @unchecked Sendable {
        // The tap and stop path share only this lock-protected buffer and converter.
        private let lock = NSLock()
        private let converter: AVAudioConverter
        private let format: AVAudioFormat
        private let limit: Int
        private var samples: [Float] = []
        private var failed = false
        private var finished = false

        init(converter: AVAudioConverter, format: AVAudioFormat, limit: Int) {
            self.converter = converter
            self.format = format
            self.limit = limit
        }

        func append(_ buffer: AVAudioPCMBuffer) {
            lock.withLock {
                guard !finished, !failed, samples.count < limit, buffer.frameLength > 0 else { return }
                let capacity = ceil(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 64
                guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(capacity)) else {
                    failed = true
                    return
                }
                // AVAudioConverter invokes its input block synchronously during convert.
                nonisolated(unsafe) var pending: AVAudioPCMBuffer? = buffer
                let status = converter.convert(to: output, error: nil) { _, status in
                    status.pointee = pending == nil ? .noDataNow : .haveData
                    defer { pending = nil }
                    return pending
                }
                guard status != .error, let channel = output.floatChannelData?[0] else {
                    failed = true
                    return
                }
                let count = min(Int(output.frameLength), limit - samples.count)
                samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: count))
            }
        }

        func finish() -> [Float] {
            lock.withLock {
                finished = true
                return failed ? [] : samples
            }
        }
    }
}
