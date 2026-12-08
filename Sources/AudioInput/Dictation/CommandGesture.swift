import AppKit
import Carbon

struct CommandGesture {
    enum Side: String {
        case left = "left-command"
        case right = "right-command"

        var label: InterfaceText { self == .left ? "左 Command" : "右 Command" }
        var keyCode: UInt16 { UInt16(self == .left ? kVK_Command : kVK_RightCommand) }
        // NX_DEVICELCMDKEYMASK and NX_DEVICERCMDKEYMASK in IOLLEvent.h.
        private var mask: UInt { self == .left ? 0x08 : 0x10 }
        private var opposite: Self { self == .left ? .right : .left }

        func isDown(_ flags: NSEvent.ModifierFlags) -> Bool {
            flags.rawValue & mask != 0
        }

        fileprivate func isAlone(_ flags: NSEvent.ModifierFlags) -> Bool {
            !opposite.isDown(flags) && flags.intersection([.control, .option, .shift, .function]).isEmpty
        }
    }

    private(set) var pending: Side?

    mutating func flagsChanged(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Side? {
        if let side = pending {
            if keyCode == side.keyCode && !side.isDown(flags) {
                pending = nil
                return side.isAlone(flags) ? side : nil
            }
            if !side.isDown(flags) {
                pending = nil
            } else {
                if !side.isAlone(flags) { pending = nil }
                return nil
            }
        }
        let side: Side = keyCode == Side.left.keyCode ? .left : .right
        if keyCode == side.keyCode && side.isDown(flags) && side.isAlone(flags) { pending = side }
        return nil
    }

    mutating func reset() { pending = nil }

    static func selfCheck() throws {
        var gesture = Self()
        let left = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.command.rawValue | 0x08)
        let right = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.command.rawValue | 0x10)
        for (side, flags) in [(Side.left, left), (.right, right)] {
            guard gesture.flagsChanged(keyCode: side.keyCode, flags: flags) == nil,
                  gesture.pending == side,
                  gesture.flagsChanged(keyCode: side.keyCode, flags: []) == side else {
                throw AudioInputError("Could not distinguish the two Command keys.")
            }
        }
        _ = gesture.flagsChanged(keyCode: Side.left.keyCode, flags: left)
        gesture.reset() // A letter or mouse click disqualifies the gesture.
        guard gesture.flagsChanged(keyCode: Side.left.keyCode, flags: []) == nil else {
            throw AudioInputError("A Command combination triggered a single-key shortcut.")
        }
        _ = gesture.flagsChanged(keyCode: Side.left.keyCode, flags: left)
        _ = gesture.flagsChanged(keyCode: Side.right.keyCode, flags: left.union(right))
        guard gesture.pending == nil,
              gesture.flagsChanged(keyCode: Side.left.keyCode, flags: right) == nil,
              gesture.flagsChanged(keyCode: Side.right.keyCode, flags: []) == nil else {
            throw AudioInputError("Pressing both Command keys triggered a single-key shortcut.")
        }

        // Lost key-up recovery: a subsequent modifier event showing the pending side is up clears pending.
        _ = gesture.flagsChanged(keyCode: Side.left.keyCode, flags: left)
        guard gesture.pending == .left,
              gesture.flagsChanged(keyCode: UInt16(kVK_CapsLock), flags: [.capsLock]) == nil,
              gesture.pending == nil else {
            throw AudioInputError("Stale Command gesture did not clear after a lost key-up.")
        }
        _ = gesture.flagsChanged(keyCode: Side.left.keyCode, flags: left)
        guard gesture.flagsChanged(keyCode: Side.right.keyCode, flags: right) == nil,
              gesture.pending == .right,
              gesture.flagsChanged(keyCode: Side.right.keyCode, flags: []) == .right else {
            throw AudioInputError("Lost key-up blocked a subsequent opposite Command gesture.")
        }
    }
}
