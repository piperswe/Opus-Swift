#if FixedPoint
import Foundation

// Q15 trigonometry, Q10 logarithms and Q14 fractional gains from celt/mathops.
enum CELTFixedMath {
    static func q15(_ a: Int, _ b: Int) -> Int { Int((Int64(a)*Int64(b)) >> 15) }
    static func p15(_ a: Int, _ b: Int) -> Int { Int((16384+Int64(a)*Int64(b)) >> 15) }
    static func cosine(_ phase: Int) -> Int {
        var x = phase & 131071
        if x > 65536 { x = 131072-x }
        if x & 32767 == 0 { return x == 0 ? 32767 : (x == 65536 ? -32767 : 0) }
        let v = min(x,65536-x), square = p15(v,v)
        let polynomial = -7651+p15(square,8277+p15(-626,square))
        let result = 1+min(32766,32767-square+p15(square,polynomial))
        return x < 32768 ? result : -result
    }

    static func integerLog(_ value: Int) -> Int { Int.bitWidth-1-value.leadingZeroBitCount }

    static func reciprocal(_ x: Int) -> Int {
        let i = integerLog(x), n = (x >> (i-15))-32768
        var r = 30840+q15(-15420,n)
        r -= q15(r,q15(r,n)+r-32768)
        r -= 1+q15(r,q15(r,n)+r-32768)
        return r >> (i-16)
    }

    static func reciprocalRoot(_ x: Int) -> Int {
        let n = x-32768
        let r = 23557+q15(n,-13490+q15(n,6713))
        let r2 = q15(r,r), y = 2*(q15(r2,n)+r2-16384)
        return r+q15(r,q15(y,q15(y,12288)-16384))
    }

    static func squareRoot(_ x: Int) -> Int {
        if x <= 0 { return 0 }
        if x >= 1073741824 { return 32767 }
        let k = (integerLog(x) >> 1)-7, n = (x >> (2*k))-32768
        return (23175+q15(n,11561+q15(n,-3011+q15(n,1699+q15(n,-664))))) >> (7-k)
    }

    // Band energies are Q12. Scale the largest bin to leave room for the sum
    // of squares before taking the integer square root (celt/bands.c).
    static func bandAmplitude(_ bins: ArraySlice<Int>, logWidth: Int, lm: Int) -> Int {
        let peak = bins.reduce(0) { max($0,abs($1)) }
        guard peak > 0 else { return 1 }
        let shift = integerLog(peak)-14+(((logWidth >> 3)+lm+1) >> 1)
        let power = bins.reduce(0) { sum, bin in
            let x = Int(Int16(truncatingIfNeeded: bin >> shift))
            return sum+x*x
        }
        return 1+(squareRoot(power) << shift)
    }

    static func normalizedBand(_ bins: ArraySlice<Int>, amplitude: Int) -> [Float] {
        let shift = integerLog(amplitude)-13
        let gain = Int(Int16(truncatingIfNeeded: reciprocal((amplitude >> shift) << 3)))
        return bins.map {
            let x = Int(Int16(truncatingIfNeeded: $0 >> (shift-1)))
            return Float(q15(x,gain))/16384
        }
    }

    static func bandLogAmplitude(_ amplitude: Int, band: Int) -> Float {
        Float(log2(amplitude))/1024 + 2 - CELTFrameDecoder.means[band]
    }

    static func normalize(_ input: [Int], gain: Float, epsilon: Int = 0) -> [Float] {
        let energy = input.reduce(epsilon) { $0+$1*$1 }
        guard energy > 0 else { return Array(repeating: 0, count: input.count) }
        let k = integerLog(energy) >> 1
        let root = reciprocalRoot(energy >> (2*(k-7)))
        let amplitude = p15(min(32767,Int((gain*32768).rounded())),root)
        return input.map { Float((amplitude*$0+(1 << k)) >> (k+1))/16384 }
    }

    static func multiplyGain(_ a: Float, _ b: Float) -> Float {
        Float(p15(min(32767,Int((a*32768).rounded())),min(32767,Int((b*32768).rounded()))))/32768
    }

    static func mergeStereo(_ left: inout [Float], _ right: inout [Float], mid: Float) {
        let m = Int((mid*32768).rounded())
        let a = left.map { Int(($0*16384).rounded()) }, b = right.map { Int(($0*16384).rounded()) }
        let cross = q15(zip(a,b).reduce(0) { $0+$1.0*$1.1 },m)
        let power = (m >> 1)*(m >> 1)+b.reduce(0) { $0+$1*$1 }
        let e = [power-2*cross,power+2*cross]
        guard e.min()! >= 161061 else { right = left; return }
        let k = e.map { integerLog($0) >> 1 }
        let g = (0..<2).map { reciprocalRoot(e[$0] >> (2*(k[$0]-7))) }
        for i in a.indices {
            let x = p15(m,a[i])
            let kl = max(7,k[0]), kr = max(7,k[1])
            left[i] = Float((g[0]*(x-b[i])+(1 << kl)) >> (kl+1))/16384
            right[i] = Float((g[1]*(x+b[i])+(1 << kr)) >> (kr+1))/16384
        }
    }

    static func log2(_ x: Int) -> Int {
        guard x > 0 else { return -32767 }
        let i = Int.bitWidth-1-x.leadingZeroBitCount
        let n = (x >> (i-15))-49152
        let fraction = -6793+q15(n,15746+q15(n,-5217+q15(n,2545+q15(n,-1401))))
        return (i-13)*1024+(fraction >> 4)
    }

    static func expFraction(_ x: Int) -> Int {
        let frac = x << 4
        return 16383+q15(frac,22804+q15(frac,14819+q15(10204,frac)))
    }

    static func exp2(_ x: Int) -> Int {
        let integer = x >> 10
        if integer > 14 { return 0x7f000000 }
        if integer < -15 { return 0 }
        return expFraction(x&1023) << (integer+2)
    }

    // Q14 noise amplitude for one collapsed time block (bands.c, anti_collapse).
    static func antiCollapseAmplitude(width: Int, depth: Int, energyDifference: Int, lm: Int) -> Float {
        let threshold = min(32767,exp2(-depth*128) >> 1) >> 1
        var amplitude = energyDifference < 16384 ? 2*min(16383,exp2(-energyDifference) >> 1) : 0
        if lm == 3 { amplitude = (23170*min(23169,amplitude)) >> 14 }
        let shift = integerLog(width) >> 1
        let root = reciprocalRoot(width << (2*(7-shift)))
        return Float(q15(root,min(threshold,amplitude) >> 1) >> shift)/16384
    }

    static func gain(_ normalized: Float, logEnergy: Float) -> Float {
        let q = Int(Int16(clamping: Int((normalized*16384).rounded())))
        let lg = Int(Int16(clamping: Int((logEnergy*1024).rounded()))), shift = 16-(lg >> 10)
        if shift > 31 { return 0 }
        let g = shift <= -2 ? 16384 : expFraction(lg&1023)
        return Float((q*g) >> max(-2,shift))/4096
    }
}

private func wrap(_ x: Int) -> Int { Int(Int32(truncatingIfNeeded: x)) }
private typealias F = CELTFixedMath

struct FixedComplex: Equatable {
    var x: Int, y: Int
    init(_ x: Int,_ y: Int) { self.x = x; self.y = y }
    static let zero = FixedComplex(0,0)
    static func +(_ a: Self,_ b: Self) -> Self { .init(wrap(a.x+b.x),wrap(a.y+b.y)) }
    static func -(_ a: Self,_ b: Self) -> Self { .init(wrap(a.x-b.x),wrap(a.y-b.y)) }
    static func *(_ a: Self,_ b: Int) -> Self { .init(F.q15(a.x,b),F.q15(a.y,b)) }
    func rotated(_ b: Self) -> Self {
        Self(wrap(F.q15(x,b.x)-F.q15(y,b.y)),wrap(F.q15(x,b.y)+F.q15(y,b.x)))
    }
}

private func timesMinusI(_ z: FixedComplex) -> FixedComplex { FixedComplex(z.y,-z.x) }

struct FixedFFT {
    let size: Int, scale: Int, shift: Int
    private let factors: [Int], permutation: [Int], roots: [FixedComplex]
    init(size: Int) throws {
        let shape = try CELTFFT(size: size)
        self.size = size; factors = shape.factors; permutation = shape.permutation
        let log = Int.bitWidth-1-size.leadingZeroBitCount
        shift = log-1
        scale = size == 1 << log ? 32767 : ((1073741824+size/2)/size) >> (15-log)
        roots = (0..<size).map { i in
            let phase = (-i*131072)/size
            return FixedComplex(F.cosine(phase),F.cosine(phase-32768))
        }
    }

    func transform(_ input: [FixedComplex], inverse: Bool = false, scaled: Bool = true,
                   rounded: Bool = false) -> [FixedComplex] {
        var output = [FixedComplex](repeating: .zero,count: size)
        for (i,z) in input.enumerated() {
            func adjust(_ value: Int) -> Int {
                let q = Int((Int64(value)*Int64(scale)) >> 16)
                return (q+(rounded && shift>0 ? 1 << (shift-1) : 0)) >> shift
            }
            if scaled && !inverse { output[permutation[i]] = FixedComplex(adjust(z.x),adjust(z.y)) }
            else { output[permutation[i]] = FixedComplex(z.x,inverse ? -z.y : z.y) }
        }
        var width = 1
        for radix in factors.reversed() {
            let span = width * radix
            let step = size / span
            for base in stride(from: 0, to: size, by: span) {
                for k in 0..<width {
                    let at = base + k
                    let a = output[at]
                    func term(_ lane: Int) -> FixedComplex {
                        let z = output[at + lane * width]
                        return (radix == 4 && width == 1) || radix == 2 ? z : z.rotated(roots[lane*k*step])
                    }
                    switch radix {
                    case 2:
                        let b: FixedComplex
                        if width == 4 && k > 0 {
                            let z = output[at + width]
                            let halfRoot = 23170
                            switch k {
                            case 1: b = FixedComplex(z.x + z.y, z.y - z.x) * halfRoot
                            case 2: b = timesMinusI(z)
                            default: b = FixedComplex(z.y - z.x, -(z.x + z.y)) * halfRoot
                            }
                        } else { b = term(1) }
                        output[at] = a + b
                        output[at + width] = a - b
                    case 3:
                        let b = term(1), c = term(2)
                        let sum = b + c
                        let center = a - FixedComplex(sum.x >> 1,sum.y >> 1)
                        let turn = timesMinusI((b - c) * (-28378))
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
                        let p = FixedComplex(10126,-31164), q = FixedComplex(-26510,-19261)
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

struct FixedMDCT {
    let size: Int
    private let fft: FixedFFT, rotations: [FixedComplex]
    init(size: Int, standard: Bool = true) throws {
        self.size = size
        fft = try FixedFFT(size: size/4)
        let half = size/2
        let trig: [Int]
        if standard, [240, 480, 960, 1920].contains(size) {
            let offset = 1920-size
            trig = Array(FixedModeTables.rotations[offset..<offset+half])
        } else {
            trig = (0..<half).map { F.cosine(($0*131072+half+16384)/size) }
        }
        rotations = (0..<size/4).map { FixedComplex(trig[$0],trig[size/4+$0]) }
    }
    func forward(_ input: [Int], window: [Int]) -> [Int] {
        let half = size / 2, quarter = size / 4, overlap = window.count
        precondition(overlap <= half && overlap.isMultiple(of: 2) && input.count >= half + overlap)
        let foldedEdge = (overlap + 3) / 4
        var folded: [FixedComplex] = []
        for i in 0..<quarter {
            let left = overlap / 2 + 2 * i, right = half - 1 + overlap / 2 - 2 * i
            let pair: FixedComplex
            if i < foldedEdge {
                let w = overlap / 2 + 2 * i, v = overlap / 2 - 1 - 2 * i
                pair = FixedComplex(F.q15(window[v],input[left + half]) + F.q15(window[w],input[right]),
                                   F.q15(window[w],input[left]) - F.q15(window[v],input[right - half]))
            } else if i >= quarter - foldedEdge {
                let w = 2 * (i - quarter + foldedEdge), v = overlap - 1 - w
                pair = FixedComplex(F.q15(window[v],input[right]) - F.q15(window[w],input[left - half]),
                                   F.q15(window[v],input[left]) + F.q15(window[w],input[right + half]))
            } else { pair = FixedComplex(input[right], input[left]) }
            folded.append(pair.rotated(rotations[i]))
        }
        let spectrum = fft.transform(folded,rounded: true)
        var output = [Int](repeating: 0, count: half)
        for (i, z) in spectrum.enumerated() {
            let r = rotations[i]
            output[2 * i] = F.q15(z.y,r.y) - F.q15(z.x,r.x)
            output[half - 1 - 2 * i] = F.q15(z.x,r.y) + F.q15(z.y,r.x)
        }
        return output
    }

    func backward(_ input: [Int], window: [Int], previous: [Int]) -> [Int] {
        let half = size / 2, overlap = window.count
        precondition(input.count == half && previous.count == overlap / 2 && overlap <= half)
        let rotated = rotations.enumerated().map { i, r in
            let a = input[2 * i], b = input[half - 1 - 2 * i]
            return FixedComplex(F.q15(a,r.x) - F.q15(b,r.y), F.q15(b,r.x) + F.q15(a,r.y))
        }
        let spectrum = fft.transform(rotated, scaled: false)
        var output = previous + [Int](repeating: 0, count: half)
        for (i, z) in spectrum.enumerated() {
            let r = rotations[i]
            output[overlap / 2 + 2 * i] = F.q15(z.y,r.x) + F.q15(z.x,r.y)
            output[overlap / 2 + half - 1 - 2 * i] = F.q15(z.y,r.y) - F.q15(z.x,r.x)
        }
        for i in 0..<overlap / 2 {
            let j = overlap - i - 1
            let a = output[j], b = output[i]
            output[i] = F.q15(window[j],b) - F.q15(window[i],a)
            output[j] = F.q15(window[i],b) + F.q15(window[j],a)
        }
        return output
    }
}
#endif
