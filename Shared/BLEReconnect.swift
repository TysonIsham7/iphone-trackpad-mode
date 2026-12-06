import Foundation

/// Menu line for the Mac's Bluetooth link.
enum BLELinkNote: Equatable {
    case scanning
    case connected
    case reconnecting

    var menuText: String {
        switch self {
        case .scanning: return "Scanning"
        case .connected: return "Connected"
        case .reconnecting: return "Reconnecting"
        }
    }
}

/// What the menu shows after a fresh offer. A stored key skips the digits.
enum MacOfferCode {
    static func menuCode(expectsCode: Bool, sas: String?) -> String {
        guard expectsCode else { return "saved" }
        guard let sas, sas.count == 6 else { return "------" }
        return sas
    }
}

enum BLECentralEvent: Equatable {
    /// Radio reached poweredOn, including after it cycled off.
    case poweredOn
    case radioOff
    case discovered(String)
    case connected(String)
    case connectFailed(String)
    case disconnected(String)
    /// Our GATT service was listed as invalidated.
    case serviceInvalidated(String)
    /// Service discovery came back without a usable characteristic.
    case servicesMissing(String)
    case linkReady(String)
    /// A scheduled retry delay elapsed.
    case backoffFired(String)
}

enum BLECentralAction: Equatable {
    /// Stop any previous scan and start again. Used when the radio returns.
    case restartScan
    /// Start a scan if one is not already running.
    case scan
    case connect(String)
    case rediscover(String)
    /// Drop the cached write characteristic and framer. Keep the peripheral.
    case clearPipe(String)
    /// The phone is gone. The helper should drop that peer's channel and code.
    case dropPeer(String)
    case note(BLELinkNote)
    case scheduleBackoff(peer: String, delayMs: Int)
    case cancelBackoff(String)
}

/// Decides how the Mac GATT central recovers when the phone invalidates its
/// service or the link drops. A pending `connect` does not time out, so a
/// disconnect arms one connect and keeps the scan running. Backoff is only
/// for a refused connect or a rediscovery that finds nothing.
struct BLECentralMachine {
    static let baseDelayMs = 500
    static let maxDelayMs = 8_000

    private struct Peer: Equatable {
        enum Phase: Equatable {
            case idle
            case connecting
            case connected
            case ready
            case recovering
        }

        var phase: Phase = .idle
        var failures = 0
        var connectPending = false
        var recoveringLink = false
    }

    private var peers: [String: Peer] = [:]
    private var radioOn = false

    static func retryDelayMs(failures: Int) -> Int {
        let exponent = min(max(failures - 1, 0), 10)
        let scaled = baseDelayMs << exponent
        return min(maxDelayMs, max(baseDelayMs, scaled))
    }

    mutating func handle(_ event: BLECentralEvent) -> [BLECentralAction] {
        switch event {
        case .poweredOn:
            return radioReturned()
        case .radioOff:
            return radioLost()
        case .discovered(let id):
            return discovered(id)
        case .connected(let id):
            return connected(id)
        case .connectFailed(let id):
            return connectFailed(id)
        case .disconnected(let id):
            return disconnected(id)
        case .serviceInvalidated(let id):
            return serviceInvalidated(id)
        case .servicesMissing(let id):
            return servicesMissing(id)
        case .linkReady(let id):
            return linkReady(id)
        case .backoffFired(let id):
            return backoffFired(id)
        }
    }

    private mutating func radioReturned() -> [BLECentralAction] {
        radioOn = true
        var actions: [BLECentralAction] = [.restartScan]
        for id in peers.keys.sorted() {
            guard var peer = peers[id] else { continue }
            // A second connect is harmless, and a power cycle invalidates the previous one.
            if peer.phase == .ready {
                continue
            }
            peer.connectPending = true
            peer.phase = .connecting
            peers[id] = peer
            actions.append(.connect(id))
        }
        actions.append(.note(currentNote()))
        return actions
    }

    private mutating func radioLost() -> [BLECentralAction] {
        radioOn = false
        var actions: [BLECentralAction] = []
        for id in peers.keys.sorted() {
            guard var peer = peers[id] else { continue }
            let active = peer.phase != .idle || peer.connectPending
            if active {
                actions.append(.clearPipe(id))
                actions.append(.dropPeer(id))
            }
            actions.append(.cancelBackoff(id))
            let comeBack = active || peer.recoveringLink
            peer = Peer()
            peer.recoveringLink = comeBack
            peers[id] = peer
        }
        return actions
    }

    private mutating func discovered(_ id: String) -> [BLECentralAction] {
        var peer = peers[id] ?? Peer()
        guard radioOn else {
            peers[id] = peer
            return []
        }
        if peer.phase == .ready || peer.phase == .connected || peer.phase == .recovering {
            peers[id] = peer
            return []
        }
        peer.connectPending = true
        peer.phase = .connecting
        peers[id] = peer
        return [.connect(id)]
    }

    private mutating func connected(_ id: String) -> [BLECentralAction] {
        var peer = peers[id] ?? Peer()
        peer.phase = .connected
        peer.connectPending = false
        peer.failures = 0
        peers[id] = peer
        return [.cancelBackoff(id), .rediscover(id)]
    }

    private mutating func connectFailed(_ id: String) -> [BLECentralAction] {
        var peer = peers[id] ?? Peer()
        peer.phase = .idle
        peer.connectPending = false
        peer.recoveringLink = true
        peer.failures += 1
        let delay = Self.retryDelayMs(failures: peer.failures)
        peers[id] = peer
        return [
            .scheduleBackoff(peer: id, delayMs: delay),
            .scan,
            .note(currentNote()),
        ]
    }

    private mutating func disconnected(_ id: String) -> [BLECentralAction] {
        var peer = peers[id] ?? Peer()
        peer.phase = .connecting
        peer.connectPending = true
        peer.recoveringLink = true
        peer.failures = 0
        peers[id] = peer
        var actions: [BLECentralAction] = [
            .clearPipe(id),
            .dropPeer(id),
            .cancelBackoff(id),
            .connect(id),
        ]
        if radioOn {
            actions.append(.scan)
        }
        actions.append(.note(currentNote()))
        return actions
    }

    private mutating func serviceInvalidated(_ id: String) -> [BLECentralAction] {
        var peer = peers[id] ?? Peer()
        peer.phase = .recovering
        peer.recoveringLink = true
        peer.connectPending = false
        peers[id] = peer
        return [
            .clearPipe(id),
            .cancelBackoff(id),
            .rediscover(id),
            .note(currentNote()),
        ]
    }

    private mutating func servicesMissing(_ id: String) -> [BLECentralAction] {
        var peer = peers[id] ?? Peer()
        guard peer.phase == .connected || peer.phase == .recovering || peer.phase == .ready else {
            peers[id] = peer
            return []
        }
        peer.phase = .recovering
        peer.recoveringLink = true
        peer.connectPending = false
        peer.failures += 1
        let delay = Self.retryDelayMs(failures: peer.failures)
        peers[id] = peer
        return [
            .clearPipe(id),
            .scheduleBackoff(peer: id, delayMs: delay),
            .note(currentNote()),
        ]
    }

    private mutating func linkReady(_ id: String) -> [BLECentralAction] {
        var peer = peers[id] ?? Peer()
        peer.phase = .ready
        peer.connectPending = false
        peer.recoveringLink = false
        peer.failures = 0
        peers[id] = peer
        return [.cancelBackoff(id), .note(currentNote())]
    }

    private mutating func backoffFired(_ id: String) -> [BLECentralAction] {
        guard radioOn, var peer = peers[id] else { return [] }
        if peer.phase == .ready || peer.connectPending {
            return []
        }
        if peer.phase == .recovering || peer.phase == .connected {
            return [.rediscover(id), .note(currentNote())]
        }
        peer.connectPending = true
        peer.phase = .connecting
        peer.recoveringLink = true
        peers[id] = peer
        return [.connect(id), .scan, .note(currentNote())]
    }

    private func currentNote() -> BLELinkNote {
        if peers.values.contains(where: { $0.phase == .ready }) {
            return .connected
        }
        if peers.values.contains(where: \.recoveringLink) {
            return .reconnecting
        }
        return .scanning
    }
}
