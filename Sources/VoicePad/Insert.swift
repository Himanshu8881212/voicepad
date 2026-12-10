import AppKit
import ApplicationServices
import Carbon

/// Puts text at the caret of whatever app has focus: through the clipboard and ⌘V, which every text field
/// accepts (native, web, Electron, terminals) and which lands instantly even for long text. The user's
/// clipboard is put back afterwards, and the text is marked transient so clipboard managers skip it.
enum Insert {
    private static let source = CGEventSource(stateID: .combinedSessionState)
    /// Tags VoicePad's own keystrokes, so the key monitor doesn't take its ⌘C for the user typing.
    static let mark: Int64 = 0x564F_4943

    /// `space`: add a space when the caret follows a word. Off when the text replaces a selection.
    static func text(_ s: String, space: Bool = true) {
        guard !s.isEmpty else { return }
        let text = space && needsSpace() ? " " + s : s
        let pb = NSPasteboard.general
        let saved = save(pb)
        pb.clearContents()
        pb.setString(text, forType: .string)
        pb.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        let mine = pb.changeCount
        press("v")
        // The target reads the clipboard when it handles ⌘V; give slow apps (Electron, web views) time first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard pb.changeCount == mine else { return }          // someone copied since: leave theirs alone
            restore(saved, to: pb)
        }
    }

    static func save(_ pb: NSPasteboard) -> [NSPasteboardItem] {
        (pb.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types { if let d = item.data(forType: type) { copy.setData(d, forType: type) } }
            return copy
        }
    }
    static func restore(_ saved: [NSPasteboardItem], to pb: NSPasteboard) {
        pb.clearContents()
        if !saved.isEmpty { pb.writeObjects(saved) }
    }

    /// ⌘ plus the key that types `char` (v to paste, c to copy, z to undo).
    static func press(_ char: Character) {
        let key = keyCode(typing: char)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { return }
            e.flags = .maskCommand            // explicit: a trigger key still held must not turn ⌘V into ⌃⌘V
            e.setIntegerValueField(.eventSourceUserData, value: mark)
            e.post(tap: .cghidEventTap)
        }
    }

    /// The key that types `char` on the current keyboard layout (V sits elsewhere on Dvorak, Colemak…).
    /// Layouts without Latin letters fall back to the QWERTY key, which macOS maps to ⌘V for shortcuts anyway.
    static func keyCode(typing char: Character) -> CGKeyCode {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return 9 }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue()
        return CFDataGetBytePtr(data).withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
            let target = Array(String(char).utf16)
            for code in 0..<128 {
                var dead: UInt32 = 0, length = 0, chars = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &chars)
                if status == noErr, Array(chars[..<length]) == target { return CGKeyCode(code) }
            }
            return 9
        }
    }

    /// True when the character before the caret is not a space, so a second dictation doesn't glue onto
    /// the first. Asks Accessibility, with a short timeout: apps that don't answer simply get no space.
    private static func needsSpace() -> Bool {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.05)
        var focused: CFTypeRef?, range: CFTypeRef?, before: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let f = focused, CFGetTypeID(f) == AXUIElementGetTypeID() else { return false }
        let field = f as! AXUIElement
        AXUIElementSetMessagingTimeout(field, 0.05)
        var r = CFRange()
        guard AXUIElementCopyAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, &range) == .success,
              let rv = range, CFGetTypeID(rv) == AXValueGetTypeID(), AXValueGetValue(rv as! AXValue, .cfRange, &r),
              r.location > 0 else { return false }
        var prev = CFRange(location: r.location - 1, length: 1)
        guard let arg = AXValueCreate(.cfRange, &prev),
              AXUIElementCopyParameterizedAttributeValue(field, kAXStringForRangeParameterizedAttribute as CFString, arg, &before) == .success,
              let c = (before as? String)?.last else { return false }
        return !c.isWhitespace && !"([{\"'“‘/".contains(c)
    }
}
