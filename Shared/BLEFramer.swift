import Foundation

/// Splits a datagram into GATT writes and assembles them again.
struct BLEFramer {
    private var incoming: [UInt8: Data] = [:]
    private var expect: UInt8 = 0
    private var total: UInt8 = 0

    static func split(_ payload: Data, chunkSize: Int) -> [Data] {
        let room = max(1, chunkSize - 2)
        let parts = max(1, (payload.count + room - 1) / room)
        guard parts <= 255 else { return [] }
        var out: [Data] = []
        var offset = 0
        for index in 0..<parts {
            let end = min(offset + room, payload.count)
            var chunk = Data([UInt8(index), UInt8(parts)])
            if offset < end {
                chunk.append(payload.subdata(in: offset..<end))
            }
            out.append(chunk)
            offset = end
        }
        return out
    }

    mutating func append(_ chunk: Data) -> Data? {
        guard chunk.count >= 2 else { return nil }
        let index = chunk[0]
        let count = chunk[1]
        if index == 0 {
            incoming.removeAll(keepingCapacity: true)
            expect = 0
            total = count
        }
        guard count == total, index == expect, total > 0 else { return nil }
        incoming[index] = Data(chunk.dropFirst(2))
        expect += 1
        guard expect == total else { return nil }
        var all = Data()
        for piece in 0..<total {
            all.append(incoming[piece] ?? Data())
        }
        incoming.removeAll(keepingCapacity: true)
        expect = 0
        total = 0
        return all
    }
}
