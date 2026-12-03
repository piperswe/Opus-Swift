// Derived from celt/kiss_fft.c (Mark Borgerding, Jean-Marc Valin) and celt/mdct.c
// (CSIRO, Xiph.Org Foundation). See LICENSE.
import Foundation

typealias ComplexPair = SIMD2<Float>

private func product(_ a: ComplexPair, _ b: ComplexPair) -> ComplexPair {
    ComplexPair(a.x * b.x - a.y * b.y, a.x * b.y + a.y * b.x)
}

private func timesMinusI(_ z: ComplexPair) -> ComplexPair { ComplexPair(z.y, -z.x) }

/// Mixed-radix KISS transform. CELT normalizes the forward transform at its input.
struct CELTFFT {
    let size: Int
    let factors: [Int]
    let permutation: [Int]
    private let roots: [ComplexPair]
    private let forwardScale: Float

    init(size: Int, standardRoots: [ComplexPair]? = nil, forwardScale: Float? = nil) throws {
        guard size > 1, size <= 32767 else { throw OpusError.badArgument }
        var n = size
        var stages: [Int] = []
        for radix in [4, 2, 3, 5] {
            while n.isMultiple(of: radix) {
                n /= radix
                if radix == 2 && stages.count > 1 {
                    stages[1] = 2
                    stages.append(4)
                } else { stages.append(radix) }
            }
        }
        guard n == 1 else { throw OpusError.badArgument }
        self.size = size
        self.forwardScale = forwardScale ?? 1/Float(size)
        factors = stages.reversed()
        let order = factors
        permutation = (0..<size).map { index in
            var digits = index
            var reversed = 0
            for radix in order {
                reversed = reversed * radix + digits % radix
                digits /= radix
            }
            return reversed
        }
        roots = standardRoots ?? (0..<size).map { k in
            let angle = (-2 * Double.pi / Double(size)) * Double(k)
            return ComplexPair(Float(cos(angle)), Float(sin(angle)))
        }
    }

    func transform(_ input: [ComplexPair], inverse: Bool = false, scaled: Bool = true) -> [ComplexPair] {
        precondition(input.count == size)
        let scale = scaled && !inverse ? forwardScale : 1
        var output = Array(repeating: ComplexPair.zero, count: size)
        for i in input.indices {
            let z = input[i] * scale
            output[permutation[i]] = inverse ? ComplexPair(z.x, -z.y) : z
        }
        var width = 1
        for radix in factors.reversed() {
            let span = width * radix
            let step = size / span
            for base in stride(from: 0, to: size, by: span) {
                for k in 0..<width {
                    let at = base + k
                    let a = output[at]
                    func term(_ lane: Int) -> ComplexPair {
                        let z = output[at + lane * width]
                        return k == 0 ? z : product(z, roots[lane * k * step])
                    }
                    switch radix {
                    case 2:
                        let b: ComplexPair
                        if width == 4 && k > 0 {
                            let z = output[at + width]
                            let halfRoot: Float = 0.7071067812
                            switch k {
                            case 1: b = ComplexPair(z.x + z.y, z.y - z.x) * halfRoot
                            case 2: b = timesMinusI(z)
                            default: b = ComplexPair(z.y - z.x, -(z.x + z.y)) * halfRoot
                            }
                        } else { b = term(1) }
                        output[at] = a + b
                        output[at + width] = a - b
                    case 3:
                        let b = term(1), c = term(2)
                        let sum = b + c
                        let center = a - sum * 0.5
                        let turn = timesMinusI((b - c) * roots[size / 3].y)
                        output[at] = a + sum
                        output[at + width] = center - turn
                        output[at + 2 * width] = center + turn
                    case 4:
                        let b = term(1), c = term(2), d = term(3)
                        let even = a + c, odd = b + d, turn = timesMinusI(b - d)
                        output[at] = even + odd
                        output[at + width] = (a - c) + turn
                        output[at + 2 * width] = even - odd
                        output[at + 3 * width] = (a - c) - turn
                    default:
                        let b = term(1), c = term(2), d = term(3), e = term(4)
                        let u = b + e, v = c + d, s = b - e, t = c - d
                        let p = roots[size / 5], q = roots[2 * size / 5]
                        let center1 = a + (u * p.x + v * q.x)
                        let center2 = a + (u * q.x + v * p.x)
                        let turn1 = timesMinusI(s * p.y + t * q.y)
                        let turn2 = timesMinusI(t * p.y - s * q.y)
                        output[at] = a + (u + v)
                        output[at + width] = center1 - turn1
                        output[at + 2 * width] = center2 + turn2
                        output[at + 3 * width] = center2 - turn2
                        output[at + 4 * width] = center1 + turn1
                    }
                }
            }
            width = span
        }
        if inverse { for i in output.indices { output[i].y = -output[i].y } }
        return output
    }
}

struct CELTMDCT {
    let size: Int
    let fft: CELTFFT
    private let rotations: [ComplexPair]

    init(size: Int, standard: Bool = false) throws {
        guard size.isMultiple(of: 4) else { throw OpusError.badArgument }
        self.size = size
        if standard {
            guard let level = [240,480,960,1920].firstIndex(of: size) else { throw OpusError.badArgument }
            let scale: [Float] = [0.016666667,0.008333333,0.004166667,0.002083333]
            let step = 1920/size
            let roots = stride(from: 0,to: 480,by: step).map { TonalityTables.roots[$0] }
            fft = try CELTFFT(size: size/4,standardRoots: roots,forwardScale: scale[level])
            let offset = 1920-size, table = CELTModeTables.mdctRotations
            rotations = (0..<size/4).map { ComplexPair(table[offset+$0],table[offset+size/4+$0]) }
            return
        }
        fft = try CELTFFT(size: size / 4)
        // clt_mdct_init promotes its single-precision PI constant to double.
        let twoPi = Double(2 * Float(3.141592653))
        func rotation(_ index: Int) -> Float {
            let phase = twoPi * (Double(index) + 0.125) / Double(size)
            return Float(cos(phase))
        }
        rotations = (0..<size / 4).map { ComplexPair(rotation($0),rotation(size / 4 + $0)) }
    }

    func forward(_ input: [Float], window: [Float]) -> [Float] {
        let half = size / 2, quarter = size / 4, overlap = window.count
        precondition(overlap <= half && overlap.isMultiple(of: 2) && input.count >= half + overlap)
        let foldedEdge = (overlap + 3) / 4
        var folded: [ComplexPair] = []
        for i in 0..<quarter {
            let left = overlap / 2 + 2 * i, right = half - 1 + overlap / 2 - 2 * i
            let pair: ComplexPair
            if i < foldedEdge {
                let w = overlap / 2 + 2 * i, v = overlap / 2 - 1 - 2 * i
                pair = ComplexPair(window[v] * input[left + half] + window[w] * input[right],
                                   window[w] * input[left] - window[v] * input[right - half])
            } else if i >= quarter - foldedEdge {
                let w = 2 * (i - quarter + foldedEdge), v = overlap - 1 - w
                pair = ComplexPair(window[v] * input[right] - window[w] * input[left - half],
                                   window[v] * input[left] + window[w] * input[right + half])
            } else { pair = ComplexPair(input[right], input[left]) }
            folded.append(product(pair, rotations[i]))
        }
        let spectrum = fft.transform(folded)
        var output = [Float](repeating: 0, count: half)
        for (i, z) in spectrum.enumerated() {
            let r = rotations[i]
            output[2 * i] = z.y * r.y - z.x * r.x
            output[half - 1 - 2 * i] = z.x * r.y + z.y * r.x
        }
        return output
    }

    /// Writes the overlap-add result and the overlap/2 samples carried into the next block.
    func backward(_ input: [Float], window: [Float], previous: [Float]) -> [Float] {
        let half = size / 2, overlap = window.count
        precondition(input.count == half && previous.count == overlap / 2 && overlap <= half)
        let rotated = rotations.enumerated().map { i, r in
            let a = input[2 * i], b = input[half - 1 - 2 * i]
            return ComplexPair(a * r.x - b * r.y, b * r.x + a * r.y)
        }
        let spectrum = fft.transform(rotated, scaled: false)
        var output = previous + [Float](repeating: 0, count: half)
        for (i, z) in spectrum.enumerated() {
            let r = rotations[i]
            output[overlap / 2 + 2 * i] = z.y * r.x + z.x * r.y
            output[overlap / 2 + half - 1 - 2 * i] = z.y * r.y - z.x * r.x
        }
        for i in 0..<overlap / 2 {
            let j = overlap - i - 1
            let a = output[j], b = output[i]
            output[i] = window[j] * b - window[i] * a
            output[j] = window[i] * b + window[j] * a
        }
        return output
    }
}
