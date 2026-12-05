import Foundation

enum FrameKind: UInt8 {
    case move = 1
    case button = 2
    case scroll = 3
    case key = 4
    case releaseAll = 5
    case hello = 6
    case pair = 7
    case paired = 8
    case reject = 9
    case goodbye = 10
    case text = 11
    case offer = 12
    case accept = 13
    case confirm = 14
    case sealed = 15
}

enum ScrollPhase: UInt8 {
    case began = 1
    case changed = 2
    case ended = 3
    case cancelled = 4
    case momentum = 5
}

struct KeyFlags: OptionSet, Equatable {
    var rawValue: UInt8
    static let shift = KeyFlags(rawValue: 1 << 0)
    static let control = KeyFlags(rawValue: 1 << 1)
    static let option = KeyFlags(rawValue: 1 << 2)
    static let command = KeyFlags(rawValue: 1 << 3)
}

enum LinkConstants {
    static let serviceType = "_glasstap._udp"
    static let port: UInt16 = 49710
    static let maxTextBytes = 64
    static let maxBlobBytes = 1200
    static let magic: UInt8 = 0xA7
    static let version: UInt8 = 1
    /// Custom GATT service. This is not the Bluetooth HID service.
    static let bleService = "F3C1A8E0-5B14-4D7A-9C21-6E0B4A71D2C8"
    static let blePhoneToMac = "F3C1A8E0-5B14-4D7A-9C21-6E0B4A71D2C9"
    static let bleMacToPhone = "F3C1A8E0-5B14-4D7A-9C21-6E0B4A71D2CA"
    static let hidService = "1812"
}

enum SequenceOrder {
    /// True when `seq` is ahead of `last` inside a 32768-wide window.
    static func isNewer(_ seq: UInt16, than last: UInt16) -> Bool {
        let delta = seq &- last
        return delta != 0 && delta < 0x8000
    }
}

/// One datagram. Unused fields stay zero for kinds that don't need them.
struct InputFrame: Equatable {
    var kind: FrameKind
    var sequence: UInt16 = 0
    var flags: UInt8 = 0
    var dx: Int16 = 0
    var dy: Int16 = 0
    var button: UInt8 = 0
    var down: Bool = false
    var keyCode: UInt16 = 0
    var phase: ScrollPhase = .changed
    var text: String = ""
    var bytes: Data = Data()

    var predicted: Bool {
        get { flags & 1 != 0 }
        set { flags = newValue ? (flags | 1) : (flags & ~1) }
    }

    var keyFlags: KeyFlags {
        get { KeyFlags(rawValue: flags) }
        set { flags = newValue.rawValue }
    }

    static func move(dx: Int16, dy: Int16, predicted: Bool = false) -> InputFrame {
        var frame = InputFrame(kind: .move, dx: dx, dy: dy)
        frame.predicted = predicted
        return frame
    }

    static func button(_ button: UInt8, down: Bool) -> InputFrame {
        InputFrame(kind: .button, button: button, down: down)
    }

    static func scroll(dx: Int16, dy: Int16, phase: ScrollPhase) -> InputFrame {
        InputFrame(kind: .scroll, dx: dx, dy: dy, phase: phase)
    }

    static func key(code: UInt16, down: Bool, flags: KeyFlags) -> InputFrame {
        var frame = InputFrame(kind: .key, down: down, keyCode: code)
        frame.keyFlags = flags
        return frame
    }

    static func releaseAll() -> InputFrame {
        InputFrame(kind: .releaseAll)
    }

    static func hello(_ name: String) -> InputFrame {
        InputFrame(kind: .hello, text: clip(name))
    }

    static func pair(_ code: String) -> InputFrame {
        InputFrame(kind: .pair, text: code)
    }

    static func paired(_ name: String) -> InputFrame {
        InputFrame(kind: .paired, text: clip(name))
    }

    static func reject() -> InputFrame {
        InputFrame(kind: .reject)
    }

    static func goodbye() -> InputFrame {
        InputFrame(kind: .goodbye)
    }

    static func text(_ value: String) -> InputFrame {
        InputFrame(kind: .text, text: clip(value))
    }

    static let leftButton: UInt8 = 1
    static let rightButton: UInt8 = 2

    func encode() -> Data? {
        var data = Data([
            LinkConstants.magic,
            LinkConstants.version,
            kind.rawValue,
            flags,
        ])
        data.appendLE(sequence)
        switch kind {
        case .move, .scroll:
            data.appendLE(dx)
            data.appendLE(dy)
            if kind == .scroll {
                data.append(phase.rawValue)
            }
        case .button:
            data.append(button)
            data.append(down ? 1 : 0)
        case .key:
            data.appendLE(keyCode)
            data.append(down ? 1 : 0)
        case .releaseAll, .reject, .goodbye:
            break
        case .hello, .paired, .text:
            guard let bytes = InputFrame.clip(text).data(using: .utf8), bytes.count <= LinkConstants.maxTextBytes else {
                return nil
            }
            data.appendLE(UInt16(bytes.count))
            data.append(bytes)
        case .pair:
            guard PairingCode.isWellFormed(text), let bytes = text.data(using: .utf8), bytes.count == 6 else {
                return nil
            }
            data.append(bytes)
        case .offer, .accept, .confirm, .sealed:
            guard bytes.count <= LinkConstants.maxBlobBytes else { return nil }
            data.appendLE(UInt16(bytes.count))
            data.append(bytes)
        }
        return data
    }

    static func decode(_ data: Data) -> InputFrame? {
        var reader = FrameReader(data)
        guard let magic = reader.u8(), magic == LinkConstants.magic,
              let version = reader.u8(), version == LinkConstants.version,
              let kindRaw = reader.u8(), let kind = FrameKind(rawValue: kindRaw),
              let flags = reader.u8(),
              let sequence = reader.u16() else {
            return nil
        }
        var frame = InputFrame(kind: kind, sequence: sequence, flags: flags)
        switch kind {
        case .move:
            guard let dx = reader.i16(), let dy = reader.i16(), reader.isAtEnd else { return nil }
            frame.dx = dx
            frame.dy = dy
        case .scroll:
            guard let dx = reader.i16(), let dy = reader.i16(),
                  let phaseRaw = reader.u8(), let phase = ScrollPhase(rawValue: phaseRaw),
                  reader.isAtEnd else { return nil }
            frame.dx = dx
            frame.dy = dy
            frame.phase = phase
        case .button:
            guard let button = reader.u8(), let down = reader.u8(), reader.isAtEnd else { return nil }
            frame.button = button
            frame.down = down == 1
        case .key:
            guard let code = reader.u16(), let down = reader.u8(), reader.isAtEnd else { return nil }
            frame.keyCode = code
            frame.down = down == 1
        case .releaseAll, .reject, .goodbye:
            guard reader.isAtEnd else { return nil }
        case .hello, .paired, .text:
            guard let count = reader.u16(), let text = reader.string(Int(count)), reader.isAtEnd else { return nil }
            frame.text = text
        case .pair:
            guard let text = reader.string(6), PairingCode.isWellFormed(text), reader.isAtEnd else { return nil }
            frame.text = text
        case .offer, .accept, .confirm, .sealed:
            guard let count = reader.u16(), let blob = reader.bytes(Int(count)), reader.isAtEnd else { return nil }
            frame.bytes = blob
        }
        return frame
    }

    static func clip(_ text: String) -> String {
        var out = ""
        var count = 0
        for character in text {
            let bytes = character.utf8.count
            if count + bytes > LinkConstants.maxTextBytes { break }
            out.append(character)
            count += bytes
        }
        return out
    }
}

private struct FrameReader {
    let data: Data
    var index = 0

    init(_ data: Data) {
        self.data = data
    }

    var isAtEnd: Bool { index == data.count }

    mutating func u8() -> UInt8? {
        guard index < data.count else { return nil }
        let value = data[index]
        index += 1
        return value
    }

    mutating func u16() -> UInt16? {
        guard index + 2 <= data.count else { return nil }
        let value = UInt16(data[index]) | (UInt16(data[index + 1]) << 8)
        index += 2
        return value
    }

    mutating func i16() -> Int16? {
        guard let bits = u16() else { return nil }
        return Int16(bitPattern: bits)
    }

    mutating func string(_ count: Int) -> String? {
        guard let slice = bytes(count) else { return nil }
        return String(data: slice, encoding: .utf8)
    }

    mutating func bytes(_ count: Int) -> Data? {
        guard count >= 0, index + count <= data.count else { return nil }
        let slice = data.subdata(in: index..<(index + count))
        index += count
        return slice
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}
