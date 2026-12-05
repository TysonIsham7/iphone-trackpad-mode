import Foundation

/// Collapses pointer motion into the latest delta and never drops clicks, keys, or scrolls.
struct Outbox {
    private var dx: Int32 = 0
    private var dy: Int32 = 0
    private var hasMove = false
    private var urgent: [InputFrame] = []

    mutating func pointer(dx: Int16, dy: Int16) {
        self.dx += Int32(dx)
        self.dy += Int32(dy)
        hasMove = true
    }

    mutating func keep(_ frame: InputFrame) {
        urgent.append(frame)
    }

    mutating func dropPointer() {
        dx = 0
        dy = 0
        hasMove = false
    }

    mutating func take(sequence: inout UInt16) -> [InputFrame] {
        var out: [InputFrame] = []
        if hasMove {
            let x = Int16(clamping: dx)
            let y = Int16(clamping: dy)
            if x != 0 || y != 0 {
                var frame = InputFrame.move(dx: x, dy: y)
                frame.sequence = sequence
                sequence &+= 1
                out.append(frame)
            }
            dx = 0
            dy = 0
            hasMove = false
        }
        for index in urgent.indices {
            urgent[index].sequence = sequence
            sequence &+= 1
        }
        out.append(contentsOf: urgent)
        urgent.removeAll(keepingCapacity: true)
        return out
    }
}
