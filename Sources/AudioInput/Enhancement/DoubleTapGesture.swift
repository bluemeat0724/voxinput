import Foundation

struct DoubleTapGesture {
    static let windowSeconds: TimeInterval = 0.35
    static let maxHoldSeconds: TimeInterval = 0.40

    private var lastTapAt: TimeInterval?

    mutating func registerTap(at now: TimeInterval, holdDuration: TimeInterval? = nil) -> Bool {
        guard now.isFinite else {
            lastTapAt = nil
            return false
        }
        if let holdDuration, !holdDuration.isFinite || holdDuration < 0 || holdDuration > Self.maxHoldSeconds {
            lastTapAt = nil
            return false
        }
        if let previous = lastTapAt, now >= previous, now - previous <= Self.windowSeconds {
            lastTapAt = nil
            return true
        }
        lastTapAt = now
        return false
    }

    mutating func reset() {
        lastTapAt = nil
    }
}
