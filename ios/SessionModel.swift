import SwiftUI
import UIKit

@MainActor
final class SessionModel: ObservableObject {
    enum Mode: Equatable {
        case home
        case keyboard
        case trackpad
    }

    @Published var mode: Mode = .home
    @Published var macs: [DiscoveredMac] = []
    @Published var macName = ""
    @Published var paired = false
    @Published var status = "Looking for a Mac on this network."
    @Published var code = ""
    @Published var manualHost = ""
    @Published var showExitSheet = false
    @Published var paused = false
    @Published var linkChoice: LinkChoice = .localNetwork

    let network = UDPClient()
    private var sequence: UInt16 = 1
    private var outbox = Outbox()
    private var curve = PointerCurve()
    private var ledger = PredictionLedger()
    private var pendingDX = 0.0
    private var pendingDY = 0.0
    private var pendingDT = 0.0
    private var savedBrightness: CGFloat?
    private var lastScroll: (Vec, CFTimeInterval)?
    private var helloSent = false

    var dropHandler: (() -> Void)?
    var keyRelease: (() -> Void)?

    init() {
        network.onFrame = { [weak self] frame in
            self?.receive(frame)
        }
        network.onMacs = { [weak self] macs in
            self?.macs = macs
        }
        network.onState = { [weak self] state in
            self?.linkState(state)
        }
        network.useLocalNetwork()
    }

    var gestureLive: Bool {
        mode == .trackpad && !paused && !showExitSheet
    }

    func select(_ mac: DiscoveredMac) {
        paired = false
        helloSent = false
        macName = mac.name
        status = "Connecting to \(mac.name)…"
        network.connect(id: mac.id)
    }

    func connectAddress() {
        let host = manualHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            status = "Enter the Mac's address."
            return
        }
        linkChoice = .address(host: host, port: LinkConstants.port)
        paired = false
        helloSent = false
        macName = ""
        status = "Connecting to \(host)…"
        network.use(host: host, port: LinkConstants.port)
    }

    func useLocalNetwork() {
        linkChoice = .localNetwork
        paired = false
        helloSent = false
        macName = ""
        status = "Looking for a Mac on this network."
        network.useLocalNetwork()
    }

    func useBluetooth() {
        linkChoice = .bluetooth
        network.stop()
        paired = false
        macName = ""
        let link = UnavailableLink()
        link.onState = { [weak self] state in
            if case .failed(let message) = state {
                self?.status = message
            }
        }
        link.start()
    }

    func confirmPair() {
        guard PairingCode.isWellFormed(code) else {
            status = "Enter the 6-digit code from the Mac."
            return
        }
        guard networkIsReady else {
            status = "Connect to the Mac first."
            return
        }
        sendNow(.pair(code))
        status = "Checking the code against \(macName.isEmpty ? "the Mac" : macName)…"
    }

    func disconnect() {
        if paired {
            sendNow(.releaseAll())
            sendNow(.goodbye())
        }
        paired = false
        helloSent = false
        macName = ""
        showExitSheet = false
        code = ""
        status = "Disconnected. Pair again to continue."
        setMode(.home)
        network.useLocalNetwork()
        linkChoice = .localNetwork
    }

    func setMode(_ mode: Mode) {
        if self.mode == .keyboard, mode != .keyboard {
            keyRelease?()
            sendNow(.releaseAll())
        }
        self.mode = mode
        if mode != .trackpad {
            showExitSheet = false
        }
        syncPower()
    }

    func pauseInput() {
        guard !paused else { return }
        dropHandler?()
        clearPointer()
        keyRelease?()
        paused = true
        sendNow(.releaseAll())
    }

    /// Button and key release for a cancelled touch while the app is still active.
    func cancelGesture() {
        dropHandler?()
        clearPointer()
        keyRelease?()
        sendNow(.releaseAll())
    }

    func resumeInput() {
        guard paused else { return }
        paused = false
    }

    func ingest(_ outputs: [GestureOutput], sampleDT: Double) {
        guard gestureLive else { return }
        for output in outputs {
            if case .pointer(let delta) = output {
                let fresh = ledger.commit(delta: delta)
                pendingDX += fresh.dx
                pendingDY += fresh.dy
                pendingDT += sampleDT
            } else {
                apply(output)
            }
        }
    }

    func ingestPrediction(total: Vec) {
        guard gestureLive, paired else { return }
        let extra = ledger.predict(totalFromCommit: total)
        pendingDX += extra.dx
        pendingDY += extra.dy
    }

    func flush() {
        guard gestureLive else {
            clearPointer()
            return
        }
        if pendingDX != 0 || pendingDY != 0 {
            let dt = pendingDT > 0 ? pendingDT : 0.008
            let stepped = curve.advance(dx: pendingDX, dy: pendingDY, dt: dt)
            pendingDX = 0
            pendingDY = 0
            pendingDT = 0
            if stepped.0 != 0 || stepped.1 != 0 {
                outbox.pointer(dx: stepped.0, dy: stepped.1)
            }
        }
        transmit()
    }

    private var networkIsReady = false

    private func linkState(_ state: LinkState) {
        switch state {
        case .ready:
            networkIsReady = true
            if !helloSent {
                helloSent = true
                sendNow(.hello(UIDevice.current.name))
            }
            if macName.isEmpty {
                status = "Connected. Confirm the Mac's name, then enter its code."
            }
        case .searching:
            networkIsReady = false
            if !paired {
                status = "Looking for a Mac on this network."
            }
        case .failed(let message):
            networkIsReady = false
            helloSent = false
            status = message
        case .idle:
            networkIsReady = false
        }
    }

    private func receive(_ frame: InputFrame) {
        switch frame.kind {
        case .hello, .paired:
            if !frame.text.isEmpty {
                macName = frame.text
            }
            if frame.kind == .paired {
                paired = true
                status = "Connected to \(macName). The code matches."
            } else if !paired {
                status = "This is \(macName). Enter the code shown on that Mac."
            }
        case .reject:
            paired = false
            status = "That code doesn't match \(macName.isEmpty ? "the Mac" : macName). Look again and retry."
        default:
            break
        }
    }

    private func apply(_ output: GestureOutput) {
        switch output {
        case .pointer:
            break
        case .leftClick:
            sendUrgent(.button(InputFrame.leftButton, down: true))
            sendUrgent(.button(InputFrame.leftButton, down: false))
        case .rightClick:
            sendUrgent(.button(InputFrame.rightButton, down: true))
            sendUrgent(.button(InputFrame.rightButton, down: false))
        case .leftButton(let down):
            sendUrgent(.button(InputFrame.leftButton, down: down))
        case .scroll(let delta, let phase, let momentumOK):
            sendScroll(delta, phase: phase, momentumOK: momentumOK)
        case .missionControl:
            chord(KeyCoding.arrowUp, .control)
        case .appExpose:
            chord(KeyCoding.arrowDown, .control)
        case .previousSpace:
            chord(KeyCoding.arrowLeft, .control)
        case .nextSpace:
            chord(KeyCoding.arrowRight, .control)
        case .edgeHaptic:
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        case .edgeStop:
            curve.resetRemainder()
        case .exitMode:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            showExitSheet = true
            clearPointer()
            sendNow(.releaseAll())
        }
    }

    func sendKey(code: UInt16, down: Bool, flags: KeyFlags) {
        guard mode == .keyboard, paired, !paused else { return }
        sendNow(.key(code: code, down: down, flags: flags))
    }

    func sendText(_ text: String) {
        guard mode == .keyboard, paired, !paused else { return }
        for character in text {
            if let mapped = KeyCoding.key(for: character) {
                sendNow(.key(code: mapped.code, down: true, flags: mapped.flags))
                sendNow(.key(code: mapped.code, down: false, flags: mapped.flags))
            } else {
                sendNow(.text(String(character)))
            }
        }
    }

    func sendBackspace() {
        sendKey(code: 0x33, down: true, flags: [])
        sendKey(code: 0x33, down: false, flags: [])
    }

    func sendReturn() {
        sendKey(code: 0x24, down: true, flags: [])
        sendKey(code: 0x24, down: false, flags: [])
    }

    private func sendScroll(_ delta: Vec, phase: ScrollPhase, momentumOK: Bool) {
        let dx = Int16(clamping: Int(delta.dx.rounded()))
        let dy = Int16(clamping: Int(delta.dy.rounded()))
        sendUrgent(.scroll(dx: dx, dy: dy, phase: phase))
        let now = CACurrentMediaTime()
        if phase == .changed {
            lastScroll = (delta, now)
        }
        guard phase == .ended, momentumOK, let lastScroll else { return }
        let dt = max(0.008, now - lastScroll.1)
        let velocity = Vec(dx: lastScroll.0.dx / dt, dy: lastScroll.0.dy / dt)
        for step in ScrollMomentum.steps(velocity: velocity) {
            let sx = Int16(clamping: Int(step.dx.rounded()))
            let sy = Int16(clamping: Int(step.dy.rounded()))
            if sx != 0 || sy != 0 {
                sendUrgent(.scroll(dx: sx, dy: sy, phase: .momentum))
            }
        }
        self.lastScroll = nil
    }

    private func chord(_ code: UInt16, _ flags: KeyFlags) {
        sendUrgent(.key(code: code, down: true, flags: flags))
        sendUrgent(.key(code: code, down: false, flags: flags))
    }

    private func sendUrgent(_ frame: InputFrame) {
        guard paired, !paused else { return }
        stagePendingMove()
        outbox.keep(frame)
        transmit()
    }

    private func sendNow(_ frame: InputFrame) {
        stagePendingMove()
        outbox.keep(frame)
        transmit()
    }

    private func stagePendingMove() {
        guard pendingDX != 0 || pendingDY != 0 else { return }
        let dt = pendingDT > 0 ? pendingDT : 0.008
        let stepped = curve.advance(dx: pendingDX, dy: pendingDY, dt: dt)
        pendingDX = 0
        pendingDY = 0
        pendingDT = 0
        if stepped.0 != 0 || stepped.1 != 0 {
            outbox.pointer(dx: stepped.0, dy: stepped.1)
        }
    }

    private func transmit() {
        let frames = outbox.take(sequence: &sequence)
        guard paired || frames.contains(where: { $0.kind == .hello || $0.kind == .pair || $0.kind == .goodbye }) else {
            return
        }
        for frame in frames {
            if !paired && frame.kind != .hello && frame.kind != .pair && frame.kind != .goodbye {
                continue
            }
            network.send(frame)
        }
    }

    private func clearPointer() {
        pendingDX = 0
        pendingDY = 0
        pendingDT = 0
        ledger = PredictionLedger()
        curve.resetRemainder()
        outbox.dropPointer()
        lastScroll = nil
    }

    private func syncPower() {
        UIApplication.shared.isIdleTimerDisabled = mode != .home
        if mode == .trackpad {
            if savedBrightness == nil {
                let current = UIScreen.main.brightness
                savedBrightness = current
                UIScreen.main.brightness = min(current, 0.22)
            }
        } else if let savedBrightness {
            UIScreen.main.brightness = savedBrightness
            self.savedBrightness = nil
        }
    }
}
