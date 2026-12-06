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

enum PairingAgreement: Equatable {
    case classical
    case hybrid
}

enum PairingWire {
    static let version: UInt8 = 2
    static let flagRekey: UInt8 = 0x01
    static let flagSupportsHybrid: UInt8 = 0x02
    static let flagUsesHybrid: UInt8 = 0x04
    static let x25519Bytes = 32
    static let xwingPublicBytes = 1216
    static let xwingCiphertextBytes = 1120
    static let tagBytes = 16

    static let hybridNote = "pairing: negotiated hybrid X-Wing"
    static let fallbackNote = "pairing: classical X25519 fallback, NOT post-quantum"
    static let downgradeNote = "pairing: refused classical downgrade; both sides support hybrid"
}

/// Holds an X-Wing private key on OS versions that ship `XWingMLKEM768X25519`.
@available(iOS 26, macOS 26, *)
final class XWingEphemeral {
    let xwing: XWingMLKEM768X25519.PrivateKey

    init(_ xwing: XWingMLKEM768X25519.PrivateKey) {
        self.xwing = xwing
    }
}

/// X-Wing (ML-KEM-768 + X25519) when both peers can, otherwise X25519.
/// AES-GCM seals the packets. The 6-digit value is a short authentication
/// string both sides compute. It is compared by the person and never sent.
final class SecureChannel {
    enum Role {
        case phone
        case mac
    }

    let role: Role
    let identity: String
    /// True when this process can run X-Wing. Tests pass `false` to act like an older OS.
    let hybridAvailable: Bool
    private(set) var peerIdentity = ""
    private(set) var sas: String?
    private(set) var isLive = false
    private(set) var negotiated: PairingAgreement?
    private(set) var negotiationNote: String?
    var expectsCode: Bool { rekeyStored == nil && !isLive }
    private(set) var longTermToStore: Data?

    /// CryptoKit documents `XWingMLKEM768X25519` as iOS 26 / macOS 26 and later.
    static var platformOffersHybrid: Bool {
        if #available(iOS 26, macOS 26, *) {
            return true
        }
        return false
    }

    private var ephemeral = Curve25519.KeyAgreement.PrivateKey()
    private var xwingKey: Any?
    private var handshakeTranscript = Data()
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

    init(role: Role, identity: String, hybridAvailable: Bool? = nil) {
        self.role = role
        self.identity = identity
        self.hybridAvailable = hybridAvailable ?? Self.platformOffersHybrid
    }

    func makeOffer() -> InputFrame {
        ephemeral = Curve25519.KeyAgreement.PrivateKey()
        resetSession()
        let x25519 = ephemeral.publicKey.rawRepresentation
        var hybridPublic: Data?
        if hybridAvailable, #available(iOS 26, macOS 26, *) {
            if let key = try? XWingMLKEM768X25519.PrivateKey.generate() {
                let raw = key.publicKey.rawRepresentation
                if raw.count == PairingWire.xwingPublicBytes {
                    xwingKey = XWingEphemeral(key)
                    hybridPublic = raw
                }
            }
        }
        var frame = InputFrame(kind: .offer)
        frame.bytes = HandshakeBlob(
            supportsHybrid: hybridPublic != nil,
            rekey: false,
            x25519: x25519,
            hybrid: hybridPublic,
            tag: nil,
            identity: identity
        ).encode()
        return frame
    }

    /// Mac side. `key` looks up a stored link key for the phone's identity.
    func acceptOffer(_ frame: InputFrame, key: (String) -> Data?) -> InputFrame? {
        guard frame.kind == .offer, let blob = HandshakeBlob.decode(frame.bytes, tagged: false) else { return nil }
        if !Self.selectionIsAcceptable(
            localSupportsHybrid: hybridAvailable,
            peerSupportsHybrid: blob.supportsHybrid,
            peerUsesHybrid: blob.usesHybrid
        ) {
            log(PairingWire.downgradeNote)
            return nil
        }
        ephemeral = Curve25519.KeyAgreement.PrivateKey()
        sendCounter = 0
        replay = ReplayWindow()
        peerIdentity = blob.identity
        let knownKey = key(blob.identity)
        let macX25519 = ephemeral.publicKey.rawRepresentation
        let useHybrid = hybridAvailable && blob.supportsHybrid && blob.usesHybrid
        let shared: SymmetricKey
        let macHybrid: Data
        if useHybrid {
            guard let encapsulated = encapsulate(blob.hybrid) else { return nil }
            shared = encapsulated.secret
            macHybrid = encapsulated.ciphertext
        } else {
            guard let agreed = agree(blob.x25519) else { return nil }
            shared = Self.symmetricKey(agreed)
            macHybrid = Data()
        }
        let transcript = Self.transcript(
            hybrid: useHybrid,
            phoneX25519: blob.x25519,
            macX25519: macX25519,
            phoneHybrid: useHybrid ? (blob.hybrid ?? Data()) : Data(),
            macHybrid: macHybrid,
            phoneID: blob.identity,
            macID: identity
        )
        handshakeTranscript = transcript
        negotiated = useHybrid ? .hybrid : .classical
        log(useHybrid ? PairingWire.hybridNote : PairingWire.fallbackNote)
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
            supportsHybrid: hybridAvailable,
            rekey: rekeyTag != nil,
            x25519: macX25519,
            hybrid: useHybrid ? macHybrid : nil,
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
              let tag = blob.tag else { return .failed }
        let offeredHybrid = xwingKey != nil
        if !Self.selectionIsAcceptable(
            localSupportsHybrid: offeredHybrid,
            peerSupportsHybrid: blob.supportsHybrid,
            peerUsesHybrid: blob.usesHybrid
        ) {
            log(PairingWire.downgradeNote)
            return .failed
        }
        let useHybrid = blob.usesHybrid
        let shared: SymmetricKey
        if useHybrid {
            guard hybridAvailable, let secret = decapsulate(blob.hybrid) else { return .failed }
            shared = secret
        } else {
            guard let agreed = agree(blob.x25519) else { return .failed }
            shared = Self.symmetricKey(agreed)
        }
        peerIdentity = blob.identity
        let knownKey = key(blob.identity)
        let transcript = Self.transcript(
            hybrid: useHybrid,
            phoneX25519: ephemeral.publicKey.rawRepresentation,
            macX25519: blob.x25519,
            phoneHybrid: useHybrid ? sentHybridPublic() : Data(),
            macHybrid: useHybrid ? (blob.hybrid ?? Data()) : Data(),
            phoneID: identity,
            macID: blob.identity
        )
        handshakeTranscript = transcript
        let material = Self.material(shared: shared, transcript: transcript)
        let expected = Self.mac(key: material.confirm, label: "sas-mac", transcript: transcript)
        guard tagsEqual(expected, tag) else { return .failed }
        negotiated = useHybrid ? .hybrid : .classical
        log(useHybrid ? PairingWire.hybridNote : PairingWire.fallbackNote)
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
              let confirmKey, handshakeTranscript.isEmpty == false else { return nil }
        let transcript = handshakeTranscript
        waitingForSAS = false
        isLive = true
        sendCounter = 0
        replay = ReplayWindow()
        return confirmFrame(Self.mac(key: confirmKey, label: "sas-phone", transcript: transcript))
    }

    /// Mac side.
    func takeConfirm(_ frame: InputFrame) -> Bool {
        guard frame.kind == .confirm, frame.bytes.count == 16,
              let confirmKey, handshakeTranscript.isEmpty == false else { return false }
        let transcript = handshakeTranscript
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
        negotiated = nil
        negotiationNote = nil
        handshakeTranscript = Data()
        xwingKey = nil
        sendCounter = 0
        replay = ReplayWindow()
    }

    /// Directional session keys: our send key is the peer's receive key.
    func hasSameSessionKeys(as other: SecureChannel) -> Bool {
        guard let sendKey, let receiveKey, let otherSend = other.sendKey, let otherReceive = other.receiveKey else {
            return false
        }
        return Self.bytes(sendKey) == Self.bytes(otherReceive) && Self.bytes(receiveKey) == Self.bytes(otherSend)
    }

    /// Both advertised hybrid, so a classical selection is a downgrade.
    static func selectionIsAcceptable(
        localSupportsHybrid: Bool,
        peerSupportsHybrid: Bool,
        peerUsesHybrid: Bool
    ) -> Bool {
        if peerUsesHybrid && !peerSupportsHybrid { return false }
        if localSupportsHybrid && peerSupportsHybrid && !peerUsesHybrid { return false }
        return true
    }

    private func log(_ message: String) {
        negotiationNote = message
        print(message)
    }

    private func sentHybridPublic() -> Data {
        if #available(iOS 26, macOS 26, *) {
            if let box = xwingKey as? XWingEphemeral {
                return box.xwing.publicKey.rawRepresentation
            }
        }
        return Data()
    }

    private func encapsulate(_ raw: Data?) -> (secret: SymmetricKey, ciphertext: Data)? {
        guard #available(iOS 26, macOS 26, *),
              let raw, raw.count == PairingWire.xwingPublicBytes,
              let publicKey = try? XWingMLKEM768X25519.PublicKey(rawRepresentation: raw) else { return nil }
        guard let result = try? publicKey.encapsulate(),
              result.encapsulated.count == PairingWire.xwingCiphertextBytes else { return nil }
        return (result.sharedSecret, result.encapsulated)
    }

    private func decapsulate(_ raw: Data?) -> SymmetricKey? {
        guard #available(iOS 26, macOS 26, *),
              let raw, raw.count == PairingWire.xwingCiphertextBytes,
              let box = xwingKey as? XWingEphemeral else { return nil }
        return try? box.xwing.decapsulate(raw)
    }

    private func agree(_ raw: Data) -> SharedSecret? {
        guard let key = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw) else { return nil }
        return try? ephemeral.sharedSecretFromKeyAgreement(with: key)
    }

    private func installRekey(shared: SymmetricKey, longTerm: Data, transcript: Data) {
        let salt = longTerm
        sendKey = Self.derive(shared, salt: salt, info: Data("session-v1/\(role == .phone ? "phone" : "mac")".utf8) + transcript, bytes: 32)
        let other: String = role == .phone ? "mac" : "phone"
        receiveKey = Self.derive(shared, salt: salt, info: Data("session-v1/\(other)".utf8) + transcript, bytes: 32)
    }

    private static func material(shared: SymmetricKey, transcript: Data) -> (
        sas: String,
        confirm: SymmetricKey,
        longTerm: Data,
        phoneToMac: SymmetricKey,
        macToPhone: SymmetricKey
    ) {
        let sasKey = derive(shared, salt: Data(), info: Data("sas-v1".utf8) + transcript, bytes: 4)
        let sasData = bytes(sasKey)
        let value = sasData.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let sas = String(format: "%06d", Int(value % 1_000_000))
        let confirm = derive(shared, salt: Data(), info: Data("confirm-v1".utf8) + transcript, bytes: 32)
        let longKey = derive(shared, salt: Data(), info: Data("long-term-v1".utf8) + transcript, bytes: 32)
        let longTerm = bytes(longKey)
        let phoneToMac = derive(shared, salt: Data(), info: Data("p2m-v1".utf8) + transcript, bytes: 32)
        let macToPhone = derive(shared, salt: Data(), info: Data("m2p-v1".utf8) + transcript, bytes: 32)
        return (sas, confirm, longTerm, phoneToMac, macToPhone)
    }

    private static func derive(_ secret: SymmetricKey, salt: Data, info: Data, bytes: Int) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: secret, salt: salt, info: info, outputByteCount: bytes)
    }

    private static func symmetricKey(_ shared: SharedSecret) -> SymmetricKey {
        shared.withUnsafeBytes { SymmetricKey(data: $0) }
    }

    private static func bytes(_ key: SymmetricKey) -> Data {
        key.withUnsafeBytes { Data($0) }
    }

    /// Binds the mode, both X25519 public keys, the X-Wing public key and ciphertext, and the identities.
    private static func transcript(
        hybrid: Bool,
        phoneX25519: Data,
        macX25519: Data,
        phoneHybrid: Data,
        macHybrid: Data,
        phoneID: String,
        macID: String
    ) -> Data {
        var data = Data((hybrid ? "trackpad-xwing-v1" : "trackpad-x25519-v1").utf8)
        func append(_ chunk: Data) {
            var count = UInt32(chunk.count).bigEndian
            withUnsafeBytes(of: &count) { data.append(contentsOf: $0) }
            data.append(chunk)
        }
        append(phoneX25519)
        append(macX25519)
        append(phoneHybrid)
        append(macHybrid)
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
    var supportsHybrid: Bool
    var rekey: Bool
    var x25519: Data
    /// X-Wing public key on an offer, ciphertext on an accept. Nil selects classical.
    var hybrid: Data?
    var tag: Data?
    var rekeyTag: Data?
    var identity: String

    var usesHybrid: Bool { hybrid != nil }

    func encode() -> Data {
        var flags: UInt8 = 0
        if rekey { flags |= PairingWire.flagRekey }
        if supportsHybrid { flags |= PairingWire.flagSupportsHybrid }
        if hybrid != nil { flags |= PairingWire.flagUsesHybrid }
        var data = Data([PairingWire.version, flags])
        data.append(x25519)
        if let hybrid {
            data.append(hybrid)
        }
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
        guard data.count >= 2, data[0] == PairingWire.version else { return nil }
        let flags = data[1]
        let rekey = flags & PairingWire.flagRekey != 0
        let supportsHybrid = flags & PairingWire.flagSupportsHybrid != 0
        let usesHybrid = flags & PairingWire.flagUsesHybrid != 0
        let hybridLength = usesHybrid
            ? (tagged ? PairingWire.xwingCiphertextBytes : PairingWire.xwingPublicBytes)
            : 0
        let tagLength = tagged ? PairingWire.tagBytes : 0
        let rekeyLength = tagged && rekey ? PairingWire.tagBytes : 0
        let tail = PairingWire.x25519Bytes + hybridLength + tagLength + rekeyLength
        guard data.count > 2 + tail else { return nil }
        var index = 2
        let x25519 = data.subdata(in: index..<(index + PairingWire.x25519Bytes))
        index += PairingWire.x25519Bytes
        let hybrid: Data?
        if usesHybrid {
            hybrid = data.subdata(in: index..<(index + hybridLength))
            index += hybridLength
        } else {
            hybrid = nil
        }
        let tag: Data?
        if tagged {
            tag = data.subdata(in: index..<(index + PairingWire.tagBytes))
            index += PairingWire.tagBytes
        } else {
            tag = nil
        }
        let rekeyTag: Data?
        if tagged && rekey {
            rekeyTag = data.subdata(in: index..<(index + PairingWire.tagBytes))
            index += PairingWire.tagBytes
        } else {
            rekeyTag = nil
        }
        guard let identity = String(data: data.subdata(in: index..<data.count), encoding: .utf8),
              !identity.isEmpty else { return nil }
        return HandshakeBlob(
            supportsHybrid: supportsHybrid,
            rekey: rekey,
            x25519: x25519,
            hybrid: hybrid,
            tag: tag,
            rekeyTag: rekeyTag,
            identity: identity
        )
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
