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
    private let radio = MacCentral()
    private let injector = EventInjector()
    private let keys = AppleKeychain()
    private var channels: [String: SecureChannel] = [:]
    private let macName: String
    private var statusItem: NSStatusItem?
    private var phoneName = ""
    private var paired = false
    private var displayedCode = "------"
    private var listenNote = "Starting…"
    private var bleNote = "Bluetooth idle"
    private var accessNote = "Checking Accessibility…"

    override init() {
        macName = Host.current().localizedName ?? "Mac"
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
        radio.onFrame = { [weak self] peer, frame in
            self?.receive(frame, from: "ble:" + peer)
        }
        radio.onNote = { [weak self] note in
            self?.bleNote = note
        }
        radio.onPeerLost = { [weak self] peer in
            self?.dropPeer("ble:" + peer)
        }
        server.start(named: macName)
        radio.start()
        refreshAccess()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshAccess()
        menu.removeAllItems()
        menu.addItem(titleItem("This Mac: \(macName)"))
        menu.addItem(codeItem(displayedCode))
        let state: String
        if paired {
            state = phoneName.isEmpty ? "Paired. Link encrypted." : "Paired with \(phoneName). Link encrypted."
        } else if displayedCode == "saved" {
            state = phoneName.isEmpty ? "Restoring a saved pairing." : "Restoring the saved pairing with \(phoneName)."
        } else if phoneName.isEmpty {
            state = "Code appears here when a phone connects."
        } else {
            state = "\(phoneName) is connected. Compare this code on the phone."
        }
        menu.addItem(titleItem(state))
        menu.addItem(titleItem(listenNote))
        menu.addItem(titleItem(bleNote))
        menu.addItem(.separator())
        menu.addItem(item("New code", action: #selector(newCode)))
        menu.addItem(titleItem(accessNote))
        menu.addItem(item("Allow Accessibility…", action: #selector(openAccessibility)))
        menu.addItem(.separator())
        menu.addItem(item("Quit", action: #selector(quit)))
    }

    private func receive(_ frame: InputFrame, from peer: String) {
        if frame.kind == .sealed {
            guard let inner = channels[peer]?.open(frame) else { return }
            if inner.kind == .goodbye {
                dropPeer(peer)
                return
            }
            injector.apply(inner)
            if inner.kind == .releaseAll {
                injector.releaseAll()
            }
            return
        }
        switch frame.kind {
        case .hello:
            if !frame.text.isEmpty {
                phoneName = frame.text
            }
            reply(.hello(macName), to: peer)
        case .offer:
            // A reconnect runs hello/offer again. Replace whatever channel this peer had.
            if channels[peer]?.isLive == true {
                injector.releaseAll()
            }
            let channel = SecureChannel(role: .mac, identity: keys.loadIdentity())
            channels[peer] = channel
            guard let accept = channel.acceptOffer(frame, key: { [keys] in keys.loadKey(for: $0) }) else {
                channels[peer] = nil
                paired = channels.values.contains { $0.isLive }
                if !paired {
                    displayedCode = "------"
                }
                reply(.reject(), to: peer)
                return
            }
            displayedCode = MacOfferCode.menuCode(expectsCode: channel.expectsCode, sas: channel.sas)
            paired = channels.values.contains { $0.isLive }
            reply(accept, to: peer)
        case .confirm:
            guard let channel = channels[peer], channel.takeConfirm(frame) else {
                reply(.reject(), to: peer)
                return
            }
            if let key = channel.longTermToStore, !channel.peerIdentity.isEmpty {
                keys.saveKey(key, for: channel.peerIdentity)
            }
            paired = true
            if let sealed = channel.seal(.paired(macName)) {
                reply(sealed, to: peer)
            }
        default:
            break
        }
    }

    private func reply(_ frame: InputFrame, to peer: String) {
        if peer.hasPrefix("ble:") {
            radio.send(frame, to: String(peer.dropFirst(4)))
        } else {
            server.send(frame, to: peer)
        }
    }

    private func dropPeer(_ peer: String) {
        channels[peer] = nil
        paired = channels.values.contains { $0.isLive }
        if !paired {
            phoneName = ""
            displayedCode = "------"
        }
        injector.releaseAll()
    }

    @objc private func newCode() {
        injector.releaseAll()
        channels.removeAll()
        paired = false
        phoneName = ""
        displayedCode = "------"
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
