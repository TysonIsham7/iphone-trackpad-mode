import AppKit
import ApplicationServices
import Foundation

private let helperController = HelperController()

@main
struct HelperMain {
    static func main() {
        let app = NSApplication.shared
        app.delegate = helperController
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

final class HelperController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let server = UDPServer()
    private let injector = EventInjector()
    private var gate: PairingGate
    private let macName: String
    private var statusItem: NSStatusItem?
    private var phoneName = ""
    private var paired = false
    private var listenNote = "Starting…"
    private var accessNote = "Checking Accessibility…"

    override init() {
        macName = Host.current().localizedName ?? "Mac"
        gate = PairingGate(code: PairingCode.generate())
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let image = NSImage(systemSymbolName: "hand.draw", accessibilityDescription: "Trackpad") {
            image.isTemplate = true
            item.button?.image = image
        } else {
            item.button?.title = "TP"
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item

        server.onFrame = { [weak self] peer, frame in
            self?.receive(frame, from: peer)
        }
        server.onListening = { [weak self] port in
            self?.listenNote = "Listening on UDP \(port)"
        }
        server.onError = { [weak self] message in
            self?.listenNote = message
        }
        server.start(named: macName)
        refreshAccess()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshAccess()
        menu.removeAllItems()
        menu.addItem(titleItem("This Mac: \(macName)"))
        menu.addItem(codeItem(gate.code))
        let state: String
        if paired {
            state = phoneName.isEmpty ? "Paired" : "Paired with \(phoneName)"
        } else if phoneName.isEmpty {
            state = "Waiting for the phone to confirm this code"
        } else {
            state = "\(phoneName) is connected. Waiting for the code."
        }
        menu.addItem(titleItem(state))
        menu.addItem(titleItem(listenNote))
        menu.addItem(.separator())
        menu.addItem(item("New code", action: #selector(newCode)))
        menu.addItem(titleItem(accessNote))
        menu.addItem(item("Allow Accessibility…", action: #selector(openAccessibility)))
        menu.addItem(.separator())
        menu.addItem(item("Quit", action: #selector(quit)))
    }

    private func receive(_ frame: InputFrame, from peer: String) {
        if frame.kind == .hello, !frame.text.isEmpty {
            phoneName = frame.text
        }
        let decision = gate.receive(kind: frame.kind, peer: peer, attempt: frame.text)
        switch decision {
        case .replyHello:
            server.send(.hello(macName), to: peer)
        case .paired:
            paired = true
            server.send(.paired(macName), to: peer)
        case .reject:
            paired = gate.peer != nil
            server.send(.reject(), to: peer)
        case .rotateCode:
            paired = false
            phoneName = ""
            gate.replaceCode(PairingCode.generate())
            server.send(.reject(), to: peer)
        case .acceptInput:
            injector.apply(frame)
            if frame.kind == .releaseAll {
                injector.releaseAll()
            }
        case .ignore:
            if frame.kind == .goodbye, gate.peer == nil {
                paired = false
                phoneName = ""
            }
        }
    }

    @objc private func newCode() {
        injector.releaseAll()
        paired = false
        phoneName = ""
        gate.replaceCode(PairingCode.generate())
    }

    @objc private func openAccessibility() {
        promptAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quit() {
        injector.releaseAll()
        NSApp.terminate(nil)
    }

    private func refreshAccess() {
        if AXIsProcessTrusted() {
            accessNote = "Accessibility: on"
        } else {
            accessNote = "Accessibility: off. Cursor moves need it."
            promptAccess()
        }
    }

    private func promptAccess() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    private func titleItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func codeItem(_ code: String) -> NSMenuItem {
        let item = NSMenuItem(title: code, action: nil, keyEquivalent: "")
        item.isEnabled = false
        let font = NSFont.monospacedDigitSystemFont(ofSize: 22, weight: .semibold)
        item.attributedTitle = NSAttributedString(
            string: code,
            attributes: [.font: font, .foregroundColor: NSColor.labelColor]
        )
        return item
    }

    private func item(_ title: String, action: Selector) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
        entry.target = self
        return entry
    }
}
