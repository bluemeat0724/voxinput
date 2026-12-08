import Foundation

enum RefineGesture {
    static let window: Duration = .milliseconds(300)

    enum Decision: Equatable {
        case ignore
        case startRecording
        case stopRecording
        case waitForSecondPress
        case refine
    }

    static func decision(
        mode: Configuration.Mode,
        state: DictationController.State,
        refinable: Bool,
        pressed: Bool,
        awaitingSecondPress: Bool
    ) -> Decision {
        switch state {
        case .recognizing, .refining, .rewriting, .writing:
            return .ignore
        case .recording:
            if mode == .toggle { return pressed ? .stopRecording : .ignore }
            return pressed ? .ignore : .stopRecording
        case .idle:
            guard pressed else { return .ignore }
            if mode == .hold { return .startRecording }
            if awaitingSecondPress { return .refine }
            return refinable ? .waitForSecondPress : .startRecording
        }
    }

    static func selfCheck() throws {
        func check(
            _ mode: Configuration.Mode, _ state: DictationController.State, _ refinable: Bool,
            _ pressed: Bool, _ awaiting: Bool, _ expected: Decision
        ) throws {
            let actual = decision(mode: mode, state: state, refinable: refinable, pressed: pressed,
                                 awaitingSecondPress: awaiting)
            guard actual == expected else {
                throw AudioInputError("Refine gesture decided \(String(describing: actual)), expected \(String(describing: expected)).")
            }
        }

        try check(.toggle, .idle, false, true, false, .startRecording)
        try check(.toggle, .idle, false, false, false, .ignore)
        try check(.toggle, .recording, true, true, false, .stopRecording)
        try check(.toggle, .recording, true, false, false, .ignore)
        try check(.toggle, .idle, true, true, false, .waitForSecondPress)
        try check(.toggle, .idle, true, false, true, .ignore)
        try check(.toggle, .idle, true, true, true, .refine)
        try check(.toggle, .idle, false, true, true, .refine) // The first click qualified before shortcut expiry.
        try check(.hold, .idle, true, true, false, .startRecording)
        try check(.hold, .idle, true, true, true, .startRecording)
        try check(.hold, .idle, true, false, false, .ignore)
        try check(.hold, .recording, true, false, false, .stopRecording)
        try check(.hold, .recording, true, true, false, .ignore)
        for state: DictationController.State in [.recognizing, .refining, .rewriting, .writing] {
            try check(.toggle, state, true, true, false, .ignore)
            try check(.toggle, state, true, true, true, .ignore)
            try check(.hold, state, true, true, false, .ignore)
            try check(.hold, state, true, false, false, .ignore)
        }
    }
}
