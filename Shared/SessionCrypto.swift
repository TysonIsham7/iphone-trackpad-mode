#if canImport(CryptoKit)
import CryptoKit
#elseif canImport(Crypto)
import Crypto
#endif
import Foundation

/// Rejects a counter that was already accepted, or that fell behind the window.
struct ReplayWindow {
    private var highest: UInt64 = 0
    private var seen: UInt64 = 0

    mutating func accept(_ counter: UInt64) -> Bool {
        guard counter > 0 else { return false }
        if highest == 0 {
            highest = counter
            seen = 1
            return true
        }
        if counter > highest {
            let shift = counter - highest
            seen = shift >= 64 ? 1 : (seen << shift) | 1
            highest = counter
            return true
        }
        let age = highest - counter
        guard age < 64 else { return false }
        let bit = UInt64(1) << age
        guard seen & bit == 0 else { return false }
        seen |= bit
        return true
    }
}

enum SecureStep: Equatable {
    case send(InputFrame)
    case needCode
    case live
    case failed
}

/// X25519, then AES-GCM. The 6-digit value is a short authentication string
/// both sides compute. It is compared by the person and never sent.
final class SecureChannel {
    enum Role {
        case phone
        case mac
    }

    let role: Role
    let identity: String
    private(set) var peerIdentity = ""
    private(set) var sas: String?
    private(set) var isLive = false
    var expectsCode: Bool { rekeyStored == nil && !isLive }
    private(set) var longTermToStore: Data?

    private var ephemeral = Curve25519.KeyAgreement.PrivateKey()
    private var peerPublic: Data?
    private var confirmKey: SymmetricKey?
    private var sendKey: SymmetricKey?
    private var receiveKey: SymmetricKey?
    private var sasSend: SymmetricKey?
    private var sasReceive: SymmetricKey?
    private var sasLongTerm: Data?
    private var rekeySend: SymmetricKey?
    private var rekeyReceive: SymmetricKey?
    private var rekeyStored: Data?
    private var sendCounter: UInt64 = 0
    private var replay = ReplayWindow()
    private var waitingForSAS = false
    private var rekey = false

    init(role: Role, identity: String) {
        self.role = role
        self.identity = identity
    }

    func makeOffer() -> InputFrame {
        ephemeral = Curve25519.KeyAgreement.PrivateKey()
        resetSession()
        var frame = InputFrame(kind: .offer)
        frame.bytes = HandshakeBlob(rekey: false, publicKey: ephemeral.publicKey.rawRepresentation, tag: nil, identity: identity).encode()
        return frame
    }

    /// Mac side. `key` looks up a stored link key for the phone's identity.
    func acceptOffer(_ frame: InputFrame, key: (String) -> Data?) -> InputFrame? {
        guard frame.kind == .offer, let blob = HandshakeBlob.decode(frame.bytes, tagged: false) else { return nil }
        ephemeral = Curve25519.KeyAgreement.PrivateKey()
        sendCounter = 0
        replay = ReplayWindow()
        peerIdentity = blob.identity
        peerPublic = blob.publicKey
        let knownKey = key(blob.identity)
        guard let shared = agree(blob.publicKey) else { return nil }
        let transcript = Self.transcript(
            phonePublic: blob.publicKey,
            macPublic: ephemeral.publicKey.rawRepresentation,
            phoneID: blob.identity,
            macID: identity
        )
        let material = Self.material(shared: shared, transcript: transcript)
        sas = material.sas
        confirmKey = material.confirm
        sasSend = material.macToPhone
        sasReceive = material.phoneToMac
        sasLongTerm = material.longTerm
        var rekeyTag: Data?
        if let knownKey {
            let key = SymmetricKey(data: knownKey)
            rekeyTag = Self.mac(key: key, label: "rekey-mac", transcript: transcript)
            rekeyStored = knownKey
            installRekey(shared: shared, longTerm: knownKey, transcript: transcript)
            rekeySend = sendKey
            rekeyReceive = receiveKey
            sendKey = nil
            receiveKey = nil
        }
        var reply = InputFrame(kind: .accept)
        reply.bytes = HandshakeBlob(
            rekey: rekeyTag != nil,
            publicKey: ephemeral.publicKey.rawRepresentation,
            tag: Self.mac(key: material.confirm, label: "sas-mac", transcript: transcript),
            rekeyTag: rekeyTag,
            identity: identity
        ).encode()
        return reply
    }

    /// Phone side. A rekey that checks out returns a confirm frame and goes live.
    /// A new pairing verifies the Mac's tag, then waits for the typed SAS.
    func takeAccept(_ frame: InputFrame, key: (String) -> Data?) -> SecureStep {
        guard frame.kind == .accept, let blob = HandshakeBlob.decode(frame.bytes, tagged: true),
              let tag = blob.tag, let shared = agree(blob.publicKey) else { return .failed }
        peerIdentity = blob.identity
        peerPublic = blob.publicKey
        let knownKey = key(blob.identity)
        let transcript = Self.transcript(
            phonePublic: ephemeral.publicKey.rawRepresentation,
            macPublic: blob.publicKey,
            phoneID: identity,
            macID: blob.identity
        )
        let material = Self.material(shared: shared, transcript: transcript)
        let expected = Self.mac(key: material.confirm, label: "sas-mac", transcript: transcript)
        guard tagsEqual(expected, tag) else { return .failed }
        sas = material.sas
        confirmKey = material.confirm
        sendKey = material.phoneToMac
        receiveKey = material.macToPhone
        longTermToStore = material.longTerm
        if blob.rekey, let knownKey, let rekeyTag = blob.rekeyTag {
            let key = SymmetricKey(data: knownKey)
            let rekeyExpected = Self.mac(key: key, label: "rekey-mac", transcript: transcript)
            if tagsEqual(rekeyExpected, rekeyTag) {
                confirmKey = key
                installRekey(shared: shared, longTerm: knownKey, transcript: transcript)
                rekey = true
                sas = nil
                waitingForSAS = false
                isLive = true
                longTermToStore = knownKey
                return .send(confirmFrame(Self.mac(key: key, label: "rekey-phone", transcript: transcript)))
            }
        }
        waitingForSAS = true
        return .needCode
    }

    /// Phone side, after the person types the digits shown on the Mac.
    func confirmSAS(_ digits: String) -> InputFrame? {
        guard waitingForSAS, let sas, PairingCode.matches(digits, sas),
              let confirmKey, let peerPublic else { return nil }
        let transcript = Self.transcript(
            phonePublic: ephemeral.publicKey.rawRepresentation,
            macPublic: peerPublic,
            phoneID: identity,
            macID: peerIdentity
        )
        waitingForSAS = false
        isLive = true
        sendCounter = 0
        replay = ReplayWindow()
        return confirmFrame(Self.mac(key: confirmKey, label: "sas-phone", transcript: transcript))
    }

    /// Mac side.
    func takeConfirm(_ frame: InputFrame) -> Bool {
        guard frame.kind == .confirm, frame.bytes.count == 16,
              let confirmKey, let peerPublic else { return false }
        let phonePublic = peerPublic
        let macPublic = ephemeral.publicKey.rawRepresentation
        let transcript = Self.transcript(
            phonePublic: phonePublic,
            macPublic: macPublic,
            phoneID: peerIdentity,
            macID: identity
        )
        let sasTag = Self.mac(key: confirmKey, label: "sas-phone", transcript: transcript)
        let rekeyTag: Data? = rekeyStored.map { stored in
            Self.mac(key: SymmetricKey(data: stored), label: "rekey-phone", transcript: transcript)
        }
        if let rekeyTag, tagsEqual(rekeyTag, frame.bytes), let rekeySend, let rekeyReceive {
            sendKey = rekeySend
            receiveKey = rekeyReceive
            longTermToStore = rekeyStored
            rekey = true
        } else if tagsEqual(sasTag, frame.bytes) {
            sendKey = sasSend
            receiveKey = sasReceive
            longTermToStore = sasLongTerm
            rekey = false
        } else {
            return false
        }
        isLive = true
        sendCounter = 0
        replay = ReplayWindow()
        return true
    }

    func seal(_ frame: InputFrame) -> InputFrame? {
        guard isLive, let sendKey, let plain = frame.encode() else { return nil }
        sendCounter += 1
        do {
            let nonce = try Self.nonce(sendCounter)
            let box = try AES.GCM.seal(plain, using: sendKey, nonce: nonce, authenticating: Self.aad)
            guard let combined = box.combined else { return nil }
            var sealed = InputFrame(kind: .sealed)
            sealed.bytes = combined
            return sealed
        } catch {
            return nil
        }
    }

    func open(_ frame: InputFrame) -> InputFrame? {
        guard isLive, frame.kind == .sealed, let receiveKey else { return nil }
        do {
            let box = try AES.GCM.SealedBox(combined: frame.bytes)
            let plain = try AES.GCM.open(box, using: receiveKey, authenticating: Self.aad)
            guard let counter = Self.counter(from: box.nonce), replay.accept(counter) else { return nil }
            return InputFrame.decode(plain)
        } catch {
            return nil
        }
    }

    private func confirmFrame(_ tag: Data) -> InputFrame {
        var frame = InputFrame(kind: .confirm)
        frame.bytes = tag
        return frame
    }

    private func resetSession() {
        sas = nil
        isLive = false
        waitingForSAS = false
        rekey = false
        confirmKey = nil
        sendKey = nil
        receiveKey = nil
        sasSend = nil
        sasReceive = nil
        sasLongTerm = nil
        rekeySend = nil
        rekeyReceive = nil
        rekeyStored = nil
        longTermToStore = nil
        sendCounter = 0
        replay = ReplayWindow()
    }

    private func agree(_ raw: Data) -> SharedSecret? {
        guard let key = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw) else { return nil }
        return try? ephemeral.sharedSecretFromKeyAgreement(with: key)
    }

    private func installRekey(shared: SharedSecret, longTerm: Data, transcript: Data) {
        let salt = longTerm
        sendKey = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: Data("session-v1/\(role == .phone ? "phone" : "mac")".utf8) + transcript,
            outputByteCount: 32
        )
        let other: String = role == .phone ? "mac" : "phone"
        receiveKey = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: Data("session-v1/\(other)".utf8) + transcript,
            outputByteCount: 32
        )
    }

    private static func material(shared: SharedSecret, transcript: Data) -> (
        sas: String,
        confirm: SymmetricKey,
        longTerm: Data,
        phoneToMac: SymmetricKey,
        macToPhone: SymmetricKey
    ) {
        let sasKey = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data(),
            sharedInfo: Data("sas-v1".utf8) + transcript,
            outputByteCount: 4
        )
        let sasData = sasKey.withUnsafeBytes { Data($0) }
        let value = sasData.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let sas = String(format: "%06d", Int(value % 1_000_000))
        let confirm = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data(),
            sharedInfo: Data("confirm-v1".utf8) + transcript,
            outputByteCount: 32
        )
        let longKey = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data(),
            sharedInfo: Data("long-term-v1".utf8) + transcript,
            outputByteCount: 32
        )
        let longTerm = longKey.withUnsafeBytes { Data($0) }
        let phoneToMac = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data(),
            sharedInfo: Data("p2m-v1".utf8) + transcript,
            outputByteCount: 32
        )
        let macToPhone = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data(),
            sharedInfo: Data("m2p-v1".utf8) + transcript,
            outputByteCount: 32
        )
        return (sas, confirm, longTerm, phoneToMac, macToPhone)
    }

    private static func transcript(phonePublic: Data, macPublic: Data, phoneID: String, macID: String) -> Data {
        var data = Data()
        data.append(phonePublic)
        data.append(macPublic)
        data.append(contentsOf: phoneID.utf8)
        data.append(0)
        data.append(contentsOf: macID.utf8)
        return data
    }

    private static func mac(key: SymmetricKey, label: String, transcript: Data) -> Data {
        var message = Data(label.utf8)
        message.append(transcript)
        let code = HMAC<SHA256>.authenticationCode(for: message, using: key)
        return Data(code.prefix(16))
    }

    private static let aad = Data("trackpad-v1".utf8)

    private static func nonce(_ counter: UInt64) throws -> AES.GCM.Nonce {
        var bytes = Data(repeating: 0, count: 12)
        var big = counter.bigEndian
        withUnsafeBytes(of: &big) { raw in
            bytes.replaceSubrange(4..<12, with: raw)
        }
        return try AES.GCM.Nonce(data: bytes)
    }

    private static func counter(from nonce: AES.GCM.Nonce) -> UInt64? {
        let bytes = nonce.withUnsafeBytes { Data($0) }
        guard bytes.count == 12 else { return nil }
        var big: UInt64 = 0
        for byte in bytes.dropFirst(4) {
            big = (big << 8) | UInt64(byte)
        }
        return big
    }
}

private struct HandshakeBlob {
    var rekey: Bool
    var publicKey: Data
    var tag: Data?
    var rekeyTag: Data?
    var identity: String

    func encode() -> Data {
        var data = Data([rekey ? 1 : 0])
        data.append(publicKey)
        if let tag {
            data.append(tag)
        }
        if let rekeyTag {
            data.append(rekeyTag)
        }
        data.append(contentsOf: identity.utf8)
        return data
    }

    static func decode(_ data: Data, tagged: Bool) -> HandshakeBlob? {
        let rekey = data.first == 1
        var header = 1 + 32
        if tagged {
            header += 16
            if rekey { header += 16 }
        }
        guard data.count > header else { return nil }
        let publicKey = data.subdata(in: 1..<33)
        let tag: Data?
        let rekeyTag: Data?
        let idStart: Int
        if tagged {
            tag = data.subdata(in: 33..<49)
            if rekey {
                rekeyTag = data.subdata(in: 49..<65)
                idStart = 65
            } else {
                rekeyTag = nil
                idStart = 49
            }
        } else {
            tag = nil
            rekeyTag = nil
            idStart = 33
        }
        guard let identity = String(data: data.subdata(in: idStart..<data.count), encoding: .utf8),
              !identity.isEmpty else { return nil }
        return HandshakeBlob(rekey: rekey, publicKey: publicKey, tag: tag, rekeyTag: rekeyTag, identity: identity)
    }
}

func tagsEqual(_ left: Data, _ right: Data) -> Bool {
    guard left.count == right.count, !left.isEmpty else { return false }
    var difference: UInt8 = 0
    for index in 0..<left.count {
        difference |= left[index] ^ right[index]
    }
    return difference == 0
}
