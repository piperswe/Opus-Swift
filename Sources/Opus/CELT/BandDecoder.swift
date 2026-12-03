// Derived from the PVQ band decoding in celt/bands.c and celt/vq.c. See LICENSE.
import Foundation

struct DecodedBand {
    var samples: [Float]
    var mask: Int
}

// Stereo angle trials use these coded symbols to synthesize exactly the same
// band as a receiver without finalizing or reparsing the packet.
struct BandSymbols {
    var angles: [(angle: Int, inverted: Bool, cost: Int)] = []
    var signs: [UInt32] = []
    var ranks: [UInt32] = []
    var angleIndex = 0, signIndex = 0, rankIndex = 0
}

struct BandDecoder {
    var coder: RangeDecoder
    var seed: UInt32
    var remaining: Int
    let spread: CELTSpread
    let intensity: Int
    let disableInversion: Bool
    var geometry = CELTGeometry.standard
    var band = 0
    var resolution = 0
    var recorded: BandSymbols?

    private struct Split {
        var angle: Int
        var mid: Float
        var side: Float
        var delta: Int
        var inverted: Bool
    }

    private mutating func theta(n: Int, budget: inout Int, blocks: Int, originalBlocks: Int,
                                lm: Int, stereo: Bool, fill: inout Int) -> Split {
        var angle = 0, inverted = false
        let cost: Int
        if recorded != nil {
            (angle,inverted,cost) = recorded!.angles[recorded!.angleIndex]
            recorded!.angleIndex += 1
        } else {
            let cap = geometry.logWidths[band] + lm * 8
            let offset = (cap >> 1) - (stereo && n == 2 ? 16 : 4)
            let dof = 2 * n - 1 - (stereo && n == 2 ? 1 : 0)
            let qb = min(64, budget - cap - 32, (budget + dof * offset) / dof)
            let powers = [16384,17866,19483,21247,23170,25267,27554,30048]
            let qn = qb < 4 || (stereo && band >= intensity) ? 1 :
                ((powers[qb & 7] >> (14 - (qb >> 3))) + 1) & ~1
            let before = coder.tellFractional
            if qn > 1 {
                if stereo && n > 2 {
                    let half = qn / 2, boundary = (half + 1) * 3
                    let total = UInt32(boundary + half)
                    let freq = Int(coder.decode(total: total))
                    angle = freq < boundary ? freq / 3 : half + 1 + freq - boundary
                    let low = angle <= half ? 3 * angle : angle - 1 - half + boundary
                    coder.update(UInt32(low), UInt32(low + (angle <= half ? 3 : 1)), total: total)
                } else if originalBlocks > 1 || stereo {
                    angle = Int(coder.decodeUInt(total: UInt32(qn + 1)))
                } else {
                    let half = qn / 2, total = (half + 1) * (half + 1)
                    let freq = Int(coder.decode(total: UInt32(total)))
                    let low: Int, width: Int
                    if freq < half * (half + 1) / 2 {
                        angle = (Int(sqrt(Double(8 * freq + 1))) - 1) / 2
                        width = angle + 1; low = angle * width / 2
                    } else {
                        angle = (2 * (qn + 1) - Int(sqrt(Double(8 * (total - freq - 1) + 1)))) / 2
                        width = qn + 1 - angle; low = total - width * (width + 1) / 2
                    }
                    coder.update(UInt32(low), UInt32(low + width), total: UInt32(total))
                }
                angle = angle * 16384 / qn
            } else if stereo && budget > 16 && remaining > 16 {
                inverted = coder.decodeBit(logProbability: 2) && !disableInversion
            }
            cost = coder.tellFractional - before
        }
        budget -= cost
        remaining -= cost
        var mid = 32767, side = 0, delta = -16384
        if angle == 0 { fill &= (1 << blocks) - 1 }
        else if angle == 16384 {
            mid = 0; side = 32767; delta = 16384
            fill &= ((1 << blocks) - 1) << blocks
        } else {
            mid = CELTMath.cosineQ15(angle)
            side = CELTMath.cosineQ15(16384 - angle)
            delta = (16384 + ((n - 1) << 7) * CELTMath.log2Tangent(sine: side, cosine: mid)) >> 15
        }
        return Split(angle: angle, mid: Float(mid)/32768, side: Float(side)/32768,
                     delta: delta, inverted: inverted)
    }

    private mutating func partition(n: Int, bits: Int, blocks: Int, low: [Float]?,
                                    lm: Int, gain: Float, fill: Int) -> DecodedBand {
        let base = geometry.cacheIndex[(lm + 1) * geometry.bands + band]
        let cache = geometry.cacheBits
        let maximum = cache[base]
        if lm != -1 && bits > cache[base + maximum] + 12 && n > 2 {
            let half = n / 2, sub = (blocks + 1) / 2
            var fill = blocks == 1 ? (fill & 1) | (fill << 1) : fill
            var budget = bits
            let split = theta(n: half, budget: &budget, blocks: sub, originalBlocks: blocks,
                              lm: lm-1, stereo: false, fill: &fill)
            var delta = split.delta
            if blocks > 1 && split.angle & 16383 != 0 {
                if split.angle > 8192 { delta -= delta >> (5 - lm) }
                else { delta = min(0, delta + ((half * 8) >> (6 - lm))) }
            }
            var a = max(0, min(budget, (budget - delta)/2)), b = budget - a
            let before = remaining
            let left: DecodedBand, right: DecodedBand
            let lowA = low.map { Array($0.prefix(half)) }, lowB = low.map { Array($0.suffix(half)) }
            #if FixedPoint
            let midGain = CELTFixedMath.multiplyGain(gain,split.mid), sideGain = CELTFixedMath.multiplyGain(gain,split.side)
            #else
            let midGain = gain*split.mid, sideGain = gain*split.side
            #endif
            if a >= b {
                left = partition(n: half, bits: a, blocks: sub, low: lowA, lm: lm-1, gain: midGain, fill: fill)
                if split.angle != 0 { b += max(0, a - before + remaining - 24) }
                right = partition(n: half, bits: b, blocks: sub, low: lowB, lm: lm-1, gain: sideGain, fill: fill >> sub)
            } else {
                right = partition(n: half, bits: b, blocks: sub, low: lowB, lm: lm-1, gain: sideGain, fill: fill >> sub)
                if split.angle != 16384 { a += max(0, b - before + remaining - 24) }
                left = partition(n: half, bits: a, blocks: sub, low: lowA, lm: lm-1, gain: midGain, fill: fill)
            }
            return DecodedBand(samples: left.samples + right.samples, mask: left.mask | (right.mask << (blocks/2)))
        }
        var lo = 0, hi = maximum
        for _ in 0..<6 {
            let mid = (lo + hi + 1) / 2
            if cache[base + mid] >= bits-1 { hi = mid } else { lo = mid }
        }
        func cost(_ q: Int) -> Int { q == 0 ? 0 : cache[base + q] + 1 }
        var q = bits - cost(lo) <= cost(hi) - bits ? lo : hi
        while q > 0 && cost(q) > remaining { q -= 1 }
        remaining -= cost(q)
        var samples = [Float](repeating: 0, count: n)
        var mask = 0
        if q > 0 {
            let pulses = q < 8 ? q : (8 + (q & 7)) << ((q >> 3) - 1)
            let book = PulseCodebook(dimensions: n, pulses: pulses)
            let rank: UInt32
            if recorded != nil {
                rank = recorded!.ranks[recorded!.rankIndex]
                recorded!.rankIndex += 1
            } else { rank = coder.decodeUInt(total: book.count) }
            let vector = book.vector(at: rank)
            #if FixedPoint
            samples = CELTFixedMath.normalize(vector, gain: gain)
            #else
            let scale = (1 / Float(vector.reduce(0) { $0 + $1 * $1 }).squareRoot()) * gain
            for i in vector.indices { samples[i] = Float(vector[i]) * scale }
            #endif
            for i in vector.indices {
                if vector[i] != 0 { mask |= 1 << (i / (n / blocks)) }
            }
            rotatePulseVector(&samples, inverse: true, blocks: blocks, pulses: pulses, spread: spread)
        } else if fill & ((1 << blocks) - 1) != 0 {
            mask = low == nil ? (1 << blocks) - 1 : fill & ((1 << blocks) - 1)
            for i in 0..<n {
                seed = seed &* 1664525 &+ 1013904223
                if let low { samples[i] = low[i] + (seed & 0x8000 != 0 ? 1.0/256 : -1.0/256) }
                else { samples[i] = Float(Int32(bitPattern: seed) >> 20) }
            }
            #if FixedPoint
            let units: Float = low == nil ? 1 : 1024
            samples = CELTFixedMath.normalize(samples.map { Int(($0*units).rounded()) },gain: gain,epsilon: 1)
            #else
            let scale = (1 / (1e-15 + samples.reduce(0) { $0 + $1 * $1 }).squareRoot()) * gain
            for i in samples.indices { samples[i] *= scale }
            #endif
        }
        return DecodedBand(samples: samples, mask: mask)
    }

    private mutating func signBit() -> UInt32 {
        if recorded != nil {
            defer { recorded!.signIndex += 1 }
            return recorded!.signs[recorded!.signIndex]
        }
        return coder.decodeBits(count: 1)
    }

    private mutating func sign() -> Float {
        guard remaining >= 8 else { return 1 }
        remaining -= 8
        return signBit() == 0 ? 1 : -1
    }

    private func haar(_ samples: inout [Float], stride: Int, units: Float = 16384) {
        for base in Swift.stride(from: 0, to: samples.count, by: 2 * stride) {
            for lane in 0..<stride {
                #if FixedPoint
                let a = Int((samples[base+lane]*units).rounded()), b = Int((samples[base+stride+lane]*units).rounded())
                samples[base+lane] = Float(CELTFixedMath.p15(23170,a+b))/units
                samples[base+stride+lane] = Float(CELTFixedMath.p15(23170,a-b))/units
                #else
                let a = samples[base+lane] * 0.70710678, b = samples[base+stride+lane] * 0.70710678
                samples[base+lane] = a + b; samples[base+stride+lane] = a - b
                #endif
            }
        }
    }

    private func reorder(_ samples: [Float], groups: Int, hadamard: Bool, inverse: Bool) -> [Float] {
        let order = [1,0,3,0,2,1,7,0,4,3,6,1,5,2,15,0,8,7,12,3,11,4,14,1,9,6,13,2,10,5]
        let width = samples.count / groups
        var output = samples
        for i in 0..<groups {
            let group = hadamard ? order[groups-2+i] : i
            for j in 0..<width {
                let a = j * groups + i, b = group * width + j
                if inverse { output[a] = samples[b] } else { output[b] = samples[a] }
            }
        }
        return output
    }

    mutating func mono(n: Int, bits: Int, blocks: Int, low: [Float]?, lm: Int,
                       gain: Float = 1, fill: Int) -> DecodedBand {
        if n == 1 { return DecodedBand(samples: [sign()], mask: 1) }
        let combine = max(0, resolution)
        var mask = fill, fold = low
        let interleave = [0,1,1,1,2,3,3,3,2,3,3,3,2,3,3,3]
        for k in 0..<combine {
            if fold != nil { haar(&fold!, stride: 1 << k, units: 1024) }
            mask = interleave[mask & 15] | (interleave[(mask >> 4) & 15] << 2)
        }
        var b = blocks >> combine
        var divisions = 0
        while (n / b).isMultiple(of: 2) && divisions < -resolution {
            if fold != nil { haar(&fold!, stride: b, units: 1024) }
            mask |= mask << b; b *= 2; divisions += 1
        }
        if b > 1, let input = fold { fold = reorder(input, groups: b << combine, hadamard: blocks == 1, inverse: false) }
        var decoded = partition(n: n, bits: bits, blocks: b, low: fold, lm: lm, gain: gain, fill: mask)
        if b > 1 { decoded.samples = reorder(decoded.samples, groups: b << combine, hadamard: blocks == 1, inverse: true) }
        for _ in 0..<divisions {
            b /= 2; decoded.mask |= decoded.mask >> b
            haar(&decoded.samples, stride: b)
        }
        let deinterleave = [0,3,12,15,48,51,60,63,192,195,204,207,240,243,252,255]
        for k in 0..<combine {
            decoded.mask = deinterleave[decoded.mask & 15]
            haar(&decoded.samples, stride: 1 << k)
        }
        decoded.mask &= (1 << blocks) - 1
        return decoded
    }

    mutating func stereo(n: Int, bits: Int, blocks: Int, low: [Float]?, lm: Int,
                         fill: Int) -> (DecodedBand, DecodedBand, [Float]) {
        if n == 1 {
            let left = DecodedBand(samples: [sign()], mask: 1)
            return (left, DecodedBand(samples: [sign()], mask: 1), left.samples)
        }
        var budget = bits, mask = fill
        let split = theta(n: n, budget: &budget, blocks: blocks, originalBlocks: blocks, lm: lm, stereo: true, fill: &mask)
        var left: DecodedBand, right: DecodedBand
        let fold: [Float]
        if n == 2 {
            let hasSide = split.angle != 0 && split.angle != 16384
            let orientation: Float = hasSide && signBit() != 0 ? -1 : 1
            if hasSide { budget -= 8; remaining -= 8 }
            let main = mono(n: n, bits: budget, blocks: blocks, low: low, lm: lm, fill: fill)
            fold = main.samples
            let orthogonal = [-orientation * main.samples[1], orientation * main.samples[0]]
            left = main; right = main
            for i in 0..<2 {
                let mid = split.angle > 8192 ? orthogonal[i] : main.samples[i]
                let side = split.angle > 8192 ? main.samples[i] : orthogonal[i]
                #if FixedPoint
                let a = Float(CELTFixedMath.q15(Int(split.mid*32768),Int(mid*16384)))/16384
                let b = Float(CELTFixedMath.q15(Int(split.side*32768),Int(side*16384)))/16384
                #else
                let a = mid*split.mid, b = side*split.side
                #endif
                left.samples[i] = a - b; right.samples[i] = a + b
            }
        } else {
            var a = max(0, min(budget, (budget - split.delta)/2)), b = budget - a
            let before = remaining
            if a >= b {
                left = mono(n: n, bits: a, blocks: blocks, low: low, lm: lm, fill: mask)
                if split.angle != 0 { b += max(0, a - before + remaining - 24) }
                right = mono(n: n, bits: b, blocks: blocks, low: nil, lm: lm, gain: split.side, fill: mask >> blocks)
            } else {
                right = mono(n: n, bits: b, blocks: blocks, low: nil, lm: lm, gain: split.side, fill: mask >> blocks)
                if split.angle != 16384 { a += max(0, b - before + remaining - 24) }
                left = mono(n: n, bits: a, blocks: blocks, low: low, lm: lm, fill: mask)
            }
            fold = left.samples
            left.mask |= right.mask; right.mask = left.mask
            #if FixedPoint
            CELTFixedMath.mergeStereo(&left.samples,&right.samples,mid: split.mid)
            #else
            let cross = zip(left.samples, right.samples).reduce(Float.zero) { $0 + $1.0 * $1.1 } * split.mid
            let power = split.mid * split.mid + right.samples.reduce(0) { $0 + $1 * $1 }
            let l = power - 2 * cross, r = power + 2 * cross
            if min(l,r) < 6e-4 { right.samples = left.samples }
            else {
                let lg = 1 / l.squareRoot(), rg = 1 / r.squareRoot()
                for i in 0..<n {
                    let mid = left.samples[i] * split.mid, side = right.samples[i]
                    left.samples[i] = lg * (mid - side); right.samples[i] = rg * (mid + side)
                }
            }
            #endif
        }
        if split.inverted { for i in right.samples.indices { right.samples[i] = -right.samples[i] } }
        return (left, right, fold)
    }
}
