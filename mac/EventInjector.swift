import CoreGraphics
import Foundation

/// Posts relative pointer, scroll, and key events. Requires Accessibility permission.
final class EventInjector {
    private var buttons = Set<CGMouseButton>()
    private var keys = Set<CGKeyCode>()
    private var lastMove: UInt16?

    func apply(_ frame: InputFrame) {
        switch frame.kind {
        case .move:
            if let lastMove, !SequenceOrder.isNewer(frame.sequence, than: lastMove) {
                return
            }
            lastMove = frame.sequence
            move(dx: frame.dx, dy: frame.dy)
        case .button:
            let button: CGMouseButton = frame.button == InputFrame.rightButton ? .right : .left
            click(button, down: frame.down)
        case .scroll:
            scroll(dx: frame.dx, dy: frame.dy, phase: frame.phase)
        case .key:
            key(code: frame.keyCode, down: frame.down, flags: frame.keyFlags)
        case .text:
            insert(frame.text)
        case .releaseAll:
            releaseAll()
        default:
            break
        }
    }

    func releaseAll() {
        for button in buttons {
            postMouse(button: button, down: false)
        }
        buttons.removeAll()
        for code in keys {
            postKey(code: code, down: false, flags: [])
        }
        keys.removeAll()
    }

    private func move(dx: Int16, dy: Int16) {
        guard dx != 0 || dy != 0, let current = CGEvent(source: nil)?.location else { return }
        let next = CGPoint(x: current.x + CGFloat(dx), y: current.y + CGFloat(dy))
        let dragged = buttons.contains(.left) || buttons.contains(.right)
        let button: CGMouseButton = buttons.contains(.right) && !buttons.contains(.left) ? .right : .left
        let type: CGEventType
        if dragged {
            type = button == .right ? .rightMouseDragged : .leftMouseDragged
        } else {
            type = .mouseMoved
        }
        guard let event = CGEvent(
            mouseEventSource: nil,
            mouseType: type,
            mouseCursorPosition: next,
            mouseButton: button
        ) else { return }
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy))
        CGEventPost(tap: .cghidEventTap, event: event)
    }

    private func click(_ button: CGMouseButton, down: Bool) {
        if down {
            buttons.insert(button)
        } else {
            buttons.remove(button)
        }
        postMouse(button: button, down: down)
    }

    private func postMouse(button: CGMouseButton, down: Bool) {
        guard let location = CGEvent(source: nil)?.location else { return }
        let type: CGEventType
        switch (button, down) {
        case (.right, true): type = .rightMouseDown
        case (.right, false): type = .rightMouseUp
        case (_, true): type = .leftMouseDown
        case (_, false): type = .leftMouseUp
        }
        guard let event = CGEvent(
            mouseEventSource: nil,
            mouseType: type,
            mouseCursorPosition: location,
            mouseButton: button
        ) else { return }
        CGEventPost(tap: .cghidEventTap, event: event)
    }

    /// Finger-up (negative dy from the phone) becomes an upward scroll.
    private func scroll(dx: Int16, dy: Int16, phase: ScrollPhase) {
        let vertical = Int32(-dy)
        let horizontal = Int32(dx)
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: vertical,
            wheel2: horizontal,
            wheel3: 0
        ) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(vertical))
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(horizontal))
        switch phase {
        case .began:
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 1)
        case .changed:
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 2)
        case .ended:
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 4)
        case .cancelled:
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 8)
        case .momentum:
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 2)
        }
        CGEventPost(tap: .cghidEventTap, event: event)
    }

    private func key(code: UInt16, down: Bool, flags: KeyFlags) {
        let virtual = CGKeyCode(code)
        if down {
            keys.insert(virtual)
        } else {
            keys.remove(virtual)
        }
        postKey(code: virtual, down: down, flags: flags)
    }

    private func postKey(code: CGKeyCode, down: Bool, flags: KeyFlags) {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { return }
        event.flags = cgFlags(flags)
        CGEventPost(tap: .cghidEventTap, event: event)
    }

    private func insert(_ text: String) {
        guard !text.isEmpty else { return }
        var units = Array(text.utf16)
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else { return }
        units.withUnsafeBufferPointer { buffer in
            down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: buffer.baseAddress)
        }
        CGEventPost(tap: .cghidEventTap, event: down)
        CGEventPost(tap: .cghidEventTap, event: up)
    }

    private func cgFlags(_ flags: KeyFlags) -> CGEventFlags {
        var out: CGEventFlags = []
        if flags.contains(.shift) { out.insert(.maskShift) }
        if flags.contains(.control) { out.insert(.maskControl) }
        if flags.contains(.option) { out.insert(.maskAlternate) }
        if flags.contains(.command) { out.insert(.maskCommand) }
        return out
    }
}
