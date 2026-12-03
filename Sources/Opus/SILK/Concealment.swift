// Derived from silk/PLC.c, silk/CNG.c and silk/sum_sqr_shift.c.
// Copyright 2006-2011 Skype Limited. See LICENSE.
struct SILKConcealment {
    var count = 0, type = 0, lagQ8 = 0, harmonic = 0, scale = 0
    var noiseScale = 0, seed: Int32 = 0, gains = [65536,65536]
    var lpc = [Int](repeating: 0,count: 16), excitation = [Int](repeating: 0,count: 320)
    var length = 20, blocks = 2, energy = 0, energyShift = 0
    var ambientLSF = [Int](repeating: 0,count: 16), ambientGain = 0, ambientSeed: Int32 = 3176576
    var ambientExc = [Int](repeating: 0,count: 320), ambientMemory = [Int](repeating: 0,count: 16)

    static func mul(_ a: Int,_ b: Int) -> Int { Int((Int64(a)*Int64(b)) >> 16) }
    static func expand(_ coefficients: [Int], by factor: Int) -> [Int] {
        var chirp = factor
        return coefficients.map {
            let value = Int((Int64($0)*Int64(chirp)+32768) >> 16)
            chirp += Int((Int64(chirp)*Int64(factor-65536)+32768) >> 16)
            return value
        }
    }
    private static func sqrtApprox(_ x: Int) -> Int {
        guard x > 0 else { return 0 }
        let bits = UInt32(clamping: x), zeros = bits.leadingZeroBitCount
        let frac = Int((bits << zeros) >> 24) & 127
        let base = (zeros.isMultiple(of: 2) ? 46214 : 32768) >> (zeros/2)
        return base+mul(base,213*frac)
    }
    static func power(_ x: [Int]) -> (value: Int, shift: Int) {
        var shift = 31-UInt32(x.count).leadingZeroBitCount
        func sum(_ shift: Int) -> Int {
            var total: UInt32 = 0
            for i in stride(from: 0,to: x.count,by: 2) {
                let a = Int64(x[i]), b = i+1 < x.count ? Int64(x[i+1]) : 0
                total &+= UInt32(a*a+b*b) >> shift
            }
            return Int(total)
        }
        shift = max(0,shift+3-UInt32(x.count+sum(shift)).leadingZeroBitCount)
        return (sum(shift),shift)
    }

    mutating func update(_ frame: SILKFrame, rate: Int, coefficients: [Int], exc: [Int], frameGains: [Int]) {
        let order = coefficients.count
        if lagQ8 == 0 {
            lagQ8 = exc.count*128
            for i in 0..<order { ambientLSF[i] = (i+1)*(32767/(order+1)) }
        }
        blocks = frameGains.count; length = rate*5
        excitation.replaceSubrange(0..<exc.count,with: exc)
        lpc.replaceSubrange(0..<order,with: coefficients)
        scale = frame.scale; gains = Array(frameGains.suffix(2))
        harmonic = 0; type = frame.type
        if type == 2 {
            for j in 0..<blocks where j*length < frame.pitch[blocks-1] {
                let k = blocks-1-j, candidate = frame.ltp[k].reduce(0,+)
                if candidate > harmonic { harmonic = candidate; lagQ8 = frame.pitch[k] << 8 }
            }
            if harmonic < 11469 { harmonic = (harmonic*((11469 << 10)/max(1,harmonic))) >> 10 }
            else if harmonic > 15565 { harmonic = (harmonic*((15565 << 14)/harmonic)) >> 14 }
        } else { lagQ8 = 18*rate*256 }
        if type == 0 {
            for i in 0..<order { ambientLSF[i] += Self.mul(frame.frequencies[i]-ambientLSF[i],16348) }
            var best = 0
            for i in frameGains.indices {
                if frameGains[i] > frameGains[best] { best = i }
                ambientGain += Self.mul(frameGains[i]-ambientGain,4634)
                if Self.mul(ambientGain,46396) > frameGains[i] { ambientGain = frameGains[i] }
            }
            let prior = ambientExc.prefix((blocks-1)*length)
            ambientExc.replaceSubrange(0..<blocks*length,with: exc[best*length..<(best+1)*length] + prior)
        }
        ambientMemory = .init(repeating: 0,count: 16)
    }

    mutating func glue(_ pcm: inout [Int]) {
        guard count > 0 else { return }
        count = 0
        var (actual,shift) = Self.power(pcm)
        if shift > energyShift { energy >>= shift-energyShift } else { actual >>= energyShift-shift }
        if actual <= energy { return }
        let zeroes = UInt32(energy).leadingZeroBitCount-1
        let fraction = (energy << zeroes)/max(1,actual >> max(0,24-zeroes))
        var gain = Self.sqrtApprox(fraction) << 4
        let slope = 4*((65536-gain)/pcm.count)
        for i in pcm.indices {
            pcm[i] = Self.mul(gain,pcm[i])
            gain += slope
            if gain > 65536 { break }
        }
    }

    mutating func conceal(rate: Int, subframes: Int, history: inout [Int], memory: inout [Int], replacement: [Int]? = nil) -> [Int] {
        let order = rate == 16 ? 16 : 10, sub = rate*5, n = sub*subframes
        let size = rate*20
        if history.count != size { history = .init(repeating: 0,count: size) }
        if lagQ8 == 0 { lagQ8 = n*128 }
        let gain = gains[1] >> 6
        let chunk = (0..<2).map { k in
            Self.power((0..<sub).map { j in
                let idx = (subframes-2+k)*sub+j
                return Int(Int16(clamping: Self.mul(excitation[idx],gains[k] >> 6) >> 8))
            })
        }
        let first = (chunk[0].value >> chunk[1].shift) < (chunk[1].value >> chunk[0].shift)
        let start = max(0,(blocks-(first ? 1 : 0))*length-128)
        let harmAtt = count == 0 ? 32440 : 31130
        var noiseAtt = type == 2 ? (count == 0 ? 31130 : 26214) : (count == 0 ? 32440 : 29491)
        let a = Self.expand(Array(lpc.prefix(order)),by: 64881)
        lpc.replaceSubrange(0..<order,with: a)
        if count == 0 {
            noiseScale = 16384
            if type == 2 { noiseScale = (max(3277,noiseScale-harmonic)*scale) >> 14 }
            else {
                let inverse = Int(SILKLinearPrediction.inverseGainQ30(a.map(Int16.init)[...]))
                noiseAtt = Self.mul(min(1 << 27,max(1 << 22,inverse)) << 3,noiseAtt) >> 14
            }
        }
        var lag = (lagQ8+128) >> 8, long = [Int](repeating: 0,count: size)
        let inverse = min(Int32.max >> 1,SILKLinearPrediction.reciprocal(Int32(gains[1]),outputQ: 46))
        for i in size-lag-2..<size {
            var prediction: Int32 = 0
            for k in a.indices { prediction = prediction &+ Int32(history[i-1-k]*a[k]) }
            let white = Int(Int16(clamping: (Int((Int32(history[i]) << 12) &- prediction)+2048) >> 12))
            long[i] = Self.mul(Int(inverse),white)
        }
        for _ in 0..<subframes {
            for _ in 0..<sub {
                seed = seed &* 196314165 &+ 907633515
                let random = excitation[start+(Int(seed >> 25) & 127)]
                long.append((2+Self.mul(long[long.count-lag],harmonic)+Self.mul(random,noiseScale)) << 2)
            }
            harmonic = (harmonic*harmAtt) >> 15
            noiseScale = (noiseScale*noiseAtt) >> 15
            lagQ8 = min(18*rate*256,lagQ8 + Self.mul(lagQ8,655))
            lag = (lagQ8+128) >> 8
        }
        func synthesize(_ excitation: Int,_ filter: [Int],_ state: inout [Int]) -> Int {
            var pred = order/2
            for k in filter.indices { pred += Self.mul(state[state.count-1-k],filter[k]) }
            let sample = Int(Int32(clamping: excitation+Int(Int32(clamping: Int64(pred) << 4))))
            state.append(sample)
            return sample
        }
        var pcm = long.suffix(n).map { exc in
            Int(Int16(clamping: (Self.mul(synthesize(exc,a,&memory),gain)+128) >> 8))
        }
        if let replacement {
            pcm = replacement
            memory = pcm.suffix(16).map { Int(Int32(clamping: Int((0.5+Float($0)*16777216/Float(max(1,gain))).rounded(.down)))) }
        } else { memory = Array(memory.suffix(16)) }
        history = Array((history+pcm).suffix(size))
        let noiseGain = Self.mul(noiseScale,gains[1])
        let high = noiseGain >= 1 << 21 || ambientGain > 1 << 23
        let square = high ? (ambientGain >> 16)*(ambientGain >> 16) - 32*(noiseGain >> 16)*(noiseGain >> 16)
            : Self.mul(ambientGain,ambientGain)-32*Self.mul(noiseGain,noiseGain)
        let ambient = Self.sqrtApprox(square) << (high ? 10 : 2)
        if ambient > 0 {
            let filter = SILKLinearPrediction.coefficients(Array(ambientLSF.prefix(order)))
            var mask = 255
            while mask > n { mask >>= 1 }
            for i in pcm.indices {
                ambientSeed = ambientSeed &* 196314165 &+ 907633515
                let exc = ambientExc[Int(ambientSeed >> 24) & mask]
                let sample = synthesize(exc,filter,&ambientMemory)
                pcm[i] = Int(Int16(clamping: pcm[i]+Int(Int16(clamping: (Self.mul(sample,ambient)+128) >> 8))))
            }
            ambientMemory = Array(ambientMemory.suffix(16))
        } else {
            for _ in 0..<n { ambientSeed = ambientSeed &* 196314165 &+ 907633515 }
        }
        (energy,energyShift) = Self.power(pcm)
        count += 1
        return pcm
    }
}
