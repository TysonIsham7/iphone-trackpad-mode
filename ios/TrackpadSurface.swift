import SwiftUI
import UIKit

struct TrackpadSurface: UIViewRepresentable {
    @ObservedObject var model: SessionModel

    func makeUIView(context: Context) -> TrackpadCanvas {
        let view = TrackpadCanvas()
        view.model = model
        return view
    }

    func updateUIView(_ view: TrackpadCanvas, context: Context) {
        view.model = model
        view.sync()
    }
}

final class TrackpadCanvas: UIView {
    weak var model: SessionModel? {
        didSet { model?.dropHandler = { [weak self] in self?.dropInFlight() } }
    }

    private var decider = GestureDecider()
    private var touchIDs: [ObjectIdentifier: Int] = [:]
    private var nextID = 1
    private var committed: Point?
    private var lastSampleTime: Double?
    private var timer: Timer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .black
        isOpaque = true
    }

    required init?(coder: NSCoder) {
        return nil
    }

    func sync() {
        guard let model else { return }
        if !model.gestureLive {
            dropInFlight()
        }
    }

    func dropInFlight() {
        timer?.invalidate()
        timer = nil
        decider = GestureDecider()
        touchIDs.removeAll()
        committed = nil
        lastSampleTime = nil
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard model?.gestureLive == true else { return }
        armTimer()
        for touch in touches {
            consume(touch, event: event, ended: false)
            predict(touch, event: event)
        }
        model?.flush()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard model?.gestureLive == true else { return }
        for touch in touches {
            consume(touch, event: event, ended: false)
            predict(touch, event: event)
        }
        model?.flush()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard model?.gestureLive == true else { return }
        for touch in touches {
            consume(touch, event: event, ended: true)
        }
        model?.flush()
        stopTimerIfIdle()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        dropInFlight()
        model?.cancelGesture()
    }

    private func consume(_ touch: UITouch, event: UIEvent?, ended: Bool) {
        let samples = ended ? [touch] : (event?.coalescedTouches(for: touch) ?? [touch])
        for sample in samples {
            let (id, isNew) = identify(touch)
            let place = sample.location(in: self)
            let point = Point(x: place.x, y: place.y)
            let area = Rect(x: 0, y: 0, width: self.bounds.width, height: self.bounds.height)
            let time = sample.timestamp
            let dt = sampleInterval(until: time)
            let outputs: [GestureOutput]
            if ended {
                outputs = decider.ended(id: id, at: point, time: time, bounds: area)
                touchIDs.removeValue(forKey: ObjectIdentifier(touch))
                if decider.isIdle {
                    committed = nil
                }
            } else if isNew {
                outputs = decider.began(id: id, at: point, time: time, bounds: area)
                committed = point
            } else {
                outputs = decider.moved(id: id, to: point, time: time, bounds: area)
                committed = point
            }
            model?.ingest(outputs, sampleDT: dt)
        }
    }

    private func predict(_ touch: UITouch, event: UIEvent?) {
        guard decider.isTrackingPointer, let committed,
              let predicted = event?.predictedTouches(for: touch)?.last else { return }
        let place = predicted.location(in: self)
        model?.ingestPrediction(total: Vec(dx: place.x - committed.x, dy: place.y - committed.y))
    }

    private func sampleInterval(until time: Double) -> Double {
        let dt = lastSampleTime.map { max(0.001, time - $0) } ?? 0.008
        lastSampleTime = time
        return dt
    }

    private func identify(_ touch: UITouch) -> (Int, Bool) {
        let key = ObjectIdentifier(touch)
        if let id = touchIDs[key] { return (id, false) }
        let id = nextID
        nextID += 1
        touchIDs[key] = id
        return (id, true)
    }

    private func armTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard model?.gestureLive == true else { return }
        let outputs = decider.sample(time: CACurrentMediaTime())
        model?.ingest(outputs, sampleDT: 0.05)
        model?.flush()
        stopTimerIfIdle()
    }

    private func stopTimerIfIdle() {
        if decider.isIdle {
            timer?.invalidate()
            timer = nil
        }
    }
}
