import AppKit
import ApplicationServices

/// What the user had selected when they pressed the Ask key, and where. Read once, on key-down, before
/// they speak (speaking can't change it, and the answer must replace exactly this).
struct Selection {
    var text = ""
    var app = ""
    var bundle = ""
    var window = ""

    /// The app and window in front, without reading any text (dictation uses it for email layout).
    static func frontmost() -> Selection {
        let front = NSWorkspace.shared.frontmostApplication
        var s = Selection(app: front?.localizedName ?? "", bundle: front?.bundleIdentifier ?? "")
        if let pid = front?.processIdentifier {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.05)
            var w: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &w) == .success, let w,
               CFGetTypeID(w) == AXUIElementGetTypeID() { s.window = string(w as! AXUIElement, kAXTitleAttribute) ?? "" }
        }
        return s
    }

    /// Accessibility first (instant, leaves the clipboard alone); apps that don't expose their selection
    /// (many Electron and web views) get ⌘C with the user's clipboard put back afterwards.
    @MainActor static func capture() async -> Selection {
        var s = frontmost()
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.05)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let f = focused, CFGetTypeID(f) == AXUIElementGetTypeID() else { return await s.copying() }
        let field = f as! AXUIElement
        AXUIElementSetMessagingTimeout(field, 0.05)
        // Never read a password field, by either route.
        if string(field, kAXSubroleAttribute) == kAXSecureTextFieldSubrole as String { return s }
        // An answer, even an empty one, is trusted: ⌘C with nothing selected copies the whole line in some
        // editors (VS Code), which would be read as a selection.
        if let text = string(field, kAXSelectedTextAttribute) { s.text = text; return s }
        return await s.copying()
    }

    /// ⌘C fallback: saves the clipboard, copies, waits up to 0.3 s for the copy to land, restores.
    @MainActor private func copying() async -> Selection {
        var s = self
        let pb = NSPasteboard.general
        let saved = Insert.save(pb)
        let before = pb.changeCount
        Insert.press("c")
        for _ in 0 ..< 30 where pb.changeCount == before { try? await Task.sleep(for: .milliseconds(10)) }
        guard pb.changeCount != before else { return s }
        s.text = pb.string(forType: .string) ?? ""
        Insert.restore(saved, to: pb)
        return s
    }

    private static func string(_ e: AXUIElement, _ attribute: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attribute as CFString, &v) == .success else { return nil }
        return v as? String
    }
}
