// Derived from celt/cwrs.c and celt/vq.c. See LICENSE.
import Foundation

/// Enumerates signed pulse vectors of fixed dimension and L1 norm in CELT wire order.
struct PulseCodebook {
    let dimensions: Int
    let pulses: Int
    let count: UInt32
    private let rowWidth: Int
    private let combinations: [UInt32]

    init(dimensions: Int, pulses: Int) {
        precondition(dimensions >= 2 && pulses > 0)
        self.dimensions = dimensions
        self.pulses = pulses
        let width = pulses + 2
        rowWidth = width
        var table = [UInt32](repeating: 0, count: (dimensions + 1) * width)
        table[0] = 1
        for n in 1...dimensions {
            for k in 1..<width {
                let i = n * width + k
                table[i] = table[i - width] + table[i - 1] + table[i - width - 1]
            }
        }
        combinations = table
        let last = dimensions * width + pulses
        count = table[last] + table[last + 1]
    }

    func index(of vector: [Int]) -> UInt32 {
        precondition(vector.count == dimensions)
        var index: UInt32 = vector[dimensions - 1] < 0 ? 1 : 0
        var remaining = abs(vector[dimensions - 1])
        for i in (0..<dimensions - 1).reversed() {
            let row = (dimensions - i) * rowWidth
            index += combinations[row + remaining]
            remaining += abs(vector[i])
            if vector[i] < 0 { index += combinations[row + remaining + 1] }
        }
        return index
    }

    func vector(at index: UInt32) -> [Int] {
        precondition(index < count)
        var ordinal = index
        var remaining = pulses
        var result: [Int] = []
        result.reserveCapacity(dimensions)
        for n in stride(from: dimensions, to: 1, by: -1) {
            let row = n * rowWidth
            let negativeBoundary = combinations[row + remaining + 1]
            let negative = ordinal >= negativeBoundary
            if negative { ordinal -= negativeBoundary }
            let previous = remaining
            while combinations[row + remaining] > ordinal { remaining -= 1 }
            ordinal -= combinations[row + remaining]
            result.append(negative ? remaining - previous : previous - remaining)
        }
        result.append(ordinal == 0 ? remaining : -remaining)
        return result
    }
}

enum CELTSpread: Int { case none, light, normal, aggressive }

func rotatePulseVector(_ vector: inout [Float], inverse: Bool, blocks: Int, pulses: Int, spread: CELTSpread) {
    let size = vector.count
    guard 2 * pulses < size, spread != .none else { return }
    let factor = [0,15,10,5][spread.rawValue]
    #if FixedPoint
    let gain = Int((Int64(32767*size)*Int64(CELTFixedMath.reciprocal(size+factor*pulses))) >> 31)
    let angle = CELTFixedMath.q15(gain,gain) >> 1
    let c = Float(CELTFixedMath.cosine(angle)), s = Float(CELTFixedMath.cosine(32767-angle))
    #else
    let gain = Float(size) / Float(size + factor * pulses)
    let angle = 0.5 * (gain * gain)
    let halfPi = Float(3.141592653) * 0.5
    let c = Float(cos(Double(halfPi * angle)))
    let s = Float(cos(Double(halfPi * (1 - angle))))
    #endif
    let length = size / blocks
    var stride2 = 0
    if size >= 8 * blocks {
        stride2 = 1
        while (stride2 * stride2 + stride2) * blocks + blocks / 4 < size { stride2 += 1 }
    }
    for block in 0..<blocks {
        let base = block * length
        func rotate(_ step: Int, _ cosine: Float, _ sine: Float) {
            func pair(_ i: Int) {
                let a = vector[base + i], b = vector[base + i + step]
                #if FixedPoint
                let x = Int((a*16384).rounded()), y = Int((b*16384).rounded())
                vector[base+i+step] = Float((Int(cosine)*y+Int(sine)*x+16384) >> 15)/16384
                vector[base+i] = Float((Int(cosine)*x-Int(sine)*y+16384) >> 15)/16384
                #else
                vector[base + i + step] = cosine * b + sine * a
                vector[base + i] = cosine * a - sine * b
                #endif
            }
            for i in 0..<length - step { pair(i) }
            for i in (0..<max(0, length - 2 * step)).reversed() { pair(i) }
        }
        if inverse {
            if stride2 > 0 { rotate(stride2, s, c) }
            rotate(1, c, s)
        } else {
            rotate(1, c, -s)
            if stride2 > 0 { rotate(stride2, s, -c) }
        }
    }
}
