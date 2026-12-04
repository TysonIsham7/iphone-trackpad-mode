import Foundation

enum LinkChoice: Equatable {
    /// Bonjour on the local network. This is the v0 path.
    case localNetwork
    /// A host and UDP port. Use this for a Tailscale address or any other IP path.
    case address(host: String, port: UInt16)
    /// Reserved. An iOS app cannot advertise the HID service, so this link does not connect.
    case bluetooth
}

enum LinkState: Equatable {
    case idle
    case searching
    case ready
    case failed(String)
}

protocol InputLink: AnyObject {
    var choice: LinkChoice { get }
    func start()
    func stop()
    func send(_ frame: InputFrame)
    var onFrame: ((InputFrame) -> Void)? { get set }
    var onState: ((LinkState) -> Void)? { get set }
}

/// Placeholder so a Bluetooth transport can be swapped in without touching call sites.
final class UnavailableLink: InputLink {
    let choice: LinkChoice = .bluetooth
    var onFrame: ((InputFrame) -> Void)?
    var onState: ((LinkState) -> Void)?

    func start() {
        onState?(.failed(
            "Bluetooth isn't available in this build. iOS won't let an app advertise the HID service."
        ))
    }

    func stop() {}

    func send(_ frame: InputFrame) {}
}
