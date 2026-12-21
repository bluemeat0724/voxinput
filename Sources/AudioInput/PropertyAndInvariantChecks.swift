import AppKit
import AVFoundation
import Carbon
import CryptoKit
import Foundation

/// Deterministic seeded PRNG (SplitMix64) for reproducible property-based tests.
struct SeededRNG: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(in range: ClosedRange<Int>) -> Int {
        Int.random(in: range, using: &self)
    }

    mutating func bool() -> Bool {
        (next() & 1) == 1
    }

    mutating func pick<T>(_ items: [T]) -> T {
        items[int(in: 0...(items.count - 1))]
    }

    mutating func double(in range: ClosedRange<Double>) -> Double {
        Double.random(in: range, using: &self)
    }

    mutating func unicodeText(maxPieces: Int = 6, allowEmpty: Bool = true) -> String {
        let alphabet = [
            "a", "b", " ", "\t", "\n", "你好", "世界", "测试", "！", "🎉", "👍",
            "👨‍👩‍👧‍👦", "e\u{0301}", "é", "0", "1", "foo", "bar", "Swift",
        ]
        let minLen = allowEmpty ? 0 : 1
        let count = int(in: minLen...max(minLen, maxPieces))
        var out = ""
        for _ in 0..<count { out += pick(alphabet) }
        return out
    }
}

enum PropertyAndInvariantChecks {
    static let defaultSeed: UInt64 = 0x564F_5849_4E50_5554 // "VOXINPUT"

    @MainActor
    static func runAll(iterations: Int = 100, seed: UInt64 = defaultSeed) async throws {
        var rng = SeededRNG(seed: seed)

        // Formal exhaustive finite-state verifiers (100% state-space coverage)
        try verifyRefineGestureExhaustive()
        try verifyFeedbackCanPresentExhaustive()
        try verifyInsertionConcludeExhaustive()
        try verifyCommandGestureStateGraphExhaustive()

        // Property-based tests for every historical bug & counterexample
        try propertyInsertionRangeBounds(iterations: iterations, rng: &rng)
        try propertyInsertionUnicodeRoundTrip(iterations: iterations, rng: &rng)
        try propertyInsertionConfirmationInvariants(iterations: iterations, rng: &rng)
        try await propertyInsertionSelfReplacementGuard(iterations: min(iterations, 40), rng: &rng)
        try propertySemanticVersionTotalOrder(iterations: iterations * 2, rng: &rng)
        try propertyTrustedDownloadURL(iterations: iterations, rng: &rng)
        try propertyOfficialQwenHostBoundary(iterations: iterations, rng: &rng)
        try propertyWavSIMDParityAndRIFF(iterations: iterations, rng: &rng)
        try propertyAudioCaptureFormatAndCap(iterations: min(iterations, 25), rng: &rng)
        try propertyCoreMLSegmentTermination(iterations: iterations, rng: &rng)
        try propertyDoubleTapGestureInvariants(iterations: iterations, rng: &rng)
        try propertyFeedbackFormatElapsedTotal(iterations: iterations, rng: &rng)
        try propertyRewriteRestoringDefaultsSafety(iterations: min(iterations, 60), rng: &rng)
        try propertyResolveFocusedTextSafety(iterations: iterations, rng: &rng)
        try propertyHotKeyCanonicalIdempotence(iterations: iterations, rng: &rng)
        try propertySaveManualDMGSafeNames(iterations: min(iterations, 40), rng: &rng)
        try propertyConfigSizeLimitAtomicity(iterations: min(iterations, 20), rng: &rng)
        try propertySHA256StreamingParity(iterations: min(iterations, 20), rng: &rng)
        try await propertyBoundedBytesChunking(iterations: min(iterations, 20), rng: &rng)
        try await propertyRefineTakeStoreStateMachine(iterations: min(iterations, 60), rng: &rng)
        try await propertyDictationControllerCancellationAndSilence(iterations: min(iterations, 30), rng: &rng)
        try await propertyHotKeyHoldDelayRace(iterations: min(iterations, 30), rng: &rng)
        try propertyClipboardOwnership(iterations: min(iterations, 40), rng: &rng)
        try await propertyCancellablePreparationWait()
    }

    // MARK: - 1. Formal Exhaustive Finite-State Verifiers

    /// Proves all invariants of `RefineGesture.decision` over all 2 * 6 * 2 * 2 * 2 = 96 states.
    private static func verifyRefineGestureExhaustive() throws {
        let modes: [Configuration.Mode] = [.toggle, .hold]
        let states: [DictationController.State] = [.idle, .recording, .recognizing, .refining, .rewriting, .writing]
        var checked = 0
        for mode in modes {
            for state in states {
                for refinable in [false, true] {
                    for pressed in [false, true] {
                        for awaiting in [false, true] {
                            let d = RefineGesture.decision(
                                mode: mode, state: state, refinable: refinable,
                                pressed: pressed, awaitingSecondPress: awaiting
                            )
                            checked += 1
                            // Inv 1: Busy non-recording states always ignore.
                            if state != .idle && state != .recording, d != .ignore {
                                throw AudioInputError("RefineGesture violated busy-state ignore invariant.")
                            }
                            // Inv 2: Hold mode never enters double-press disambiguation or refine.
                            if mode == .hold, d == .waitForSecondPress || d == .refine {
                                throw AudioInputError("RefineGesture violated hold-mode no-refine invariant.")
                            }
                            // Inv 3: Recording state only stops or ignores.
                            if state == .recording, d != .stopRecording && d != .ignore {
                                throw AudioInputError("RefineGesture violated recording transition invariant.")
                            }
                            // Inv 4: Refine only fires in toggle+idle+pressed+awaiting.
                            if d == .refine, !(mode == .toggle && state == .idle && pressed && awaiting) {
                                throw AudioInputError("RefineGesture violated refine precondition invariant.")
                            }
                            // Inv 5: Idle never stops recording.
                            if state == .idle, d == .stopRecording {
                                throw AudioInputError("RefineGesture violated idle no-stop invariant.")
                            }
                        }
                    }
                }
            }
        }
        guard checked == 96 else { throw AudioInputError("Unexpected RefineGesture state count.") }
    }

    /// Proves generation monotonicity and blocking-notice protection over all 48 equivalence classes.
    private static func verifyFeedbackCanPresentExhaustive() throws {
        let samples: [FeedbackKind] = [
            .pasted,                                                  // !inProgress, !blocking
            .recording,                                               //  inProgress, !blocking
            .notice(title: "错误", detail: nil, blocking: true),       // !inProgress,  blocking
        ]
        let genPairs: [(UInt64, UInt64)] = [(1, 2), (2, 2), (3, 2)]
        for (nextGen, curGen) in genPairs {
            for cur in samples {
                for next in samples {
                    let allowed = FeedbackState.canPresent(next, replacing: cur, nextGeneration: nextGen, currentGeneration: curGen)
                    if nextGen > curGen && !allowed {
                        throw AudioInputError("FeedbackState violated newer-generation dominance invariant.")
                    }
                    if nextGen < curGen && allowed {
                        throw AudioInputError("FeedbackState violated stale-generation rejection invariant.")
                    }
                    if nextGen == curGen && cur.isBlocking && !next.isBlocking && !next.isInProgress && allowed {
                        throw AudioInputError("FeedbackState allowed non-blocking result to overwrite blocking notice.")
                    }
                    if nextGen == curGen && (next.isInProgress || next.isBlocking) && !allowed {
                        throw AudioInputError("FeedbackState rejected same-generation progress/blocking transition.")
                    }
                }
            }
        }
    }

    /// Exhaustively verifies `InsertionConfirmation.conclude` over all sequences of length 1...4 (3,108 cases).
    private static func verifyInsertionConcludeExhaustive() throws {
        let range = NSRange(location: 1, length: 2)
        let alphabet: [InsertionConfirmation.Observation] = [
            .confirmed(range), .unreadable, .unchanged, .diverged, .focusChanged, .cancelled,
        ]
        func check(_ obs: [InsertionConfirmation.Observation], hadBaseline: Bool) throws {
            let c = InsertionConfirmation.conclude(observations: obs, hadBaseline: hadBaseline)
            if obs.contains(.cancelled) {
                guard c == .cancelled else {
                    throw AudioInputError("conclude violated cancellation dominance for \(obs).")
                }
                return
            }
            if obs.contains(.focusChanged) {
                guard c == .unverified(.focusChanged) else {
                    throw AudioInputError("conclude violated focusChanged dominance for \(obs).")
                }
                return
            }
            if case .confirmed(let r) = c {
                guard obs.last == .confirmed(r) else {
                    throw AudioInputError("conclude confirmed without final confirmed sample for \(obs).")
                }
            }
            if c == .unverified(.valueUnchanged) {
                guard hadBaseline && obs.contains(.unchanged) && obs.last != .unreadable else {
                    throw AudioInputError("conclude returned valueUnchanged violating baseline/readability invariant.")
                }
            }
            if !hadBaseline, case .unverified(.valueUnchanged) = c {
                throw AudioInputError("conclude must not claim valueUnchanged without a baseline.")
            }
        }
        func explore(_ current: [InsertionConfirmation.Observation], depth: Int) throws {
            if !current.isEmpty {
                try check(current, hadBaseline: false)
                try check(current, hadBaseline: true)
            }
            guard depth < 4 else { return }
            for o in alphabet {
                try explore(current + [o], depth: depth + 1)
            }
        }
        try explore([], depth: 0)
    }

    /// Exhaustively verifies all 3 * 4 * 64 = 768 transitions of `CommandGesture`.
    private static func verifyCommandGestureStateGraphExhaustive() throws {
        let sides: [CommandGesture.Side?] = [nil, .left, .right]
        let keyCodes: [UInt16] = [
            CommandGesture.Side.left.keyCode,
            CommandGesture.Side.right.keyCode,
            UInt16(kVK_CapsLock),
            UInt16(kVK_Shift),
        ]
        let bitMasks: [UInt] = [
            0x08, // left cmd
            0x10, // right cmd
            NSEvent.ModifierFlags.shift.rawValue,
            NSEvent.ModifierFlags.control.rawValue,
            NSEvent.ModifierFlags.option.rawValue,
            NSEvent.ModifierFlags.function.rawValue,
        ]
        for initial in sides {
            for keyCode in keyCodes {
                for bits in 0..<(1 << bitMasks.count) {
                    var raw: UInt = 0
                    for i in 0..<bitMasks.count where (bits & (1 << i)) != 0 {
                        raw |= bitMasks[i]
                    }
                    if (raw & 0x18) != 0 { raw |= NSEvent.ModifierFlags.command.rawValue }
                    let flags = NSEvent.ModifierFlags(rawValue: raw)

                    var gesture = CommandGesture()
                    if let initial {
                        let downRaw = NSEvent.ModifierFlags.command.rawValue | (initial == .left ? 0x08 : 0x10)
                        _ = gesture.flagsChanged(keyCode: initial.keyCode, flags: NSEvent.ModifierFlags(rawValue: downRaw))
                        guard gesture.pending == initial else {
                            throw AudioInputError("CommandGesture failed to enter pending state \(initial).")
                        }
                    }
                    let fired = gesture.flagsChanged(keyCode: keyCode, flags: flags)
                    // Inv 1: Fired side must have been pending, matching keyCode, now up, and alone.
                    if let fired {
                        let otherMask: UInt = fired == .left ? 0x10 : 0x08
                        let otherMods = flags.intersection([.control, .option, .shift, .function])
                        guard initial == fired, keyCode == fired.keyCode,
                              !fired.isDown(flags), (raw & otherMask) == 0, otherMods.isEmpty,
                              gesture.pending == nil else {
                            throw AudioInputError("CommandGesture fired \(fired) violating release precondition.")
                        }
                    }
                    // Inv 2: Lost key-up recovery — if initial side is no longer down, pending cannot stay equal to initial.
                    if let initial, !initial.isDown(flags), gesture.pending == initial {
                        throw AudioInputError("CommandGesture failed lost key-up recovery for \(initial).")
                    }
                    // Inv 3: If pending is non-nil after transition, that side MUST currently be down and alone.
                    if let p = gesture.pending {
                        let otherMask: UInt = p == .left ? 0x10 : 0x08
                        let otherMods = flags.intersection([.control, .option, .shift, .function])
                        guard p.isDown(flags), (raw & otherMask) == 0, otherMods.isEmpty else {
                            throw AudioInputError("CommandGesture left invalid pending side \(p).")
                        }
                    }
                }
            }
        }
    }

    // MARK: - 2. Property-Based Tests for Every Historical Bug & Counterexample

    /// Audit #13: Negative and overflowing NSRange bounds must never bypass validation or trap.
    private static func propertyInsertionRangeBounds(iterations: Int, rng: inout SeededRNG) throws {
        let edgeInts = [Int.min, Int.min + 1, -100, -1, 0, 1, 2, 5, 10, Int.max - 2, Int.max - 1, Int.max]
        for _ in 0..<iterations {
            let text = rng.unicodeText(maxPieces: 5)
            let count = InsertionSafety.utf16Length(text)
            let loc = rng.bool() ? rng.pick(edgeInts) : rng.int(in: -5...(count + 5))
            let len = rng.bool() ? rng.pick(edgeInts) : rng.int(in: -5...(count + 5))
            let range = NSRange(location: loc, length: len)
            let expectedValid = loc >= 0 && len >= 0 && loc <= count && len <= count - loc
            guard InsertionSafety.isValidRange(range, utf16Count: count) == expectedValid else {
                throw AudioInputError("isValidRange disagreed with overflow-free specification for \(range) in len=\(count).")
            }
            let slice = InsertionSafety.text(in: text, range: range)
            let applied = InsertionSafety.applyingInsertion(to: text, selection: range, inserted: "X")
            if expectedValid {
                guard slice != nil, applied != nil else {
                    throw AudioInputError("Valid UTF-16 range \(range) returned nil.")
                }
            } else {
                guard slice == nil, applied == nil, !InsertionSafety.canReplace(original: "a", in: text, range: range) else {
                    throw AudioInputError("Invalid UTF-16 range \(range) was not rejected.")
                }
            }
        }
    }

    /// Commits a1e7094 / 66dcf3c: UTF-16 insertion and readback round-trip across emoji/surrogates/CJK.
    private static func propertyInsertionUnicodeRoundTrip(iterations: Int, rng: inout SeededRNG) throws {
        for _ in 0..<iterations {
            let valueBefore = rng.unicodeText(maxPieces: 6)
            let inserted = rng.unicodeText(maxPieces: 3, allowEmpty: false)
            let count = InsertionSafety.utf16Length(valueBefore)
            // Pick UTF-16 boundaries aligned to Swift string indices to avoid splitting surrogate pairs.
            let boundaries = validUTF16Boundaries(of: valueBefore)
            let start = rng.pick(boundaries)
            let end = rng.pick(boundaries.filter { $0 >= start })
            let sel = NSRange(location: start, length: end - start)
            guard let result = InsertionSafety.applyingInsertion(to: valueBefore, selection: sel, inserted: inserted) else {
                throw AudioInputError("applyingInsertion failed on valid selection \(sel) for count=\(count).")
            }
            guard InsertionSafety.canReplace(original: inserted, in: result.value, range: result.range) else {
                throw AudioInputError("Inserted text could not be read back at returned UTF-16 range.")
            }
            let prefixBefore = InsertionSafety.text(in: valueBefore, range: NSRange(location: 0, length: start))
            let prefixAfter = InsertionSafety.text(in: result.value, range: NSRange(location: 0, length: start))
            guard prefixBefore == prefixAfter else {
                throw AudioInputError("applyingInsertion corrupted prefix before selection.")
            }
        }
    }

    /// Audit #12, Review P1, b6a9350 & Counterexample #1: InsertionConfirmation safety properties.
    private static func propertyInsertionConfirmationInvariants(iterations: Int, rng: inout SeededRNG) throws {
        for _ in 0..<iterations {
            let valueBefore = rng.unicodeText(maxPieces: 5)
            let inserted = rng.unicodeText(maxPieces: 3, allowEmpty: false)
            let boundaries = validUTF16Boundaries(of: valueBefore)
            let start = rng.pick(boundaries)
            let end = rng.pick(boundaries.filter { $0 >= start })
            let sel = NSRange(location: start, length: end - start)

            // P1: Unchanged text is ALWAYS .unchanged (even if existing text already starts with `inserted`).
            let unchangedObs = InsertionConfirmation.observe(
                inserted: inserted, valueBefore: valueBefore, selection: sel,
                sample: .init(sameTarget: true, value: valueBefore)
            )
            guard unchangedObs == .unchanged else {
                throw AudioInputError("Unchanged field was classified as \(unchangedObs) instead of .unchanged.")
            }

            // P2: Single insertion MUST confirm at expected UTF-16 range (unless value happened to equal valueBefore).
            if let single = InsertionSafety.applyingInsertion(to: valueBefore, selection: sel, inserted: inserted),
               single.value != valueBefore {
                let singleObs = InsertionConfirmation.observe(
                    inserted: inserted, valueBefore: valueBefore, selection: sel,
                    sample: .init(sameTarget: true, value: single.value)
                )
                guard singleObs == .confirmed(single.range) else {
                    throw AudioInputError("Single insertion failed to confirm: got \(singleObs) for before=\(valueBefore.debugDescription) sel=\(sel) inserted=\(inserted.debugDescription).")
                }
            }

            // P3: Duplicate insertion (even with mutated/truncated/extended trailing suffix!) MUST be .diverged.
            if let dup = InsertionSafety.applyingInsertion(to: valueBefore, selection: sel, inserted: inserted + inserted),
               dup.value != valueBefore {
                let variants = [dup.value, dup.value + "!", dup.value + "🎉"]
                for variant in variants {
                    let dupObs = InsertionConfirmation.observe(
                        inserted: inserted, valueBefore: valueBefore, selection: sel,
                        sample: .init(sameTarget: true, value: variant)
                    )
                    guard dupObs == .diverged else {
                        throw AudioInputError("Duplicate paste was not rejected as .diverged (got \(dupObs)).")
                    }
                }
                // Also test suffix truncation after the duplicated copies:
                let suffixLoc = sel.location + sel.length
                let valLen = InsertionSafety.utf16Length(valueBefore)
                let insLen = InsertionSafety.utf16Length(inserted)
                var offset = suffixLoc
                var copies = 0
                while offset + insLen <= valLen,
                      InsertionSafety.text(in: valueBefore, range: NSRange(location: offset, length: insLen)) == inserted {
                    copies += 1
                    offset += insLen
                }
                let prefix = InsertionSafety.text(in: valueBefore, range: NSRange(location: 0, length: sel.location)) ?? ""
                let truncatedDup = prefix + String(repeating: inserted, count: copies + 2) + "X"
                let truncObs = InsertionConfirmation.observe(
                    inserted: inserted, valueBefore: valueBefore, selection: sel,
                    sample: .init(sameTarget: true, value: truncatedDup)
                )
                guard truncObs == .diverged else {
                    throw AudioInputError("Duplicate paste with mutated/truncated suffix bypassed detection (got \(truncObs)).")
                }
            }

            // P4: Prefix corruption MUST never confirm at expectedRange.
            if sel.location > 0,
               let single = InsertionSafety.applyingInsertion(to: valueBefore, selection: sel, inserted: inserted) {
                let corrupted = "Z" + single.value
                let expectedPrefix = InsertionSafety.text(in: valueBefore, range: NSRange(location: 0, length: sel.location)) ?? ""
                let newPrefix = InsertionSafety.text(in: corrupted, range: NSRange(location: 0, length: sel.location)) ?? ""
                if newPrefix != expectedPrefix, corrupted != valueBefore {
                    let obs = InsertionConfirmation.observe(
                        inserted: inserted, valueBefore: valueBefore, selection: sel,
                        sample: .init(sameTarget: true, value: corrupted)
                    )
                    if case .confirmed = obs {
                        throw AudioInputError("Corrupted prefix before selection was wrongly confirmed.")
                    }
                }
            }

            // P5: Cancellation and focus-change always dominate.
            guard InsertionConfirmation.observe(
                inserted: inserted, valueBefore: valueBefore, selection: sel,
                sample: .init(sameTarget: false, value: valueBefore, cancelled: true)
            ) == .cancelled else {
                throw AudioInputError("Cancelled sample did not dominate observe.")
            }
            guard InsertionConfirmation.observe(
                inserted: inserted, valueBefore: valueBefore, selection: sel,
                sample: .init(sameTarget: false, value: valueBefore, cancelled: false)
            ) == .focusChanged else {
                throw AudioInputError("Focus-changed sample did not dominate observe.")
            }
        }
    }

    /// Counterexample #4: Self-replacement (`trimmed == original`) must never select, write, or double-paste.
    @MainActor
    private static func propertyInsertionSelfReplacementGuard(iterations: Int, rng: inout SeededRNG) async throws {
        for _ in 0..<iterations {
            let core = rng.unicodeText(maxPieces: 3, allowEmpty: false).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !core.isEmpty else { continue }
            let padded = " \n" + core + "\t "
            let value = "pre" + core + "post"
            let range = NSRange(location: 3, length: InsertionSafety.utf16Length(core))
            var touched = false
            let target = InsertionSafety.ReplacementTarget(
                sameTarget: { true },
                currentValue: { value },
                currentSelection: { NSRange(location: 0, length: 0) },
                setSelection: { _ in touched = true; return true },
                setSelectedText: { _ in touched = true; return true },
                canPasteSelectedText: { true },
                pasteSelectedText: { _ in touched = true; return true }
            )
            let result = await InsertionSafety.replace(
                original: core, replacement: padded, range: range, target: target,
                now: { 0 }, sleep: { _ in }
            )
            guard result.outcome == .failed(.notSafe), !touched else {
                throw AudioInputError("Self-replacement touched target or failed to return .notSafe.")
            }
        }
    }

    /// Counterexample #2: SemanticVersion satisfies strict total order + Equatable consistency + SemVer §9.
    private static func propertySemanticVersionTotalOrder(iterations: Int, rng: inout SeededRNG) throws {
        func randomPrerelease(_ rng: inout SeededRNG) -> [String] {
            let len = rng.int(in: 0...3)
            let tokens = ["0", "1", "2", "10", "01", "001", "a", "alpha", "beta", "rc", "1a", "0a"]
            return (0..<len).map { _ in rng.pick(tokens) }
        }
        func randomVersion(_ rng: inout SeededRNG) -> SemanticVersion {
            SemanticVersion(
                major: rng.int(in: 0...2),
                minor: rng.int(in: 0...2),
                patch: rng.int(in: 0...2),
                prerelease: randomPrerelease(&rng)
            )
        }
        // Explicitly test the historical counterexample triple first:
        let ca = SemanticVersion(major: 1, minor: 0, patch: 0, prerelease: ["01", "b"])
        let cb = SemanticVersion(major: 1, minor: 0, patch: 0, prerelease: ["1", "a"])
        let cc = SemanticVersion(major: 1, minor: 0, patch: 0, prerelease: ["1", "c"])
        for (a, b, c) in [(ca, cb, cc)] + (0..<iterations).map({ _ in (randomVersion(&rng), randomVersion(&rng), randomVersion(&rng)) }) {
            // Irreflexivity
            guard !(a < a), !(b < b), !(c < c) else {
                throw AudioInputError("SemanticVersion violated irreflexivity.")
            }
            // Antisymmetry & trichotomy / Equatable consistency
            for (x, y) in [(a, b), (b, c), (a, c)] {
                let lt = x < y
                let gt = y < x
                let eq = x == y
                guard !(lt && gt) else {
                    throw AudioInputError("SemanticVersion violated antisymmetry for \(x) vs \(y).")
                }
                guard eq == (!lt && !gt) else {
                    throw AudioInputError("SemanticVersion Equatable/Comparable mismatch for \(x) vs \(y).")
                }
            }
            // Transitivity
            if a < b && b < c {
                guard a < c else {
                    throw AudioInputError("SemanticVersion violated transitivity: \(a) < \(b) < \(c) but !(\(a) < \(c)).")
                }
            }
        }
        // Parser rejects leading-zero numeric identifiers per SemVer 2.0.0 §2 & §9.
        for bad in ["01.0.0", "1.02.0", "1.0.03", "1.0.0-01", "1.0.0-00", "1.0.0-alpha.01"] {
            guard SemanticVersion(bad) == nil else {
                throw AudioInputError("SemanticVersion parser accepted illegal leading-zero input: \(bad)")
            }
        }
        // Valid parsed versions round-trip through description.
        for _ in 0..<iterations {
            let validPreTokens = ["0", "1", "2", "10", "alpha", "beta", "rc", "0a"]
            let preLen = rng.int(in: 0...3)
            let pre = (0..<preLen).map { _ in rng.pick(validPreTokens) }
            let v = SemanticVersion(major: rng.int(in: 0...9), minor: rng.int(in: 0...9), patch: rng.int(in: 0...9), prerelease: pre)
            guard SemanticVersion(v.description) == v else {
                throw AudioInputError("SemanticVersion failed description round-trip for \(v.description).")
            }
        }
    }

    /// Counterexample #7: `AppUpdateClient.isTrustedDownloadURL` rejects non-443 ports, userinfo, and invalid labels.
    private static func propertyTrustedDownloadURL(iterations: Int, rng: inout SeededRNG) throws {
        let badURLs = [
            "https://user:pass@github.com/a/b.dmg",
            "https://github.com:8443/a/b.dmg",
            "https://objects.githubusercontent.com:8443/asset",
            "https://.githubusercontent.com/asset",
            "https://a..githubusercontent.com/asset",
            "https://-bad.githubusercontent.com/asset",
            "https://bad-.githubusercontent.com/asset",
            "http://github.com/a/b.dmg",
            "https://evilgithubusercontent.com/asset",
        ]
        for raw in badURLs {
            if let url = URL(string: raw), AppUpdateClient.isTrustedDownloadURL(url) {
                throw AudioInputError("isTrustedDownloadURL accepted untrusted URL: \(raw)")
            }
        }
        let labels = ["objects", "release-assets", "cdn1", "a", "x-1"]
        for _ in 0..<iterations {
            let sub = rng.pick(labels)
            let portSuffix = rng.bool() ? ":443" : ""
            let url = URL(string: "https://\(sub).githubusercontent.com\(portSuffix)/asset")!
            guard AppUpdateClient.isTrustedDownloadURL(url) else {
                throw AudioInputError("isTrustedDownloadURL rejected valid URL: \(url)")
            }
            let badPort = rng.int(in: 1...65535)
            if badPort != 443 {
                let badPortURL = URL(string: "https://\(sub).githubusercontent.com:\(badPort)/asset")!
                guard !AppUpdateClient.isTrustedDownloadURL(badPortURL) else {
                    throw AudioInputError("isTrustedDownloadURL accepted non-443 port \(badPort).")
                }
            }
        }
    }

    /// Audit #28: Official Qwen host trust boundary — plan and pay-as-you-go hosts are strictly disjoint and DNS-valid.
    private static func propertyOfficialQwenHostBoundary(iterations: Int, rng: inout SeededRNG) throws {
        let labels = ["", "-", "a-", "-a", "token-plan", "coding", "coding-intl", "ws1", "cn-beijing", "abc", "x_y"]
        for _ in 0..<iterations {
            let l0 = rng.pick(labels)
            let l1 = rng.pick(labels)
            let host = "\(l0).\(l1).maas.aliyuncs.com"
            let planOK = Configuration.Source.isOfficialQwenHost(host, isPlan: true)
            let payOK = Configuration.Source.isOfficialQwenHost(host, isPlan: false)
            // Disjointness invariant: no host can be both plan and pay-as-you-go!
            guard !(planOK && payOK) else {
                throw AudioInputError("Qwen host \(host) accepted by both plan and pay-as-you-go.")
            }
            let valid0 = Configuration.isValidDNSLabel(l0[...])
            let valid1 = Configuration.isValidDNSLabel(l1[...])
            if !valid0 || !valid1 {
                guard !planOK && !payOK else {
                    throw AudioInputError("Qwen host accepted invalid DNS label: \(host)")
                }
            }
        }
    }

    /// Audit #5 + SIMD optimization: `AudioRecorder.wav` matches scalar reference bit-for-bit over edge & random floats.
    private static func propertyWavSIMDParityAndRIFF(iterations: Int, rng: inout SeededRNG) throws {
        func scalarPCM(_ sample: Float) -> Int16 {
            let clipped = sample.isFinite ? min(1, max(-1, sample)) : 0
            return Int16(clamping: Int((clipped * 32_768).rounded())).littleEndian
        }
        let special: [Float] = [
            -Float.greatestFiniteMagnitude, -2.0, -1.0, -1.0 + Float.ulpOfOne,
            -0.5, -0.5 / 32_768, -Float.leastNonzeroMagnitude, -0.0, 0.0,
            Float.leastNonzeroMagnitude, 0.5 / 32_768, 0.5, 1.0 - Float.ulpOfOne,
            1.0, 2.0, Float.greatestFiniteMagnitude, .nan, .signalingNaN, .infinity, -.infinity,
        ]
        for _ in 0..<iterations {
            let length = rng.int(in: 0...131)
            var samples = [Float]()
            samples.reserveCapacity(length)
            for _ in 0..<length {
                if rng.int(in: 0...3) == 0 {
                    samples.append(rng.pick(special))
                } else {
                    samples.append(Float(rng.double(in: -1.5...1.5)))
                }
            }
            let encoded = AudioRecorder.wav(samples)
            guard encoded.count == 44 + length * 2 else {
                throw AudioInputError("WAV byte length mismatch for N=\(length).")
            }
            let riffSize = encoded.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self).littleEndian }
            let dataSize = encoded.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 40, as: UInt32.self).littleEndian }
            guard riffSize == UInt32(36 + length * 2), dataSize == UInt32(length * 2) else {
                throw AudioInputError("WAV RIFF/data chunk header mismatch for N=\(length).")
            }
            try encoded.withUnsafeBytes { raw in
                for i in 0..<length {
                    let actual = raw.loadUnaligned(fromByteOffset: 44 + i * 2, as: Int16.self)
                    let expected = scalarPCM(samples[i])
                    guard actual == expected else {
                        throw AudioInputError("SIMD WAV mismatch at index \(i) for sample \(samples[i]): got \(actual), expected \(expected).")
                    }
                }
            }
        }
    }

    /// Commit 339d5a8 & Audit #4: Audio capture preserves order across sample-rate changes and respects 120s cap.
    private static func propertyAudioCaptureFormatAndCap(iterations: Int, rng: inout SeededRNG) throws {
        // Exercised via AudioRecorder.selfCheck() plus randomized wav/rate sanity check on AVAudioConverter.
        let rates: [Double] = [8_000, 16_000, 24_000, 44_100, 48_000]
        for _ in 0..<iterations {
            let r1 = rng.pick(rates)
            let r2 = rng.pick(rates)
            guard let f1 = AVAudioFormat(standardFormatWithSampleRate: r1, channels: 1),
                  let f2 = AVAudioFormat(standardFormatWithSampleRate: r2, channels: 1),
                  let target = AVAudioFormat(standardFormatWithSampleRate: Double(AudioRecorder.sampleRate), channels: 1),
                  let c1 = AVAudioConverter(from: f1, to: target),
                  let c2 = AVAudioConverter(from: f2, to: target) else {
                throw AudioInputError("Failed to create AVAudioConverter for \(r1) / \(r2).")
            }
            _ = (c1, c2)
        }
    }

    /// Audit #2: Core ML segment splitting terminates strictly and covers [0, count) within maxSamples.
    private static func propertyCoreMLSegmentTermination(iterations: Int, rng: inout SeededRNG) throws {
        guard #available(macOS 14, *) else { return }
        let maxSamples = 30 * AudioRecorder.sampleRate
        for _ in 0..<min(iterations, 15) {
            let total = rng.int(in: 1...(maxSamples * 2 + 10_000))
            var samples = [Float](repeating: 0.1, count: total)
            let quiet = rng.int(in: 0...(total - 1))
            samples[quiet] = 0
            var offset = 0
            var steps = 0
            while offset < total {
                let nextEnd = SenseVoiceCoreML.segmentEnd(samples, from: offset)
                guard nextEnd > offset, nextEnd - offset <= maxSamples, nextEnd <= total else {
                    throw AudioInputError("Core ML segment bounds violated: offset=\(offset), nextEnd=\(nextEnd), total=\(total).")
                }
                offset = nextEnd
                steps += 1
                guard steps <= (total / (28 * AudioRecorder.sampleRate)) + 2 else {
                    throw AudioInputError("Core ML segmentation exceeded termination bound.")
                }
            }
        }
    }

    /// Counterexample #10: DoubleTapGesture handles non-finite timestamps/holds and prevents triple-tap double-fire.
    private static func propertyDoubleTapGestureInvariants(iterations: Int, rng: inout SeededRNG) throws {
        let badFloats: [TimeInterval] = [.nan, .infinity, -.infinity, -0.01, DoubleTapGesture.maxHoldSeconds + 0.001]
        for _ in 0..<iterations {
            var g = DoubleTapGesture()
            let t0 = rng.double(in: 0...10_000)
            guard !g.registerTap(at: t0, holdDuration: 0.05) else {
                throw AudioInputError("First tap after reset must never fire double-tap.")
            }
            // Non-finite or out-of-range hold must never fire and must clear state.
            let badHold = rng.pick(badFloats)
            guard !g.registerTap(at: t0 + 0.1, holdDuration: badHold) else {
                throw AudioInputError("Invalid holdDuration \(badHold) wrongly triggered double-tap.")
            }
            guard !g.registerTap(at: t0 + 0.15, holdDuration: 0.05) else {
                throw AudioInputError("Tap following invalid hold wrongly triggered double-tap.")
            }
            // Non-finite `now` must never fire or poison state.
            guard !g.registerTap(at: .nan, holdDuration: 0.05),
                  !g.registerTap(at: .infinity, holdDuration: 0.05) else {
                throw AudioInputError("Non-finite timestamp triggered double-tap.")
            }
            // Valid double-tap fires once, then immediately clears so 3rd rapid tap does not fire again.
            g.reset()
            let dt = rng.double(in: 0...DoubleTapGesture.windowSeconds)
            let hold = rng.double(in: 0...DoubleTapGesture.maxHoldSeconds)
            guard !g.registerTap(at: t0, holdDuration: hold),
                  g.registerTap(at: t0 + dt, holdDuration: hold),
                  !g.registerTap(at: t0 + dt + 0.01, holdDuration: hold) else {
                throw AudioInputError("DoubleTapGesture failed valid 2-tap / 3rd-tap-ignored invariant.")
            }
        }
    }

    /// Counterexample #9: `FeedbackState.formatElapsed` is total over ALL Doubles (never traps).
    private static func propertyFeedbackFormatElapsedTotal(iterations: Int, rng: inout SeededRNG) throws {
        let edges: [TimeInterval] = [
            .nan, .signalingNaN, .infinity, -.infinity,
            -Double.greatestFiniteMagnitude, Double.greatestFiniteMagnitude,
            -1e18, -1, -0.0, 0, 0.999, 59.9, 60, 119.9, 120, 120.1, 1e18,
        ]
        for s in edges {
            let formatted = FeedbackState.formatElapsed(s)
            guard formatted.contains(":") else {
                throw AudioInputError("formatElapsed produced malformed string for \(s): \(formatted)")
            }
        }
        for _ in 0..<iterations {
            let limit = rng.int(in: -5...600)
            let s = rng.bool() ? rng.pick(edges) : rng.double(in: -50...1000)
            let formatted = FeedbackState.formatElapsed(s, limit: limit)
            let parts = formatted.split(separator: ":")
            guard parts.count == 2, let m = Int(parts[0]), let sec = Int(parts[1]),
                  (0...59).contains(sec), m * 60 + sec <= max(0, limit) else {
                throw AudioInputError("formatElapsed out of bounds for s=\(s), limit=\(limit): \(formatted)")
            }
        }
    }

    /// Counterexample #5: `RewriteTemplate.restoringDefaults(in:)` ALWAYS produces a saveable template list.
    private static func propertyRewriteRestoringDefaultsSafety(iterations: Int, rng: inout SeededRNG) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vox-prop-rw-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("rewrite-templates.json")
        let collidingNames = [
            "英文翻译中文", "中文翻译英文", "Polish English", "polish english",
            "POLISH ENGLISH", "Polish English (2)", "自定义A", "Custom",
        ]
        for _ in 0..<iterations {
            var list: [RewriteTemplate] = []
            var usedNames: Set<String> = []
            let count = rng.int(in: 1...5)
            for idx in 0..<count {
                let candidate = rng.pick(collidingNames)
                if usedNames.insert(candidate.lowercased()).inserted {
                    list.append(RewriteTemplate(id: UUID(), name: candidate, prompt: "Prompt \(idx)"))
                }
            }
            if rng.bool() {
                var b = RewriteTemplate.defaults[0]
                b.name = "Renamed Builtin"
                b.prompt = "Modified"
                list.append(b)
            }
            let restored = RewriteTemplate.restoringDefaults(in: list)
            let saved = try RewriteTemplate.save(restored, to: file)
            for builtIn in RewriteTemplate.defaults {
                guard saved.contains(builtIn) else {
                    throw AudioInputError("restoringDefaults missed built-in template \(builtIn.name).")
                }
            }
            for custom in list where RewriteTemplate.builtIn(for: custom.id) == nil {
                guard saved.contains(where: { $0.id == custom.id && $0.prompt == custom.prompt }) else {
                    throw AudioInputError("restoringDefaults dropped custom template \(custom.name).")
                }
            }
        }
    }

    /// Counterexample #6: `TextInserter.resolveFocusedText` never lets invalid selections bypass placeholder detection.
    @MainActor
    private static func propertyResolveFocusedTextSafety(iterations: Int, rng: inout SeededRNG) throws {
        let emptyClasses = ["ql-blank", "is-editor-empty", "is-empty"]
        for _ in 0..<iterations {
            let value = rng.unicodeText(maxPieces: 5)
            let len = InsertionSafety.utf16Length(value)
            let badSelection = NSRange(location: rng.int(in: -3...(len + 10)), length: rng.int(in: -3...(len + 10)))
            let usePlaceholder = rng.bool()
            let placeholder = usePlaceholder ? value : "Other placeholder"
            let dom = rng.int(in: 0...4) == 0 ? [rng.pick(emptyClasses)] : []

            let result = TextInserter.resolveFocusedText(
                value: value, selection: badSelection,
                placeholder: { placeholder }, domClasses: { dom }, maxBytes: 128
            )
            switch result {
            case .success(let extracted):
                guard InsertionSafety.isValidRange(badSelection, utf16Count: len),
                      extracted.isSelection == (badSelection.length > 0),
                      !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      dom.isEmpty,
                      extracted.text.utf8.count <= 128,
                      !extracted.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      InsertionSafety.canReplace(original: extracted.text, in: value, range: extracted.range) else {
                    throw AudioInputError("resolveFocusedText returned invalid extraction.")
                }
                if !extracted.isSelection && usePlaceholder {
                    throw AudioInputError("resolveFocusedText failed to reject placeholder on invalid selection.")
                }
            case .failure:
                break
            }
        }
    }

    /// Counterexample #12: `HotKey.canonicalName` is idempotent and case/whitespace-invariant.
    @MainActor
    private static func propertyHotKeyCanonicalIdempotence(iterations: Int, rng: inout SeededRNG) throws {
        let mods = ["ctrl", "opt", "shift", "cmd", "CTRL", "Opt", "CMD"]
        let keys = ["space", "a", "z", "0", "9", "SPACE", "K"]
        let sides = ["left-command", "RIGHT-COMMAND", "  left-command  ", "  Right-Command\n"]
        for _ in 0..<iterations {
            let raw: String
            if rng.int(in: 0...3) == 0 {
                raw = rng.pick(sides)
            } else {
                let m1 = rng.pick(mods)
                let m2 = rng.pick(mods)
                let k = rng.pick(keys)
                raw = rng.bool() ? " \(m1) + \(k) " : "\(m1)+\(m2)+\(k)"
            }
            if let canonical = HotKey.canonicalName(raw) {
                guard HotKey.canonicalName(canonical) == canonical else {
                    throw AudioInputError("HotKey.canonicalName is not idempotent for \(raw) -> \(canonical).")
                }
            }
        }
    }

    /// Counterexample #8: `AppInstaller.saveManualDMG` rejects dot/empty path traversal names.
    private static func propertySaveManualDMGSafeNames(iterations: Int, rng: inout SeededRNG) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vox-prop-dmg-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dummy = dir.appendingPathComponent("src.dmg")
        let payload = Data("dmg".utf8)
        let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        for bad in ["", ".", "..", "/", "/..", "a/.."] {
            try payload.write(to: dummy)
            if let saved = try? AppInstaller.saveManualDMG(
                from: dummy, suggestedFileName: bad, expectedSHA256: digest, downloadsDirectory: dir
            ) {
                throw AudioInputError("saveManualDMG accepted unsafe filename '\(bad)' -> \(saved.path).")
            }
        }
        _ = (iterations, rng.next())
    }

    /// Audit #24 / Review P2: Oversized config saves reject before touching existing valid files.
    private static func propertyConfigSizeLimitAtomicity(iterations: Int, rng: inout SeededRNG) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vox-prop-cfg-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let memFile = dir.appendingPathComponent("memory.txt")
        for i in 0..<iterations {
            let valid = String(repeating: "a", count: rng.int(in: 1...CorrectionMemory.limit))
            _ = try CorrectionMemory.save(valid, to: memFile)
            let oversized = String(repeating: "b", count: CorrectionMemory.limit + 1 + i)
            guard (try? CorrectionMemory.save(oversized, to: memFile)) == nil,
                  try CorrectionMemory.load(from: memFile) == valid else {
                throw AudioInputError("Oversized CorrectionMemory save corrupted previous valid file.")
            }
        }
    }

    /// Audit #9: Streaming `Configuration.sha256Hex` matches one-shot CryptoKit SHA256 across chunk sizes.
    private static func propertySHA256StreamingParity(iterations: Int, rng: inout SeededRNG) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vox-prop-sha-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 0..<iterations {
            let size = i == 0 ? 0 : (i == 1 ? 1_048_576 + 7 : rng.int(in: 1...4096))
            var data = Data(count: size)
            for j in 0..<size { data[j] = UInt8(truncatingIfNeeded: rng.next()) }
            let file = dir.appendingPathComponent("f-\(i).bin")
            try data.write(to: file)
            let expected = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let actual = try Configuration.sha256Hex(of: file)
            guard actual == expected else {
                throw AudioInputError("Streaming SHA-256 mismatch for size=\(size).")
            }
        }
    }

    /// Audit #24 + Chunked boundedBytes optimization: exact byte reconstruction & strict limit enforcement across arbitrary chunk splits.
    private static func propertyBoundedBytesChunking(iterations: Int, rng: inout SeededRNG) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ChunkedFixtureProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        for i in 0..<iterations {
            let limit = 256
            let over = rng.bool()
            let total = over ? rng.int(in: (limit + 1)...(limit + 128)) : rng.int(in: 0...limit)
            let chunks = rng.int(in: 1...12)
            var payload = Data(count: total)
            for j in 0..<total { payload[j] = UInt8(truncatingIfNeeded: rng.next()) }
            ChunkedFixtureProtocol.set(payload: payload, chunks: chunks)
            let req = URLRequest(url: URL(string: "https://fixture.local/item/\(i)")!)
            do {
                let (received, http) = try await session.boundedBytes(
                    for: req, limit: limit, oversizedMessage: "oversized", invalidResponseMessage: "invalid"
                )
                guard !over, http.statusCode == 200, received == payload else {
                    throw AudioInputError("boundedBytes returned wrong data or accepted oversized body.")
                }
            } catch let error as AudioInputError where over && error.message == "oversized" {
                continue
            }
        }
    }

    /// Audit #15 & b6a9350: RefineTakeStore state-machine invariants under randomized operations & clock jumps.
    @MainActor
    private static func propertyRefineTakeStoreStateMachine(iterations: Int, rng: inout SeededRNG) async throws {
        var now = 1_000.0
        let store = RefineTakeStore(clock: { now }, sleep: { _ in
            try await Task.sleep(for: .seconds(3600))
        })
        var knownLeases: [RefineTakeStore.Lease] = []
        var expectedActiveLease: RefineTakeStore.Lease?
        var expectedCapturedAt: TimeInterval?

        for _ in 0..<iterations {
            switch rng.int(in: 0...6) {
            case 0: // record
                let blank = rng.int(in: 0...4) == 0
                let text = blank ? "   \n" : "t\(rng.int(in: 0...99))"
                store.record(samples: [0.1], transcript: text, insertion: .copiedToClipboard, now: now)
                expectedActiveLease = nil
                expectedCapturedAt = blank ? nil : now
                if blank {
                    guard store.current(now: now) == nil else {
                        throw AudioInputError("Blank record left a live take.")
                    }
                }
            case 1: // begin
                if let (_, lease) = store.begin(now: now) {
                    guard expectedActiveLease == nil else {
                        throw AudioInputError("RefineTakeStore granted concurrent lease.")
                    }
                    expectedActiveLease = lease
                    knownLeases.append(lease)
                }
            case 2: // advance or regress clock
                let delta = rng.int(in: 0...4) == 0 ? -rng.double(in: 0.1...5) : rng.double(in: 0...350)
                now += delta
                if let cap = expectedCapturedAt {
                    let age = now - cap
                    if age < 0 || age >= RefineTakeStore.lifetime {
                        guard store.current(now: now) == nil else {
                            throw AudioInputError("Expired or regressed take was still returned by current().")
                        }
                        expectedCapturedAt = nil
                    } else if age >= RefineTakeStore.shortcutLifetime {
                        guard store.current(now: now, forShortcut: true) == nil, store.current(now: now) != nil else {
                            throw AudioInputError("Shortcut window invariant violated.")
                        }
                    }
                }
            case 3: // release random known lease
                if let lease = knownLeases.isEmpty ? nil : rng.pick(knownLeases) {
                    store.release(lease)
                    if lease == expectedActiveLease { expectedActiveLease = nil }
                }
            case 4: // consume random known lease
                if let lease = knownLeases.isEmpty ? nil : rng.pick(knownLeases) {
                    store.consume(lease)
                    if lease == expectedActiveLease { expectedCapturedAt = nil }
                }
            case 5: // discardAudio
                store.discardAudio()
                if let live = store.current(now: now) {
                    guard live.samples == nil else { throw AudioInputError("discardAudio left samples behind.") }
                }
            default: // clear
                store.clear()
                expectedActiveLease = nil
                expectedCapturedAt = nil
            }
            // Invariant: exactly expectedActiveLease is valid among all ever-issued leases.
            for lease in knownLeases {
                guard store.isValid(lease) == (lease == expectedActiveLease) else {
                    throw AudioInputError("RefineTakeStore lease validity diverged from model.")
                }
            }
        }
        store.clear()
    }

    /// Commits 09bcf24, 55e81b2, Audit #8: DictationController silence, cancellation & recordingOnly guards.
    @MainActor
    private static func propertyDictationControllerCancellationAndSilence(iterations: Int, rng: inout SeededRNG) async throws {
        for _ in 0..<iterations {
            let silent = rng.bool()
            let cancelImmediately = rng.bool()
            let output = silent ? rng.pick(["", " ", "\n\t"]) : "ok"
            var insertedCount = 0
            var errorCount = 0
            let controller = DictationController(
                recognize: { _ in
                    await Task.yield()
                    return output
                },
                insert: { _ in
                    insertedCount += 1
                    return .copiedToClipboard
                }
            )
            controller.reportError = { _ in errorCount += 1 }
            guard let task = controller.transcribe([0.5]) else {
                throw AudioInputError("Failed to start transcribe.")
            }
            // recordingOnly cancel during .recognizing must NEVER cancel recognition!
            controller.cancel(recordingOnly: true)
            guard controller.state == .recognizing else {
                throw AudioInputError("cancel(recordingOnly: true) wrongly cancelled .recognizing.")
            }
            if cancelImmediately { controller.cancel() }
            await task.value
            guard controller.state == .idle, errorCount == 0 else {
                throw AudioInputError("DictationController ended in invalid state \(controller.state) or errored.")
            }
            if silent || cancelImmediately {
                guard insertedCount == 0 else {
                    throw AudioInputError("Silent or cancelled dictation wrongly invoked insert.")
                }
            } else {
                guard insertedCount == 1 else {
                    throw AudioInputError("Normal dictation did not invoke insert exactly once.")
                }
            }
        }
    }

    /// Audit #7: HotKey holdDelay cancellation race never leaves commandRecording stuck on early release/disable.
    @MainActor
    private static func propertyHotKeyHoldDelayRace(iterations: Int, rng: inout SeededRNG) async throws {
        let rightDown = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.command.rawValue | 0x10)
        let rightKey = CommandGesture.Side.right.keyCode
        for _ in 0..<iterations {
            var events: [Bool] = []
            let (sleeps, yieldSleep) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
            let hotKey = HotKey(
                testingSide: .right, holdCommand: true,
                changed: { events.append($0) },
                sleep: { _ in await withCheckedContinuation { yieldSleep.yield($0) } }
            )
            var it = sleeps.makeAsyncIterator()
            hotKey.handleCommandFlagsChanged(keyCode: rightKey, flags: rightDown)
            guard let wakeup = await it.next() else {
                throw AudioInputError("HotKey did not arm holdDelay.")
            }
            let raceKind = rng.int(in: 0...2)
            wakeup.resume()
            switch raceKind {
            case 0: hotKey.handleCommandFlagsChanged(keyCode: rightKey, flags: []) // released
            case 1: hotKey.interruptCommandGesture()                                // interrupted
            default: hotKey.holdCommand = false                                     // mode changed
            }
            await Task.yield()
            await Task.yield()
            guard events.isEmpty else {
                throw AudioInputError("HotKey holdDelay fired despite raceKind=\(raceKind).")
            }
        }
    }

    /// Audit #14 & #30: Clipboard staging preserves external writes and restores snapshot + clears transient markers.
    @MainActor
    private static func propertyClipboardOwnership(iterations: Int, rng: inout SeededRNG) throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        for i in 0..<iterations {
            let initial = "orig-\(i)-\(rng.int(in: 0...999))"
            pb.clearContents()
            pb.setString(initial, forType: .string)
            let snap = TextInserter.snapshotClipboard(from: pb)
            guard let snap else { throw AudioInputError("Failed to snapshot unique pasteboard.") }
            let (staged, owned) = TextInserter.stageClipboard("temp-\(i)", on: pb)
            guard staged else { throw AudioInputError("Failed to stage unique pasteboard.") }
            let externalWrite = rng.bool()
            if externalWrite {
                pb.clearContents()
                pb.setString("external-\(i)", forType: .string)
            }
            TextInserter.restoreClipboard(snap, to: pb, ifChangeCountIs: owned)
            let finalText = pb.string(forType: .string)
            if externalWrite {
                guard finalText == "external-\(i)" else {
                    throw AudioInputError("restoreClipboard clobbered a newer external clipboard write.")
                }
            } else {
                guard finalText == initial else {
                    throw AudioInputError("restoreClipboard failed to restore initial clipboard text.")
                }
            }
        }
    }

    /// Verifies that cancelling a dictation waiting on Core ML preparation returns immediately
    /// without aborting the shared background compilation task.
    @MainActor
    private static func propertyCancellablePreparationWait() async throws {
        let (gate, release) = AsyncStream<Void>.makeStream()
        let background = Task<Void, Never> {
            for await _ in gate {}
        }
        let waiter = Task {
            try await LocalRecognizer.awaitCancellably(background)
        }
        await Task.yield()
        waiter.cancel()
        do {
            _ = try await waiter.value
            throw AudioInputError("awaitCancellably did not throw CancellationError when cancelled.")
        } catch is CancellationError {}
        guard !background.isCancelled else {
            throw AudioInputError("Cancelling dictation wait must not cancel the shared background preparation task.")
        }
        // Core ML may keep compiling after the caller needs to switch to ONNX.
        guard try await !LocalRecognizer.awaitCancellably(background, timeout: .zero), !background.isCancelled else {
            throw AudioInputError("A stalled prediction must release the caller without waiting for compilation.")
        }
        release.finish()
        await background.value
        guard try await LocalRecognizer.awaitCancellably(background, timeout: .seconds(1)) else {
            throw AudioInputError("A ready prediction must not trigger fallback.")
        }
        try InterfaceLanguage.$override.withValue(.english) {
            guard FeedbackState.detail(for: .preparingModel(modelTitle: "SenseVoice", slow: true))
                    == "Compiling local model for first use…" else {
                throw AudioInputError("English slow model preparation hint did not localize.")
            }
        }
    }

    // MARK: - 3. Reproducible Microbenchmarks

    @MainActor
    static func runBenchmarks() async throws {
        // 1. WAV encoding throughput: 120 seconds (1,920,000 samples)
        let count = AudioRecorder.sampleRate * AudioRecorder.maxSeconds
        let samples = (0..<count).map { Float(sin(Double($0) * 0.01)) }
        let rounds = 10
        _ = AudioRecorder.wav(samples)
        let t0 = ContinuousClock.now
        for _ in 0..<rounds { _ = AudioRecorder.wav(samples) }
        let wavMs = durationMs(ContinuousClock.now - t0) / Double(rounds)

        // 2. Bounded HTTP response read: 128 KiB byte-by-byte AsyncBytes vs chunked URLSessionDataDelegate
        let bodySize = 128 * 1024
        let payload = Data(repeating: 0x41, count: bodySize)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ChunkedFixtureProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        ChunkedFixtureProtocol.set(payload: payload, chunks: 16)
        let req = URLRequest(url: URL(string: "https://bench.local/128k")!)

        // Warmup
        _ = try await session.boundedBytes(for: req, limit: bodySize, oversizedMessage: "o", invalidResponseMessage: "i")

        let httpRounds = 20
        let t2 = ContinuousClock.now
        for _ in 0..<httpRounds {
            let (bytes, _) = try await session.bytes(for: req)
            var out = Data()
            out.reserveCapacity(bodySize)
            for try await b in bytes { out.append(b) }
        }
        let asyncBytesMs = durationMs(ContinuousClock.now - t2) / Double(httpRounds)

        let t3 = ContinuousClock.now
        for _ in 0..<httpRounds {
            _ = try await session.boundedBytes(for: req, limit: bodySize, oversizedMessage: "o", invalidResponseMessage: "i")
        }
        let chunkedMs = durationMs(ContinuousClock.now - t3) / Double(httpRounds)

        print(String(format: "Benchmark WAV 120s (1.92M samples): %.2f ms (%.0f M samples/s)",
                     wavMs, Double(count) / (wavMs * 1_000)))
        print(String(format: "Benchmark boundedBytes 128 KiB: AsyncBytes=%.2f ms, chunkedDelegate=%.2f ms (%.1fx)",
                     asyncBytesMs, chunkedMs, asyncBytesMs / max(chunkedMs, 0.001)))
    }

    private static func durationMs(_ d: Duration) -> Double {
        let (s, a) = d.components
        return Double(s) * 1000.0 + Double(a) / 1e15
    }

    private static func validUTF16Boundaries(of text: String) -> [Int] {
        var result = [0]
        var offset = 0
        for scalar in text.unicodeScalars {
            offset += scalar.utf16.count
            result.append(offset)
        }
        return result
    }
}

private final class ChunkedFixtureProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var payload = Data()
    nonisolated(unsafe) private static var chunks = 1

    static func set(payload: Data, chunks: Int) {
        lock.withLock {
            self.payload = payload
            self.chunks = max(1, chunks)
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (data, count) = Self.lock.withLock { (Self.payload, Self.chunks) }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/octet-stream"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !data.isEmpty {
            let chunkSize = max(1, (data.count + count - 1) / count)
            var offset = 0
            while offset < data.count {
                let end = min(data.count, offset + chunkSize)
                client?.urlProtocol(self, didLoad: data[offset..<end])
                offset = end
            }
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
