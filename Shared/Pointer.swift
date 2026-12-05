import Foundation

struct PointerCurve {
    private(set) var remainderX: Double = 0
    private(set) var remainderY: Double = 0

    /// Finger delta in points. `dt` is the sample interval in seconds.
    /// Gain rises with speed. Sub-point remainder stays here.
    mutating func advance(dx: Double, dy: Double, dt: Double) -> (Int16, Int16) {
        let interval = min(max(dt, 0.001), 0.05)
        let speed = span(dx, dy) / interval
        let gain = Self.gain(pointsPerSecond: speed)
        let scaledX = dx * gain + remainderX
        let scaledY = dy * gain + remainderY
        let wholeX = scaledX.rounded(.towardZero)
        let wholeY = scaledY.rounded(.towardZero)
        remainderX = scaledX - wholeX
        remainderY = scaledY - wholeY
        return (clamp(wholeX), clamp(wholeY))
    }

    mutating func resetRemainder() {
        remainderX = 0
        remainderY = 0
    }

    /// Precision zone under ~90 pt/s, then a steep curve up to a little past 4x.
    static func gain(pointsPerSecond speed: Double) -> Double {
        if speed < 90 {
            return 0.55 + (speed / 90) * 0.25
        }
        let t = min(1, (speed - 90) / 2400)
        return 0.80 + (t * t) * 3.4
    }

    private func clamp(_ value: Double) -> Int16 {
        let limited = min(max(value, Double(Int16.min)), Double(Int16.max))
        return Int16(limited)
    }
}

/// Relative prediction. `predict` pre-sends. `commit` returns only the part
/// that was not already sent. `cancel` undoes an unconfirmed prediction.
struct PredictionLedger {
    private var outstanding = Vec.zero

    mutating func commit(delta: Vec) -> Vec {
        let fresh = Vec(dx: delta.dx - outstanding.dx, dy: delta.dy - outstanding.dy)
        outstanding = .zero
        return fresh
    }

    mutating func predict(totalFromCommit: Vec) -> Vec {
        let extra = Vec(
            dx: totalFromCommit.dx - outstanding.dx,
            dy: totalFromCommit.dy - outstanding.dy
        )
        outstanding = totalFromCommit
        return extra
    }

    mutating func cancel() -> Vec {
        let undo = Vec(dx: -outstanding.dx, dy: -outstanding.dy)
        outstanding = .zero
        return undo
    }
}

enum ScrollMomentum {
    /// A short burst of decaying pixel steps. Empty when the flick is slow.
    static func steps(velocity: Vec, step: Double = 0.016, count: Int = 5) -> [Vec] {
        let speed = span(velocity.dx, velocity.dy)
        guard speed >= 400 else { return [] }
        var current = velocity
        var out: [Vec] = []
        for _ in 0..<count {
            current.dx *= 0.62
            current.dy *= 0.62
            let piece = Vec(dx: current.dx * step, dy: current.dy * step)
            if span(piece.dx, piece.dy) < 0.4 { break }
            out.append(piece)
        }
        return out
    }
}
