import Foundation

enum GestureOutput: Equatable {
    case pointer(Vec)
    case leftClick
    case rightClick
    case leftButton(down: Bool)
    case scroll(Vec, ScrollPhase, momentumOK: Bool)
    case missionControl
    case appExpose
    case previousSpace
    case nextSpace
    case edgeHaptic
    case edgeStop
    case exitMode
}

/// Raw touch samples in, pointer and click decisions out.
/// The bottom edge stops the pointer and never exits: that edge belongs to iOS.
struct GestureDecider {
    struct Config: Equatable {
        var slop: Double = 8
        var tapMax: Double = 0.28
        var dragArm: Double = 0.45
        var dragHold: Double = 0.12
        var edgeBand: Double = 12
        var edgeHold: Double = 0.40
        var edgeSwipe: Double = 28
        var threeFingerTravel: Double = 24
    }

    var config = Config()

    private struct Finger {
        var last: Point
        var start: Point
        var startTime: Double
        var travel: Double
    }

    private enum Side {
        case left, right, top
    }

    private var fingers: [Int: Finger] = [:]
    private var finished: [Finger] = []
    private var peakCount = 0
    private var moved = false
    private var dragging = false
    private var dragArmed = false
    private var scrolling = false
    private var didScroll = false
    private var lastTapAt: Double?
    private var exitSent = false
    private var hapticArmed = true
    private var edgeEnteredAt: Double?
    private var edgeAnchor: Point?
    private var bounds = Rect(x: 0, y: 0, width: 1, height: 1)

    var isIdle: Bool { fingers.isEmpty && !dragging }
    var isTrackingPointer: Bool { dragging || (fingers.count == 1 && moved) }

    mutating func cancel() -> [GestureOutput] {
        var out: [GestureOutput] = []
        if dragging {
            out.append(.leftButton(down: false))
        }
        if scrolling {
            out.append(.scroll(.zero, .cancelled, momentumOK: false))
        }
        clearGesture()
        dragging = false
        dragArmed = false
        scrolling = false
        return out
    }

    mutating func began(id: Int, at point: Point, time: Double, bounds: Rect) -> [GestureOutput] {
        self.bounds = bounds
        if fingers.isEmpty {
            clearGesture()
            if let lastTapAt, time - lastTapAt <= config.dragArm, time - lastTapAt >= 0 {
                dragArmed = true
                self.lastTapAt = nil
            } else {
                dragArmed = false
            }
        }
        fingers[id] = Finger(last: point, start: point, startTime: time, travel: 0)
        peakCount = max(peakCount, fingers.count)
        var out: [GestureOutput] = []
        if fingers.count >= 2 {
            dragArmed = false
            if dragging {
                dragging = false
                out.append(.leftButton(down: false))
            }
        }
        if fingers.count >= 3, scrolling {
            scrolling = false
            didScroll = true
            out.append(.scroll(.zero, .cancelled, momentumOK: false))
        }
        out.append(contentsOf: noteEdge(at: point, time: time))
        return out
    }

    mutating func moved(id: Int, to point: Point, time: Double, bounds: Rect) -> [GestureOutput] {
        self.bounds = bounds
        guard var finger = fingers[id] else { return [] }
        let delta = Vec(dx: point.x - finger.last.x, dy: point.y - finger.last.y)
        finger.travel += span(delta.dx, delta.dy)
        finger.last = point
        fingers[id] = finger
        if exitSent {
            return []
        }

        var out: [GestureOutput] = []
        if peakCount >= 3 {
            if scrolling {
                scrolling = false
                didScroll = true
                out.append(.scroll(.zero, .cancelled, momentumOK: false))
            }
        } else if fingers.count == 2 {
            if finger.travel > config.slop {
                if !scrolling {
                    scrolling = true
                    didScroll = true
                    out.append(.scroll(.zero, .began, momentumOK: false))
                }
                moved = true
                out.append(.scroll(delta, .changed, momentumOK: false))
            }
        } else if fingers.count == 1 {
            if dragArmed, finger.travel > config.slop, !dragging {
                dragging = true
                dragArmed = false
                out.append(.leftButton(down: true))
            }
            if dragging || finger.travel > config.slop {
                moved = true
                let clamped = clamp(delta, at: point)
                if clamped.dx != 0 || clamped.dy != 0 {
                    out.append(.pointer(clamped))
                }
            }
        }
        out.append(contentsOf: noteEdge(at: point, time: time))
        out.append(contentsOf: swipeExit(start: finger.start, now: point))
        return out
    }

    mutating func ended(id: Int, at point: Point, time: Double, bounds: Rect) -> [GestureOutput] {
        var out: [GestureOutput] = []
        if fingers[id] != nil {
            out.append(contentsOf: moved(id: id, to: point, time: time, bounds: bounds))
        }
        guard let finger = fingers.removeValue(forKey: id) else { return out }
        finished.append(finger)
        if scrolling, fingers.count < 2 {
            scrolling = false
            out.append(.scroll(.zero, .ended, momentumOK: !inBand(point)))
        }
        guard fingers.isEmpty else { return out }

        if dragging {
            dragging = false
            out.append(.leftButton(down: false))
        } else if peakCount >= 3 {
            out.append(contentsOf: threeFingerAction())
        } else if peakCount == 2, !didScroll, finished.allSatisfy(isTap) {
            out.append(.rightClick)
        } else if peakCount == 1, let only = finished.first {
            let duration = time - only.startTime
            if dragArmed {
                dragArmed = false
                if isTap(only), duration <= config.tapMax {
                    out.append(.leftClick)
                    lastTapAt = time
                }
            } else if !moved, isTap(only), duration <= config.tapMax {
                out.append(.leftClick)
                lastTapAt = time
            }
        }

        if inBand(point) {
            out.append(.edgeStop)
        }
        let savedTap = lastTapAt
        clearGesture()
        lastTapAt = savedTap
        return out
    }

    mutating func sample(time: Double) -> [GestureOutput] {
        guard !exitSent else { return [] }
        var out: [GestureOutput] = []
        if fingers.count == 1, let only = fingers.values.first,
           dragArmed, !dragging, time - only.startTime >= config.dragHold {
            dragging = true
            dragArmed = false
            out.append(.leftButton(down: true))
        }
        out.append(contentsOf: holdExit(time: time))
        return out
    }

    private func isTap(_ finger: Finger) -> Bool {
        finger.travel <= config.slop
    }

    private mutating func clearGesture() {
        fingers.removeAll(keepingCapacity: true)
        finished.removeAll(keepingCapacity: true)
        peakCount = 0
        moved = false
        scrolling = false
        didScroll = false
        exitSent = false
        hapticArmed = true
        edgeEnteredAt = nil
        edgeAnchor = nil
    }

    private func sides(at point: Point) -> [Side] {
        var found: [Side] = []
        if point.x <= bounds.minX + config.edgeBand { found.append(.left) }
        if point.x >= bounds.maxX - config.edgeBand { found.append(.right) }
        if point.y <= bounds.minY + config.edgeBand { found.append(.top) }
        return found
    }

    private func inBand(_ point: Point) -> Bool {
        if !sides(at: point).isEmpty { return true }
        return point.y >= bounds.maxY - config.edgeBand
    }

    private func clamp(_ delta: Vec, at point: Point) -> Vec {
        var next = delta
        let band = config.edgeBand
        if point.x <= bounds.minX + band { next.dx = max(0, next.dx) }
        if point.x >= bounds.maxX - band { next.dx = min(0, next.dx) }
        if point.y <= bounds.minY + band { next.dy = max(0, next.dy) }
        if point.y >= bounds.maxY - band { next.dy = min(0, next.dy) }
        return next
    }

    private mutating func noteEdge(at point: Point, time: Double) -> [GestureOutput] {
        var out: [GestureOutput] = []
        if inBand(point), hapticArmed {
            hapticArmed = false
            out.append(.edgeHaptic)
        }
        if !inBand(point) {
            hapticArmed = true
        }
        let exits = sides(at: point)
        if exits.isEmpty {
            edgeEnteredAt = nil
            edgeAnchor = nil
            return out
        }
        if edgeEnteredAt == nil {
            edgeEnteredAt = time
            edgeAnchor = point
        }
        out.append(contentsOf: holdExit(time: time))
        return out
    }

    private mutating func holdExit(time: Double) -> [GestureOutput] {
        guard let started = edgeEnteredAt, let anchor = edgeAnchor, !exitSent else { return [] }
        let finger = fingers.values.min { $0.startTime < $1.startTime }
        let place = finger?.last ?? anchor
        let travel = span(place.x - anchor.x, place.y - anchor.y)
        guard time - started >= config.edgeHold, travel <= config.slop else { return [] }
        return markExit()
    }

    private mutating func swipeExit(start: Point, now: Point) -> [GestureOutput] {
        guard !exitSent else { return [] }
        for side in sides(at: start) {
            let inward: Double
            switch side {
            case .left: inward = now.x - start.x
            case .right: inward = start.x - now.x
            case .top: inward = now.y - start.y
            }
            if inward >= config.edgeSwipe {
                return markExit()
            }
        }
        return []
    }

    private mutating func markExit() -> [GestureOutput] {
        guard !exitSent else { return [] }
        exitSent = true
        var out: [GestureOutput] = []
        if dragging {
            dragging = false
            dragArmed = false
            out.append(.leftButton(down: false))
        }
        out.append(.exitMode)
        return out
    }

    private func threeFingerAction() -> [GestureOutput] {
        guard finished.count >= 3 else { return [] }
        let count = Double(finished.count)
        let startX = finished.reduce(0) { $0 + $1.start.x } / count
        let startY = finished.reduce(0) { $0 + $1.start.y } / count
        let endX = finished.reduce(0) { $0 + $1.last.x } / count
        let endY = finished.reduce(0) { $0 + $1.last.y } / count
        let dx = endX - startX
        let dy = endY - startY
        guard span(dx, dy) >= config.threeFingerTravel else { return [] }
        if abs(dx) > abs(dy) {
            return [dx < 0 ? .previousSpace : .nextSpace]
        }
        return [dy < 0 ? .missionControl : .appExpose]
    }
}
