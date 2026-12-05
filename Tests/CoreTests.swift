import XCTest
@testable import TrackpadCore

final class CoreTests: XCTestCase {
    func testMoveRoundTripAndStableBytes() throws {
        var frame = InputFrame.move(dx: 2, dy: -3)
        frame.sequence = 1
        let data = try XCTUnwrap(frame.encode())
        XCTAssertEqual(Array(data), [0xA7, 0x01, 0x01, 0x00, 0x01, 0x00, 0x02, 0x00, 0xFD, 0xFF])
        XCTAssertEqual(InputFrame.decode(data), frame)
    }

    func testEveryKindRoundTrips() throws {
        let frames: [InputFrame] = [
            InputFrame.button(InputFrame.leftButton, down: true),
            InputFrame.scroll(dx: -4, dy: 9, phase: .ended),
            InputFrame.key(code: 0x00, down: true, flags: [.shift, .command]),
            InputFrame.releaseAll(),
            InputFrame.hello("Studio Mac"),
            InputFrame.pair("048215"),
            InputFrame.paired("Studio Mac"),
            InputFrame.reject(),
            InputFrame.goodbye(),
            InputFrame.text("é"),
        ]
        for frame in frames {
            let decoded = InputFrame.decode(try XCTUnwrap(frame.encode()))
            XCTAssertEqual(decoded, frame)
        }
        XCTAssertNil(InputFrame.pair("12").encode())
        XCTAssertNil(InputFrame.decode(Data([0x00])))
    }

    func testSequenceWindow() {
        XCTAssertTrue(SequenceOrder.isNewer(1, than: 0))
        XCTAssertFalse(SequenceOrder.isNewer(0, than: 1))
        XCTAssertTrue(SequenceOrder.isNewer(0, than: 65535))
        XCTAssertFalse(SequenceOrder.isNewer(65535, than: 0))
        XCTAssertFalse(SequenceOrder.isNewer(5, than: 5))
    }

    func testGainZonesAndRemainder() {
        XCTAssertLessThan(PointerCurve.gain(pointsPerSecond: 10), 0.7)
        XCTAssertGreaterThan(PointerCurve.gain(pointsPerSecond: 3000), 3)
        var curve = PointerCurve()
        let first = curve.advance(dx: 0.2, dy: 0, dt: 0.016)
        XCTAssertEqual(first.0, 0)
        XCTAssertGreaterThan(curve.remainderX, 0)
        XCTAssertLessThan(abs(curve.remainderX), 1)
        var produced = 0
        for _ in 0..<30 {
            produced += Int(curve.advance(dx: 0.2, dy: 0, dt: 0.016).0)
        }
        XCTAssertGreaterThan(produced, 0)
    }

    func testPredictionNetsToTheRealPoint() {
        var ledger = PredictionLedger()
        XCTAssertEqual(ledger.predict(totalFromCommit: Vec(dx: 10, dy: 0)).dx, 10)
        let correction = ledger.commit(delta: Vec(dx: 8, dy: 0))
        XCTAssertEqual(correction.dx, -2)
        XCTAssertEqual(ledger.cancel().dx, 0)

        var again = PredictionLedger()
        _ = again.predict(totalFromCommit: Vec(dx: 4, dy: -2))
        XCTAssertEqual(again.cancel(), Vec(dx: -4, dy: 2))
    }

    func testOutboxCollapsesMovesAndKeepsClicks() {
        var box = Outbox()
        var sequence: UInt16 = 1
        box.pointer(dx: 1, dy: 2)
        box.pointer(dx: 3, dy: 4)
        box.keep(.button(InputFrame.leftButton, down: true))
        box.dropPointer()
        let kept = box.take(sequence: &sequence)
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(kept[0].kind, .button)

        box.pointer(dx: 5, dy: 0)
        box.pointer(dx: 1, dy: -2)
        box.keep(.releaseAll())
        let both = box.take(sequence: &sequence)
        XCTAssertEqual(both.map(\.kind), [.move, .releaseAll])
        XCTAssertEqual(both[0].dx, 6)
        XCTAssertEqual(both[0].dy, -2)
        XCTAssertEqual(both[0].sequence, 2)
        XCTAssertEqual(both[1].sequence, 3)
    }

    func testPairingCodeAndGate() {
        var fixed = SplitMix(state: 1)
        let code = PairingCode.generate(using: &fixed)
        XCTAssertTrue(PairingCode.isWellFormed(code))
        XCTAssertTrue(PairingCode.matches("123456", "123456"))
        XCTAssertFalse(PairingCode.matches("123456", "123457"))
        XCTAssertFalse(PairingCode.matches("12345", "123456"))
        XCTAssertFalse(PairingCode.isWellFormed("12 456"))

        var gate = PairingGate(code: "111222")
        XCTAssertEqual(gate.receive(kind: .hello, peer: "a", attempt: nil), .replyHello)
        XCTAssertEqual(gate.receive(kind: .move, peer: "a", attempt: nil), .ignore)
        XCTAssertEqual(gate.receive(kind: .pair, peer: "a", attempt: "000000"), .reject)
        XCTAssertEqual(gate.receive(kind: .pair, peer: "a", attempt: "111222"), .paired)
        XCTAssertEqual(gate.receive(kind: .move, peer: "a", attempt: nil), .acceptInput)
        XCTAssertEqual(gate.receive(kind: .move, peer: "b", attempt: nil), .ignore)
        XCTAssertEqual(gate.receive(kind: .goodbye, peer: "a", attempt: nil), .ignore)
        XCTAssertEqual(gate.receive(kind: .key, peer: "a", attempt: nil), .ignore)

        gate.replaceCode("333444")
        for _ in 0..<4 {
            XCTAssertEqual(gate.receive(kind: .pair, peer: "c", attempt: "000000"), .reject)
        }
        XCTAssertEqual(gate.receive(kind: .pair, peer: "c", attempt: "000000"), .rotateCode)
    }

    func testBluetoothLinkDoesNotConnect() {
        let link = UnavailableLink()
        var state: LinkState?
        link.onState = { state = $0 }
        link.start()
        guard case .failed = state else {
            return XCTFail("expected a failure, got \(String(describing: state))")
        }
    }

    func testKeyMap() {
        XCTAssertEqual(KeyCoding.key(for: "a")?.code, 0x00)
        XCTAssertEqual(KeyCoding.key(for: "A")?.flags, .shift)
        XCTAssertEqual(KeyCoding.key(for: "!")?.code, 0x12)
        XCTAssertEqual(KeyCoding.macCode(hidUsage: 0x52), KeyCoding.arrowUp)
        XCTAssertNil(KeyCoding.key(for: "é"))
    }

    func testTapDragScrollAndEdges() {
        let bounds = Rect(x: 0, y: 0, width: 200, height: 400)
        var pad = GestureDecider()

        _ = pad.began(id: 1, at: Point(x: 100, y: 100), time: 0, bounds: bounds)
        let tap = pad.ended(id: 1, at: Point(x: 101, y: 100), time: 0.1, bounds: bounds)
        XCTAssertTrue(tap.contains(.leftClick))

        _ = pad.began(id: 2, at: Point(x: 100, y: 100), time: 0.3, bounds: bounds)
        let drag = pad.moved(id: 2, to: Point(x: 130, y: 110), time: 0.36, bounds: bounds)
        XCTAssertTrue(drag.contains(.leftButton(down: true)))
        XCTAssertTrue(drag.contains { if case .pointer = $0 { return true } else { return false } })
        let release = pad.ended(id: 2, at: Point(x: 130, y: 110), time: 0.5, bounds: bounds)
        XCTAssertTrue(release.contains(.leftButton(down: false)))

        var two = GestureDecider()
        _ = two.began(id: 1, at: Point(x: 40, y: 40), time: 1, bounds: bounds)
        _ = two.began(id: 2, at: Point(x: 70, y: 40), time: 1, bounds: bounds)
        _ = two.ended(id: 1, at: Point(x: 40, y: 40), time: 1.1, bounds: bounds)
        let right = two.ended(id: 2, at: Point(x: 70, y: 42), time: 1.12, bounds: bounds)
        XCTAssertTrue(right.contains(.rightClick))

        var scroll = GestureDecider()
        _ = scroll.began(id: 1, at: Point(x: 40, y: 80), time: 2, bounds: bounds)
        _ = scroll.began(id: 2, at: Point(x: 80, y: 80), time: 2, bounds: bounds)
        let moved = scroll.moved(id: 1, to: Point(x: 40, y: 40), time: 2.1, bounds: bounds)
        XCTAssertTrue(moved.contains { if case .scroll(_, .began, _) = $0 { return true } else { return false } })
        XCTAssertTrue(moved.contains { if case .scroll(_, .changed, _) = $0 { return true } else { return false } })

        var edge = GestureDecider()
        let touch = edge.began(id: 1, at: Point(x: 2, y: 200), time: 0, bounds: bounds)
        XCTAssertTrue(touch.contains(.edgeHaptic))
        let held = edge.sample(time: 0.41)
        XCTAssertTrue(held.contains(.exitMode))

        var swipe = GestureDecider()
        _ = swipe.began(id: 1, at: Point(x: 2, y: 200), time: 0, bounds: bounds)
        let inward = swipe.moved(id: 1, to: Point(x: 40, y: 200), time: 0.05, bounds: bounds)
        XCTAssertTrue(inward.contains(.exitMode))

        var bottom = GestureDecider()
        let down = bottom.began(id: 1, at: Point(x: 100, y: 395), time: 0, bounds: bounds)
        XCTAssertTrue(down.contains(.edgeHaptic))
        XCTAssertFalse(bottom.sample(time: 0.8).contains(.exitMode))

        var slide = GestureDecider()
        _ = slide.began(id: 1, at: Point(x: 2, y: 100), time: 0, bounds: bounds)
        let along = slide.moved(id: 1, to: Point(x: 2, y: 140), time: 0.05, bounds: bounds)
        XCTAssertTrue(along.contains { if case .pointer(let v) = $0 { return v.dx == 0 && v.dy > 0 } else { return false } })
        XCTAssertFalse(along.contains { if case .pointer(let v) = $0 { return v.dx < 0 } else { return false } })

        var three = GestureDecider()
        _ = three.began(id: 1, at: Point(x: 40, y: 200), time: 0, bounds: bounds)
        _ = three.began(id: 2, at: Point(x: 80, y: 200), time: 0, bounds: bounds)
        _ = three.began(id: 3, at: Point(x: 120, y: 200), time: 0, bounds: bounds)
        _ = three.moved(id: 1, to: Point(x: 40, y: 150), time: 0.1, bounds: bounds)
        _ = three.moved(id: 2, to: Point(x: 80, y: 150), time: 0.1, bounds: bounds)
        _ = three.moved(id: 3, to: Point(x: 120, y: 150), time: 0.1, bounds: bounds)
        _ = three.ended(id: 1, at: Point(x: 40, y: 150), time: 0.2, bounds: bounds)
        _ = three.ended(id: 2, at: Point(x: 80, y: 150), time: 0.2, bounds: bounds)
        let mission = three.ended(id: 3, at: Point(x: 120, y: 150), time: 0.2, bounds: bounds)
        XCTAssertTrue(mission.contains(.missionControl))
    }

    func testMomentumSkipsASlowFlick() {
        XCTAssertTrue(ScrollMomentum.steps(velocity: Vec(dx: 0, dy: 50)).isEmpty)
        XCTAssertFalse(ScrollMomentum.steps(velocity: Vec(dx: 0, dy: -1200)).isEmpty)
    }
}

private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
