import SwiftUI
import UIKit

struct KeyboardSurface: UIViewRepresentable {
    @ObservedObject var model: SessionModel

    func makeUIView(context: Context) -> KeyboardField {
        let field = KeyboardField()
        field.model = model
        return field
    }

    func updateUIView(_ field: KeyboardField, context: Context) {
        field.model = model
        let active = model.mode == .keyboard && !model.paused
        field.wantsKeyboard = active
        if active, !field.isFirstResponder {
            field.becomeFirstResponder()
        } else if !active, field.isFirstResponder {
            field.resignFirstResponder()
        }
    }
}

final class KeyboardField: UITextField, UITextFieldDelegate {
    weak var model: SessionModel? {
        didSet { model?.keyRelease = { [weak self] in self?.releaseHeldKeys() } }
    }

    var wantsKeyboard = false
    private let anchor = "\u{200b}"
    private var held: [UInt16: KeyFlags] = [:]
    private var lastDelete: CFTimeInterval = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        backgroundColor = .black
        textColor = .clear
        tintColor = .clear
        autocapitalizationType = .none
        autocorrectionType = .no
        spellCheckingType = .no
        smartDashesType = .no
        smartQuotesType = .no
        smartInsertDeleteType = .no
        keyboardAppearance = .dark
        text = anchor
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []
        accessibilityLabel = "Keyboard"
    }

    required init?(coder: NSCoder) {
        return nil
    }

    func releaseHeldKeys() {
        let snapshot = held
        held.removeAll()
        for (code, flags) in snapshot {
            model?.sendKey(code: code, down: false, flags: flags)
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            guard let key = press.key, let code = hardwareCode(for: key) else { continue }
            let flags = Self.flags(from: key.modifierFlags)
            held[code] = flags
            model?.sendKey(code: code, down: true, flags: flags)
            handled = true
        }
        if !handled {
            super.pressesBegan(presses, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            guard let key = press.key, let code = hardwareCode(for: key) else { continue }
            let flags = held.removeValue(forKey: code) ?? Self.flags(from: key.modifierFlags)
            model?.sendKey(code: code, down: false, flags: flags)
            handled = true
        }
        if !handled {
            super.pressesEnded(presses, with: event)
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        model?.cancelGesture()
        super.pressesCancelled(presses, with: event)
    }

    func textField(
        _ textField: UITextField,
        shouldChangeCharactersIn range: NSRange,
        replacementString string: String
    ) -> Bool {
        if string == "\n" {
            model?.sendReturn()
        } else if string.isEmpty {
            deleteOnce()
        } else {
            model?.sendText(string)
        }
        restoreAnchor()
        return false
    }

    override func deleteBackward() {
        deleteOnce()
        restoreAnchor()
    }

    private func deleteOnce() {
        let now = CACurrentMediaTime()
        if now - lastDelete < 0.05 { return }
        lastDelete = now
        model?.sendBackspace()
    }

    private func restoreAnchor() {
        if text != anchor {
            text = anchor
        }
    }

    private func hardwareCode(for key: UIKey) -> UInt16? {
        switch key.keyCode {
        case .keyboardLeftShift, .keyboardRightShift,
             .keyboardLeftControl, .keyboardRightControl,
             .keyboardLeftAlt, .keyboardRightAlt,
             .keyboardLeftGUI, .keyboardRightGUI,
             .keyboardUpArrow, .keyboardDownArrow,
             .keyboardLeftArrow, .keyboardRightArrow,
             .keyboardEscape:
            return KeyCoding.macCode(hidUsage: UInt32(key.keyCode.rawValue))
        default:
            return nil
        }
    }

    private static func flags(from modifiers: UIKeyModifierFlags) -> KeyFlags {
        var flags: KeyFlags = []
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.alternate) { flags.insert(.option) }
        if modifiers.contains(.command) { flags.insert(.command) }
        return flags
    }
}
