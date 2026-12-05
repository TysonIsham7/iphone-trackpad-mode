import Foundation

protocol LinkKeyStore: AnyObject {
    func loadIdentity() -> String
    func loadKey(for peer: String) -> Data?
    func saveKey(_ key: Data, for peer: String)
    func deleteKey(for peer: String)
}

final class MemoryKeyStore: LinkKeyStore {
    private var identity: String
    private var keys: [String: Data] = [:]

    init(identity: String) {
        self.identity = identity
    }

    func loadIdentity() -> String { identity }

    func loadKey(for peer: String) -> Data? { keys[peer] }

    func saveKey(_ key: Data, for peer: String) { keys[peer] = key }

    func deleteKey(for peer: String) { keys[peer] = nil }
}
