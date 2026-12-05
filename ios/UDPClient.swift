import Foundation
import Network

struct DiscoveredMac: Identifiable, Equatable {
    var id: String
    var name: String
}

/// UDP link used for both Bonjour and a typed address. Bluetooth is a different type.
final class UDPClient: InputLink {
    private(set) var choice: LinkChoice = .localNetwork
    var onFrame: ((InputFrame) -> Void)?
    var onState: ((LinkState) -> Void)?
    var onMacs: (([DiscoveredMac]) -> Void)?

    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var endpoints: [String: NWEndpoint] = [:]

    func start() {
        switch choice {
        case .localNetwork:
            browse()
        case .address(let host, let port):
            connect(host: host, port: port)
        case .bluetooth:
            break
        }
    }

    func stop() {
        browser?.cancel()
        browser = nil
        connection?.cancel()
        connection = nil
        endpoints.removeAll()
        DispatchQueue.main.async { [weak self] in
            self?.onMacs?([])
        }
    }

    func send(_ frame: InputFrame) {
        guard let data = frame.encode() else { return }
        connection?.send(content: data, completion: .contentProcessed { _ in })
    }

    func useLocalNetwork() {
        choice = .localNetwork
        stop()
        browse()
    }

    func use(host: String, port: UInt16) {
        choice = .address(host: host, port: port)
        browser?.cancel()
        browser = nil
        connect(host: host, port: port)
    }

    func connect(id: String) {
        guard let endpoint = endpoints[id] else { return }
        choice = .localNetwork
        open(endpoint)
    }

    private func browse() {
        connection?.cancel()
        connection = nil
        let browser = NWBrowser(for: .bonjour(type: LinkConstants.serviceType, domain: nil), using: Self.parameters())
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            self?.publish(results)
        }
        browser.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state {
                self?.report(.failed(error.localizedDescription))
            }
        }
        browser.start(queue: .main)
        self.browser = browser
        report(.searching)
    }

    private func connect(host: String, port: UInt16) {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            report(.failed("That port isn't valid."))
            return
        }
        open(.hostPort(host: NWEndpoint.Host(host), port: nwPort))
    }

    private func open(_ endpoint: NWEndpoint) {
        connection?.cancel()
        let connection = NWConnection(to: endpoint, using: Self.parameters())
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.receive(on: connection)
                self?.report(.ready)
            case .failed(let error):
                self?.report(.failed(error.localizedDescription))
            case .cancelled:
                break
            default:
                break
            }
        }
        connection.start(queue: .main)
        self.connection = connection
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            if let data, let frame = InputFrame.decode(data) {
                DispatchQueue.main.async {
                    self?.onFrame?(frame)
                }
            }
            if error == nil, connection.state == .ready {
                self?.receive(on: connection)
            }
        }
    }

    private func publish(_ results: Set<NWBrowser.Result>) {
        var found: [DiscoveredMac] = []
        var map: [String: NWEndpoint] = [:]
        for result in results {
            let named = Self.identity(result.endpoint)
            map[named.id] = result.endpoint
            found.append(DiscoveredMac(id: named.id, name: named.name))
        }
        found.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        endpoints = map
        DispatchQueue.main.async { [weak self] in
            self?.onMacs?(found)
        }
    }

    private func report(_ state: LinkState) {
        DispatchQueue.main.async { [weak self] in
            self?.onState?(state)
        }
    }

    private static func parameters() -> NWParameters {
        let parameters = NWParameters.udp
        parameters.includePeerToPeer = true
        return parameters
    }

    private static func identity(_ endpoint: NWEndpoint) -> (id: String, name: String) {
        switch endpoint {
        case .service(let name, _, let domain, _):
            let title = name.isEmpty ? "Mac" : name
            return ("\(title).\(domain)", title)
        case .hostPort(let host, let port):
            return ("\(host):\(port)", "\(host)")
        default:
            let raw = String(describing: endpoint)
            return (raw, raw)
        }
    }
}
