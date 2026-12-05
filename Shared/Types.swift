import Foundation

struct Point: Equatable {
    var x: Double
    var y: Double
}

struct Vec: Equatable {
    var dx: Double
    var dy: Double
    static let zero = Vec(dx: 0, dy: 0)
}

func span(_ dx: Double, _ dy: Double) -> Double {
    (dx * dx + dy * dy).squareRoot()
}

struct Rect: Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    var minX: Double { x }
    var minY: Double { y }
    var maxX: Double { x + width }
    var maxY: Double { y + height }
}
