import Foundation

/// The key that starts dictation. Modifier keys only: tapping one types nothing, so a tap never leaks a character.
enum TriggerKey: String, CaseIterable, Identifiable {
    case leftControl, rightControl, leftOption, rightOption, leftCommand, rightCommand, rightShift, fn
    var id: String { rawValue }
    var name: String {
        switch self {
        case .rightOption: "Right ⌥ Option"
        case .leftOption: "Left ⌥ Option"
        case .rightControl: "Right ⌃ Control"
        case .leftControl: "Left ⌃ Control"
        case .rightCommand: "Right ⌘ Command"
        case .leftCommand: "Left ⌘ Command"
        case .rightShift: "Right ⇧ Shift"
        case .fn: "fn / 🌐"
        }
    }
    var keyCode: UInt16 {
        switch self {
        case .rightOption: 61
        case .leftOption: 58
        case .rightControl: 62
        case .leftControl: 59
        case .rightCommand: 54
        case .leftCommand: 55
        case .rightShift: 60
        case .fn: 63
        }
    }
    /// This key's bit in NSEvent.modifierFlags.rawValue: IOKit's per-side NX_DEVICE*KEYMASK, or the fn flag.
    var mask: UInt {
        switch self {
        case .rightOption: 0x40
        case .leftOption: 0x20
        case .rightControl: 0x2000
        case .leftControl: 0x1
        case .rightCommand: 0x10
        case .leftCommand: 0x8
        case .rightShift: 0x4
        case .fn: 0x80_0000
        }
    }
}

/// Hold the key to talk; double-tap it to talk hands-free until the next tap. Pure, so the tests drive it.
/// Recording starts on every press so the first word is never clipped; a lone short tap throws it away.
struct Trigger {
    enum Action: Equatable { case none, start, cancel, finish }
    var hold = 0.30      // a press at least this long is push-to-talk
    var gap = 0.40       // the second tap of a double-tap must start within this of the first's release

    private enum State { case idle, down(at: Double, second: Bool), tapped(at: Double), latched }
    private var state = State.idle

    var recording: Bool {
        switch state { case .down, .latched: true; default: false }
    }
    var handsFree: Bool { if case .latched = state { true } else { false } }

    mutating func press(at t: Double) -> Action {
        switch state {
        case .idle: state = .down(at: t, second: false); return .start
        case .tapped(let u): state = .down(at: t, second: t - u <= gap); return .start
        case .latched: state = .idle; return .finish
        case .down: return .none
        }
    }

    mutating func release(at t: Double) -> Action {
        guard case .down(let p, let second) = state else { return .none }
        if t - p >= hold { state = .idle; return .finish }
        if second { state = .latched; return .none }
        state = .tapped(at: t); return .cancel
    }

    /// Any other key or a click: the trigger was part of a shortcut (⌃C, ⌥-click…), not a dictation.
    /// A click after the hold threshold is the user moving to another window mid-dictation: keep recording.
    mutating func other(at t: Double, click: Bool) -> Action {
        switch state {
        case .down(let p, _) where click && t - p >= hold: return .none
        case .down: state = .idle; return .cancel
        case .tapped: state = .idle; return .none
        case .idle, .latched: return .none
        }
    }

    mutating func escape() -> Action {
        let was = recording
        state = .idle
        return was ? .cancel : .none
    }
}
