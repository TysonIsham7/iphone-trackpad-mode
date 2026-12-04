import Foundation
import Network

/// Listens for phone datagrams and answers on the same flow.
final class UDPServer {
    private var listener: NWListener?
    private var connections: [String: NWConnection] = [:]
    var onFrame: ((String, InputFrame) -> Void)?
    var onListening: ((UInt16) -> Void)?
    var onError: ((String) -> Void)?

    func start(named name: String) {
        do {
            guard let port = NWEndpoint.Port(rawValue: LinkConstants.port) else { return }
            let listener = try NWListener(using: Self.parameters(), on: port)
            listener.service = NWListener.Service(name: name, type: LinkConstants.serviceType)
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.onListening?(listener.port?.rawValue ?? LinkConstants.port)
                case .failed(let error):
                    self?.onError?(error.localizedDescription)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.take(connection)
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            onError?(error.localizedDescription)
        }
    }

    func send(_ frame: InputFrame, to peer: String) {
        guard let data = frame.encode(), let connection = connections[peer] else { return }
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    private func take(_ connection: NWConnection) {
        let peer = String(UInt(bitPattern: ObjectIdentifier(connection)))
        connections[peer] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                connection.cancel()
                self?.connections[peer] = nil
            default:
                break
            }
        }
        connection.start(queue: .main)
        receive(peer: peer, connection: connection)
    }

    private func receive(peer: String, connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            if let data, let frame = InputFrame.decode(data) {
                self?.onFrame?(peer, frame)
            }
            if error == nil, self?.connections[peer] != nil {
                self?.receive(peer: peer, connection: connection)
            }
        }
    }

    private static func parameters() -> NWParameters {
        let parameters = NWParameters.udp
        parameters.includePeerToPeer = true
        return parameters
    }
}
