import AppKit
import SwiftUI

// MARK: - NSView implementation

final class KeyRecorderNSView: NSView {

    var automaticallyStart = false
    var combo: HotkeyParser.Combo?
    var onComboChanged: ((HotkeyParser.Combo?) -> Void)?
    var isRecording = false {
        didSet {
            if oldValue != isRecording {
                if isRecording { EventBus.shared.beginInputRecording() }
                else { EventBus.shared.endInputRecording() }
            }
            needsDisplay = true
        }
    }

    private var pendingModifiers: CGEventFlags = []

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if automaticallyStart, let window {
            automaticallyStart = false
            window.makeFirstResponder(self)
            isRecording = true
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { isRecording = false }
        super.viewWillMove(toWindow: newWindow)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        isRecording = true
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else { return }

        // Escape cancels recording
        if event.keyCode == 53 && event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            isRecording = false
            onComboChanged?(nil)
            needsDisplay = true
            return
        }

        let keyCode = CGKeyCode(event.keyCode)
        let flags = CGEventFlags(modifierStrings: modifiersFromEvent(event))
        let newCombo = HotkeyParser.Combo(keyCode: keyCode, flags: flags)
        combo = newCombo
        onComboChanged?(newCombo)
        isRecording = false
        needsDisplay = true
    }

    override func flagsChanged(with event: NSEvent) {
        // Show live modifier feedback while recording
        if isRecording {
            pendingModifiers = CGEventFlags(modifierStrings: modifiersFromEvent(event))
            needsDisplay = true
        }
    }

    override func resignFirstResponder() -> Bool {
        isRecording = false
        needsDisplay = true
        return super.resignFirstResponder()
    }

    override func draw(_ dirtyRect: NSRect) {
        let bgColor: NSColor = isRecording
            ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.15)
            : NSColor.controlBackgroundColor
        bgColor.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
        NSColor.separatorColor.setStroke()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5).stroke()

        let text: String
        if isRecording {
            text = KeyCodes.displayName(for: pendingModifiers.modifierStrings) + "Type shortcut…"
        } else if let combo {
            text = combo.displayString
        } else {
            text = "Click to record"
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: isRecording ? NSColor.secondaryLabelColor : NSColor.labelColor,
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let size = str.size()
        let point = CGPoint(
            x: (bounds.width - size.width) / 2,
            y: (bounds.height - size.height) / 2
        )
        str.draw(at: point)
    }

    private func modifiersFromEvent(_ event: NSEvent) -> [String] {
        var mods: [String] = []
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.control) { mods.append("ctrl") }
        if flags.contains(.option)  { mods.append("option") }
        if flags.contains(.command) { mods.append("cmd") }
        if flags.contains(.shift)   { mods.append("shift") }
        return mods
    }
}

// MARK: - SwiftUI wrapper

struct KeyRecorderView: NSViewRepresentable {

    @Binding var combo: HotkeyParser.Combo?
    var automaticallyStart = false

    func makeNSView(context: Context) -> KeyRecorderNSView {
        let view = KeyRecorderNSView()
        view.automaticallyStart = automaticallyStart
        view.setAccessibilityLabel("Record keyboard shortcut")
        view.combo = combo
        view.onComboChanged = { newCombo in
            combo = newCombo
        }
        return view
    }

    func updateNSView(_ nsView: KeyRecorderNSView, context: Context) {
        nsView.combo = combo
        nsView.needsDisplay = true
    }
}
