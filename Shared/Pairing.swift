import Foundation

enum PairingCode {
    static func generate() -> String {
        var generator = SystemRandomNumberGenerator()
        return generate(using: &generator)
    }

    static func generate(using generator: inout some RandomNumberGenerator) -> String {
        var digits = ""
        for _ in 0..<6 {
            digits.append(String(Int.random(in: 0...9, using: &generator)))
        }
        return digits
    }

    static func isWellFormed(_ code: String) -> Bool {
        let bytes = Array(code.utf8)
        return bytes.count == 6 && bytes.allSatisfy { $0 >= 48 && $0 <= 57 }
    }

    /// Compares six-digit codes without returning early on the first mismatch.
    static func matches(_ offered: String, _ expected: String) -> Bool {
        let left = Array(offered.utf8)
        let right = Array(expected.utf8)
        guard left.count == 6, right.count == 6 else { return false }
        var difference: UInt8 = 0
        for index in 0..<6 {
            difference |= left[index] ^ right[index]
        }
        return difference == 0
    }
}

enum PairDecision: Equatable {
    case replyHello
    case paired
    case reject
    case rotateCode
    case acceptInput
    case ignore
}

/// Confirms a peer with the code shown on the Mac, then accepts input only from that peer.
struct PairingGate {
    private(set) var code: String
    private(set) var peer: String?
    private var failures = 0
    var failureLimit = 5

    init(code: String) {
        self.code = code
    }

    mutating func replaceCode(_ code: String) {
        self.code = code
        peer = nil
        failures = 0
    }

    mutating func receive(kind: FrameKind, peer: String, attempt: String?) -> PairDecision {
        switch kind {
        case .hello:
            return .replyHello
        case .pair:
            if PairingCode.matches(attempt ?? "", code) {
                self.peer = peer
                failures = 0
                return .paired
            }
            failures += 1
            if failures >= failureLimit {
                self.peer = nil
                failures = 0
                return .rotateCode
            }
            return .reject
        case .goodbye:
            if self.peer == peer {
                self.peer = nil
            }
            return .ignore
        case .move, .button, .scroll, .key, .text, .releaseAll:
            return self.peer == peer ? .acceptInput : .ignore
        case .paired, .reject, .offer, .accept, .confirm, .sealed:
            return .ignore
        }
    }
}
