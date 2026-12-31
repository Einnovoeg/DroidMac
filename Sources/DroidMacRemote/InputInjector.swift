import AppKit
import ApplicationServices
import CoreGraphics

/// Turns the phone's gestures into real HID events.
///
/// macOS requires Accessibility permission for this; posting without it is a
/// silent no-op, which is why the Remote window shows the permission state
/// instead of letting taps disappear with no explanation.
enum InputInjector {

    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func promptForAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    /// `x`/`y` are normalised against the captured window, so the phone does not
    /// need to know the Mac's screen geometry.
    static func mouse(phase: String, x: Double, y: Double, in frame: CGRect) {
        guard x.isFinite, y.isFinite else { return }
        let point = CGPoint(x: frame.minX + x * frame.width,
                            y: frame.minY + y * frame.height)
        let clamped = CGPoint(x: max(frame.minX, min(point.x, frame.maxX)),
                              y: max(frame.minY, min(point.y, frame.maxY)))
        switch phase {
        case "began":
            post(.mouseMoved, at: clamped)
            post(.leftMouseDown, at: clamped)
        case "moved":
            post(.leftMouseDragged, at: clamped)
        default:
            post(.leftMouseUp, at: clamped)
        }
    }

    static func scroll(dx: Double, dy: Double) {
        guard let event = CGEvent(scrollWheelEvent2Source: nil,
                                  units: .pixel,
                                  wheelCount: 2,
                                  wheel1: Int32(dy.rounded()),
                                  wheel2: Int32(dx.rounded()),
                                  wheel3: 0) else { return }
        event.post(tap: .cghidEventTap)
    }

    /// Types text as synthetic Unicode key events. A single event carries at
    /// most 20 UTF-16 units (Apple's documented limit), so longer strings are
    /// split without separating a surrogate pair.
    static func type(_ text: String) {
        for chunk in textChunks(text) { postText(chunk) }
    }

    /// Splits text into key-event-sized pieces of at most 20 UTF-16 units.
    /// Kept separate from event posting so the splitting rule can be checked
    /// without sending real keystrokes.
    static func textChunks(_ text: String) -> [[UniChar]] {
        guard !text.isEmpty else { return [] }
        let units = Array(text.utf16)
        var chunks: [[UniChar]] = []
        var index = 0
        while index < units.count {
            var end = min(index + 20, units.count)
            // A high surrogate at the cut would be separated from its low
            // surrogate, so leave it for the next event.
            if end < units.count, end - index > 1, UTF16.isLeadSurrogate(units[end - 1]) {
                end -= 1
            }
            chunks.append(Array(units[index..<end]))
            index = end
        }
        return chunks
    }

    private static func postText(_ units: [UniChar]) {
        guard !units.isEmpty else { return }
        let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)
        let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false)
        units.withUnsafeBufferPointer { buffer in
            down?.keyboardSetUnicodeString(stringLength: units.count,
                                           unicodeString: buffer.baseAddress)
            up?.keyboardSetUnicodeString(stringLength: units.count,
                                         unicodeString: buffer.baseAddress)
        }
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    static func key(_ name: String) {
        let codes: [String: CGKeyCode] = [
            "return": 36, "tab": 48, "space": 49, "backspace": 51, "escape": 53,
            "left": 123, "right": 124, "down": 125, "up": 126,
        ]
        guard let code = codes[name.lowercased()] else { return }
        CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)?
            .post(tap: .cghidEventTap)
        CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)?
            .post(tap: .cghidEventTap)
    }

    private static func post(_ type: CGEventType, at point: CGPoint) {
        guard let event = CGEvent(mouseEventSource: nil,
                                  mouseType: type,
                                  mouseCursorPosition: point,
                                  mouseButton: .left) else { return }
        event.post(tap: .cghidEventTap)
    }
}
