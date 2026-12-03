// CELT pulse search, partitioning and angle coding from celt/vq.c and celt/bands.c.
import Foundation

#if FixedPoint
typealias CELTBandAmplitude = Int   // Q12
#else
typealias CELTBandAmplitude = Float
#endif

struct BandEncoder {
    var coder: RangeEncoder
    var disableInversion = false
    var spread = CELTSpread.normal
    var remaining = 0
    var geometry = CELTGeometry.standard
    var band = 0
    var avoidSplitNoise = false
    var stereoSearch = false
    private var rounding = 0
    var resolution = 0
    var seed: UInt32 = 0
    private var symbols: BandSymbols?

    init(coder: RangeEncoder) { self.coder = coder }

    private var blockCount = 1

    private mutating func prepare(_ input: [Float], blocks: Int, resolution: Int) -> [Float] {
        blockCount = blocks
        guard input.count > 1 else { return input }
        var data = input
        let combine = max(0,resolution)
        for k in 0..<combine { CELTSpectralAnalysis.haar(&data,step: 1 << k) }
        blockCount >>= combine
        var divisions = 0
        while (data.count/blockCount).isMultiple(of: 2) && divisions < -resolution {
            CELTSpectralAnalysis.haar(&data,step: blockCount); blockCount *= 2; divisions += 1
        }
        guard blockCount > 1 else { return data }
        let groups = blockCount << combine, width = data.count/groups
        let order = [1,0,3,0,2,1,7,0,4,3,6,1,5,2,15,0,8,7,12,3,11,4,14,1,9,6,13,2,10,5]
        var result = data
        for i in 0..<groups {
            let group = blocks == 1 ? order[groups-2+i] : i
            for j in 0..<width { result[group*width+j] = data[j*groups+i] }
        }
        return result
    }

    mutating func monoBand(_ input: [Float], bits: Int, lm: Int, blocks: Int) {
        let data = prepare(input,blocks: blocks,resolution: resolution)
        mono(data,bits: bits,lm: lm,blocks: blockCount)
    }

    private func search(_ input: [Float], pulses: Int) -> [Int] {
        #if FixedPoint
        return CELTFixedMath.pulseSearch(input,pulses: pulses)
        #else
        var x = input.map(abs), magnitudes = [Int](repeating: 0,count: x.count)
        var left = pulses, xy: Float = 0, yy: Float = 0
        if pulses > x.count/2 {
            var sum = x.reduce(0,+)
            if !(sum > 1e-15 && sum < 64) { x = .init(repeating: 0,count: x.count); x[0] = 1; sum = 1 }
            let ratio = (Float(pulses)+0.8)*(1/sum)
            for i in x.indices {
                magnitudes[i] = Int(x[i]*ratio)
                left -= magnitudes[i]
                xy += x[i]*Float(magnitudes[i]); yy += Float(magnitudes[i]*magnitudes[i])
            }
        }
        for _ in 0..<left {
            yy += 1
            var best = 0, numerator: Float = -1, denominator: Float = 0
            for j in x.indices {
                let dot = xy+x[j], norm = yy+Float(2*magnitudes[j])
                if denominator*(dot*dot) > numerator*norm {
                    numerator = dot*dot; denominator = norm; best = j
                }
            }
            xy += x[best]; yy += Float(2*magnitudes[best]); magnitudes[best] += 1
        }
        return zip(input,magnitudes).map { $0 < 0 ? -$1 : $1 }
        #endif
    }

    private func angleLevels(count n: Int, budget: Int, lm: Int, stereo: Bool) -> Int {
        let cap = geometry.logWidths[band]+lm*8
        let offset = (cap >> 1) - (stereo && n == 2 ? 16 : 4)
        let dof = 2*n-1-(stereo && n == 2 ? 1 : 0)
        let bits = min(64,budget-cap-32,(budget+dof*offset)/dof)
        let table = [16384,17866,19483,21247,23170,25267,27554,30048]
        return bits < 4 ? 1 : ((table[bits & 7] >> (14-(bits >> 3)))+1) & ~1
    }

    private func measureAngle(_ mid: [Float], _ side: [Float]) -> Int {
        #if FixedPoint
        return CELTFixedMath.partitionAngle(mid,side,stereo: false)
        #else
        let x = mid.reduce(Float(1e-15)) { $0+$1*$1 }.squareRoot()
        let y = side.reduce(Float(1e-15)) { $0+$1*$1 }.squareRoot()
        return Int(floor(0.5+16384*0.63662*CELTMath.fastAtan2(y,x)))
        #endif
    }

    private mutating func angle(_ left: [Float], _ right: [Float], budget: inout Int, lm: Int,
                                stereo: Bool, blocks: Int, stereoAngle: Int?) -> (angle: Int,delta: Int) {
        let n = left.count, levels = angleLevels(count: n,budget: budget,lm: lm,stereo: stereo)
        let start = coder.tellFractional
        var q = 0
        if levels > 1 {
            let raw = stereoAngle ?? measureAngle(left,right)
            if stereo && rounding != 0 {
                let bias = raw > 8192 ? 32767/levels : -32767/levels
                let lower = max(0,min(levels-1,(raw*levels+bias) >> 14))
                q = lower+(rounding > 0 ? 1 : 0)
            } else {
                q = min(levels,max(0,(raw*levels+8192) >> 14))
                if !stereo && avoidSplitNoise && q > 0 && q < levels {
                    let theta = q*16384/levels
                    let tangent = CELTMath.log2Tangent(sine: CELTMath.cosineQ15(16384-theta),cosine: CELTMath.cosineQ15(theta))
                    let delta = (16384+((n-1) << 7)*tangent) >> 15
                    if delta > budget { q = levels }
                    else if delta < -budget { q = 0 }
                }
            }
            let half = levels/2
            if stereo && n > 2 {
                let boundary = (half+1)*3
                let low = q <= half ? 3*q : q-1-half+boundary
                coder.encode(UInt32(low),UInt32(low+(q <= half ? 3 : 1)),total: UInt32(boundary+half))
            } else if stereo || blocks > 1 { coder.encodeUInt(UInt32(q),total: UInt32(levels+1)) }
            else {
                let total = (half+1)*(half+1), width = min(q+1,levels+1-q)
                let low = q <= half ? q*width/2 : total-width*(width+1)/2
                coder.encode(UInt32(low),UInt32(low+width),total: UInt32(total))
            }
            q = q*16384/levels
        } else if stereo && budget > 16 && remaining > 16 { coder.encodeBit(false,logProbability: 2) }
        let cost = coder.tellFractional-start
        symbols?.angles.append((q,false,cost))
        budget -= cost; remaining -= cost
        if q == 0 { return (q,-16384) }
        if q == 16384 { return (q,16384) }
        let tangent = CELTMath.log2Tangent(sine: CELTMath.cosineQ15(16384-q),cosine: CELTMath.cosineQ15(q))
        return (q,(16384 + ((n-1) << 7)*tangent) >> 15)
    }

    private mutating func mono(_ input: [Float], bits: Int, lm: Int, blocks: Int) {
        if input.count == 1 {
            let negative = remaining >= 8 && input[0] < 0
            if remaining >= 8 {
                coder.encodeBits(negative ? 1 : 0,count: 1); remaining -= 8
                symbols?.signs.append(negative ? 1 : 0)
            }
            return
        }
        let cache = geometry.cacheBits, base = geometry.cacheIndex[(lm+1)*geometry.bands+band]
        let maxIndex = cache[base]
        if lm != -1 && input.count > 2 && bits > cache[base+maxIndex]+12 {
            encodeSplit(Array(input.prefix(input.count/2)),Array(input.suffix(input.count/2)),bits: bits,lm: lm-1,stereo: false,blocks: blocks)
            return
        }
        func cost(_ i: Int) -> Int { i == 0 ? 0 : cache[base+i]+1 }
        var lo = 0, hi = maxIndex
        for _ in 0..<6 {
            let mid = (lo+hi+1)/2
            if cache[base+mid] >= bits-1 { hi = mid } else { lo = mid }
        }
        var q = bits-cost(lo) <= cost(hi)-bits ? lo : hi
        while q > 0 && cost(q) > remaining { q -= 1 }
        guard q > 0 else { return }
        remaining -= cost(q)
        let k = q < 8 ? q : (8+(q & 7)) << ((q >> 3)-1)
        var x = input
        rotatePulseVector(&x,inverse: false,blocks: blocks,pulses: k,spread: spread)
        let book = PulseCodebook(dimensions: x.count,pulses: k)
        let pulses = search(x,pulses: k)
        let rank = book.index(of: pulses)
        coder.encodeUInt(rank,total: book.count)
        symbols?.ranks.append(rank)
    }

    private mutating func encodeSplit(_ left: [Float], _ right: [Float], bits: Int, lm: Int, stereo: Bool, blocks: Int, intensityMix: [Float]? = nil, stereoAngle: Int? = nil) {
        var budget = bits
        let split = angle(left,right,budget: &budget,lm: lm,stereo: stereo,blocks: blocks,stereoAngle: stereoAngle)
        let midInput = stereo && split.angle == 0 ? intensityMix ?? left : left
        if stereo && left.count == 2 {
            let swap = split.angle > 8192
            var negative = false
            if split.angle != 0 && split.angle != 16384 {
                #if FixedPoint
                let cross = Int(left[0]*16384)*Int(right[1]*16384)-Int(left[1]*16384)*Int(right[0]*16384)
                #else
                let cross = left[0]*right[1]-left[1]*right[0]
                #endif
                negative = swap ? cross > 0 : cross < 0
                coder.encodeBits(negative ? 1 : 0,count: 1); budget -= 8; remaining -= 8
                symbols?.signs.append(negative ? 1 : 0)
            }
            monoBand(swap ? right : midInput,bits: budget,lm: lm,blocks: blocks)
            return
        }
        var delta = split.delta
        if !stereo && blocks > 1 && split.angle & 16383 != 0 {
            if split.angle > 8192 { delta -= delta >> (4-lm) }
            else { delta = min(0,delta+((left.count*8) >> (5-lm))) }
        }
        let sub = stereo ? blocks : (blocks+1)/2
        var a = max(0,min(budget,(budget-delta)/2)), b = budget-a
        let before = remaining
        func part(_ samples: [Float], bits: Int) {
            if stereo { monoBand(samples,bits: bits,lm: lm,blocks: sub) }
            else { mono(samples,bits: bits,lm: lm,blocks: sub) }
        }
        if a >= b {
            part(midInput,bits: a)
            if split.angle != 0 { b += max(0,a-before+remaining-24) }
            part(right,bits: b)
        } else {
            part(right,bits: b)
            if split.angle != 16384 { a += max(0,b-before+remaining-24) }
            part(midInput,bits: a)
        }
    }

    private mutating func encodeStereo(_ left: [Float], _ right: [Float], bits: Int, lm: Int, blocks: Int,
                                       intensity: Bool, amplitudes: (CELTBandAmplitude,CELTBandAmplitude)) {
        if left.count == 1 { mono(left,bits: bits,lm: lm,blocks: blocks); mono(right,bits: bits,lm: lm,blocks: blocks); return }
        #if FixedPoint
        let raw = CELTFixedMath.partitionAngle(left,right,stereo: true)
        #else
        let raw = measureAngle(zip(left,right).map(+),zip(left,right).map(-))
        let norm = 1e-15 + (1e-15+amplitudes.0*amplitudes.0+amplitudes.1*amplitudes.1).squareRoot()
        let weight = (amplitudes.0/norm,amplitudes.1/norm)
        #endif
        func mix(inverted: Bool) -> [Float] {
            #if FixedPoint
            return CELTFixedMath.intensityMix(left,right,amplitudes: amplitudes,inverted: inverted)
            #else
            return zip(left,right).map { weight.0*$0.0 + (inverted ? -weight.1 : weight.1)*$0.1 }
            #endif
        }
        if intensity || angleLevels(count: left.count,budget: bits,lm: lm,stereo: true) == 1 {
            var budget = bits
            let invert = !disableInversion && raw > 8192
            let signalled = budget > 16 && remaining > 16
            let start = coder.tellFractional
            if signalled { coder.encodeBit(invert,logProbability: 2) }
            let cost = coder.tellFractional-start
            budget -= cost; remaining -= cost
            symbols?.angles.append((0,signalled && invert,cost))
            monoBand(mix(inverted: invert),bits: budget,lm: lm,blocks: blocks)
        } else {
            #if FixedPoint
            let (mid,side) = CELTFixedMath.stereoSplit(left,right)
            #else
            let mid = zip(left,right).map { 0.70710678*$0.0+0.70710678*$0.1 }
            let side = zip(right,left).map { 0.70710678*$0.0-0.70710678*$0.1 }
            #endif
            encodeSplit(mid,side,bits: bits,lm: lm,stereo: true,blocks: blocks,intensityMix: mix(inverted: false),stereoAngle: raw)
        }
    }

    mutating func stereo(_ left: [Float], _ right: [Float], bits: Int, lm: Int, blocks: Int,
                         intensity: Bool, amplitudes: (CELTBandAmplitude,CELTBandAmplitude), low: [Float]?, fill: Int) -> DecodedBand? {
        guard stereoSearch else {
            encodeStereo(left,right,bits: bits,lm: lm,blocks: blocks,intensity: intensity,amplitudes: amplitudes)
            return nil
        }
        func trial(_ direction: Int) -> (encoder: BandEncoder, cost: CELTBandAmplitude, fold: DecodedBand) {
            var candidate = self
            candidate.rounding = direction
            candidate.symbols = BandSymbols()
            candidate.encodeStereo(left,right,bits: bits,lm: lm,blocks: blocks,intensity: intensity,amplitudes: amplitudes)
            var receiver = BandDecoder(coder: RangeDecoder([]),seed: seed,remaining: remaining,spread: spread,
                                       intensity: intensity ? band : geometry.bands,disableInversion: disableInversion)
            receiver.geometry = geometry; receiver.band = band; receiver.resolution = resolution
            receiver.recorded = candidate.symbols
            let (l,r,fold) = receiver.stereo(n: left.count,bits: bits,blocks: blocks,low: low,lm: lm,fill: fill)
            #if FixedPoint
            let cost = CELTFixedMath.stereoScore(left,right,decodedLeft: l.samples,decodedRight: r.samples,amplitudes: amplitudes)
            #else
            let floor = min(amplitudes.0,amplitudes.1)/3
            let a = zip(left,l.samples).reduce(Float.zero) { $0+$1.0*$1.1 }
            let b = zip(right,r.samples).reduce(Float.zero) { $0+$1.0*$1.1 }
            let cost = (amplitudes.0+floor)*a+(amplitudes.1+floor)*b
            #endif
            candidate.seed = receiver.seed; candidate.symbols = nil; candidate.rounding = 0
            return (candidate,cost,DecodedBand(samples: fold,mask: l.mask|r.mask))
        }
        var best = trial(intensity ? 0 : -1)
        if !intensity && left.count > 1 && angleLevels(count: left.count,budget: bits,lm: lm,stereo: true) > 1 {
            let alternative = trial(1)
            if alternative.cost > best.cost { best = alternative }
        }
        self = best.encoder
        return best.fold
    }
}
