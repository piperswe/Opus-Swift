// SILK NLSF stabilization, polynomial conversion and synthesis.
// Copyright 2006-2011 Skype Limited. See LICENSE.
extension SILKLinearPrediction {
    static func stabilize(_ values: [Int], spacing: [Int]) -> [Int] {
        var f = values
        let n = f.count
        for _ in 0..<20 {
            var worst = f[0] - spacing[0], index = 0
            for i in 1...n {
                let current = i == n ? 32768 : f[i]
                let distance = current - f[i-1] - spacing[i]
                if distance < worst { worst = distance; index = i }
            }
            if worst >= 0 { return f }
            if index == 0 { f[0] = spacing[0] }
            else if index == n { f[n-1] = 32768-spacing[n] }
            else {
                let half = spacing[index] >> 1
                let lower = spacing[..<index].reduce(half,+)
                let upper = 32768 - spacing[(index+1)...].reduce(half,+)
                let center = min(upper, max(lower, (f[index-1]+f[index]+1) >> 1))
                f[index-1] = center-half
                f[index] = f[index-1]+spacing[index]
            }
        }
        f.sort()
        var previous = 0
        for i in f.indices { f[i] = max(f[i], min(32767, previous+spacing[i])); previous = f[i] }
        var next = 32768
        for i in f.indices.reversed() { f[i] = min(f[i], next-spacing[i+1]); next = f[i] }
        return f
    }

    static func coefficients(_ frequencies: [Int]) -> [Int] {
        let order = frequencies.count, half = order/2
        let ordering = order == 16 ? [0,15,8,7,4,11,12,3,2,13,10,5,6,9,14,1] : [0,9,6,3,4,5,8,1,2,7]
        let cosines = SILKTables.LSFCosTab_FIX_Q12
        var roots = [Int64](repeating: 0, count: order)
        for (k, f) in frequencies.enumerated() {
            let i = f >> 8
            roots[ordering[k]] = Int64((cosines[i]*256 + (cosines[i+1]-cosines[i])*(f & 255) + 8) >> 4)
        }
        func polynomial(_ start: Int) -> [Int64] {
            var p = [Int64](repeating: 0, count: half+1)
            p[0] = 65536
            p[1] = -roots[start]
            for k in 1..<half {
                let root = roots[2*k+start]
                p[k+1] = 2*p[k-1] - ((root*p[k]+32768) >> 16)
                for n in stride(from: k, through: 2, by: -1) {
                    p[n] += p[n-2] - ((root*p[n-1]+32768) >> 16)
                }
                p[1] -= root
            }
            return p
        }
        let p = polynomial(0), q = polynomial(1)
        var coeff = [Int64](repeating: 0, count: order)
        for k in 0..<half {
            let sum = p[k+1]+p[k], diff = q[k+1]-q[k]
            coeff[k] = -diff-sum
            coeff[order-k-1] = diff-sum
        }
        func expand(_ factor: Int64) {
            var chirp = factor
            for i in coeff.indices {
                coeff[i] = (chirp*coeff[i]) >> 16
                chirp += (chirp*(factor-65536)+32768) >> 16
            }
        }
        for _ in 0..<10 {
            var index = 0
            for i in coeff.indices where abs(coeff[i]) > abs(coeff[index]) { index = i }
            let largest = min(163838, (abs(coeff[index])+16) >> 5)
            if largest <= 32767 { break }
            expand(65470 - ((largest-32767) << 14) / ((largest*Int64(index+1)) >> 2))
        }
        var result = coeff.map { Int16(clamping: ($0+16) >> 5) }
        for i in 0..<16 {
            if inverseGainQ30(result[...]) != 0 { break }
            expand(65536 - (2 << i))
            result = coeff.map { Int16(clamping: ($0+16) >> 5) }
        }
        return result.map(Int.init)
    }
}

struct SILKSynthesis {
    #if OSCE
    var enhancer: OSCESpeechEnhancer?
    #endif
    var lastGainIndex = 10, previousGain: Int32 = 65536
    var previousFrequencies: [Int] = []
    var lpcMemory = [Int](repeating: 0, count: 16)
    var history: [Int] = []
    var pitch = 0
    var plc = SILKConcealment()

    mutating func resetPrediction() {
        let gain = previousGain
        self = Self()
        previousGain = gain
    }

    private mutating func gainQ16(_ index: Int, absolute: Bool) -> Int {
        if absolute { lastGainIndex = max(index, lastGainIndex-16) }
        else {
            let delta = index-4, threshold = 8+lastGainIndex
            lastGainIndex = min(63, max(0, lastGainIndex + delta + max(0,delta-threshold)))
        }
        let logarithm = 2090 + Int((Int64(1907825)*Int64(lastGainIndex)) >> 16)
        if logarithm >= 3967 { return Int(Int32.max) }
        let frac = logarithm & 127
        let base = 1 << (logarithm >> 7)
        return base + (base >> 7)*(frac + ((frac*(128-frac) * -174) >> 16))
    }

    private func gainRatio(_ a: Int32, _ b: Int32) -> Int {
        let ha = a.leadingZeroBitCount-1, hb = b.leadingZeroBitCount-1
        let na = a << ha, nb = b << hb
        let inv = Int64((Int32.max >> 2)/(nb >> 16))
        var result = (Int64(na)*inv) >> 16
        let residual = na &- (Int32((Int64(nb)*result) >> 32) << 3)
        result += (Int64(residual)*inv) >> 16
        let shift = 13+ha-hb
        return Int(Int32(clamping: shift >= 0 ? result >> shift : result << -shift))
    }

    mutating func decode(_ frame: SILKFrame, rate: Int, conditional: Bool, bits: Int = 0, method: Int = 0) -> [Int] {
        let length = rate*5, memoryLength = rate*20, order = frame.frequencies.count
        if history.count != memoryLength { history = .init(repeating: 0, count: memoryLength) }
        var second = SILKLinearPrediction.coefficients(frame.frequencies)
        let interpolate = frame.interpolation < 4 && !previousFrequencies.isEmpty
        var first = interpolate ? SILKLinearPrediction.coefficients(zip(previousFrequencies,frame.frequencies).map {
            $0 + ((($1-$0)*frame.interpolation) >> 2)
        }) : second
        let unexpanded = second
        if plc.count > 0 {
            first = SILKConcealment.expand(first,by: 63570)
            second = SILKConcealment.expand(second,by: 63570)
        }
        previousFrequencies = frame.frequencies
        let offset = [[100,240],[32,100]][frame.type >> 1][frame.offset]
        var seed = Int32(frame.seed)
        let excitation = frame.pulses.map { pulse -> Int in
            seed = seed &* 196314165 &+ 907633515
            let q = (pulse*1024 - pulse.signum()*80 + offset)*16
            let sample = seed < 0 ? -q : q
            seed = seed &+ Int32(pulse)
            return sample
        }

        var longTerm = [Int](repeating: 0, count: memoryLength+excitation.count)
        var frameGains = [Int]()
        var pcm = history
        func product(_ a: Int, _ b: Int) -> Int { Int((Int64(a)*Int64(b)) >> 16) }
        for k in frame.gains.indices {
            let gain = gainQ16(frame.gains[k], absolute: k == 0 && !conditional)
            frameGains.append(gain)
            let ratio = gain == Int(previousGain) ? 65536 : gainRatio(previousGain,Int32(gain))
            previousGain = Int32(gain)
            var shortTerm = ratio == 65536 ? lpcMemory : lpcMemory.map { product(ratio,$0) }
            let a = k < 2 ? first : second
            let transition = plc.count > 0 && plc.type == 2 && frame.type != 2 && k < 2
            let voiced = frame.type == 2 || transition
            let lag = transition ? max(1,(plc.lagQ8+128) >> 8) : (voiced ? frame.pitch[k] : 0)
            let taps = transition ? [0,0,4096,0,0] : (voiced ? frame.ltp[k] : [])
            let start = memoryLength+k*length
            if voiced {
                if k == 0 || (k == 2 && interpolate) {
                    var inv = Int(SILKLinearPrediction.reciprocal(Int32(gain), outputQ: 47))
                    if k == 0 { inv = product(inv,frame.scale) << 2 }
                    for j in start-lag-2..<start {
                        var prediction: Int32 = 0
                        for t in a.indices { prediction = prediction &+ Int32(pcm[j-1-t]*a[t]) }
                        let residual = (Int32(pcm[j]) << 12) &- prediction
                        let whitened = Int(Int16(clamping: (Int(residual)+2048) >> 12))
                        longTerm[j] = product(inv,whitened)
                    }
                } else if ratio != 65536 {
                    for j in start-lag-2..<start { longTerm[j] = product(ratio,longTerm[j]) }
                }
            }
            for i in 0..<length {
                var residual = excitation[k*length+i]
                if voiced {
                    var pred = 2
                    for t in 0..<5 { pred += product(longTerm[start+i-lag+2-t],taps[t]) }
                    residual = Int(Int32(truncatingIfNeeded: residual+2*pred))
                    longTerm[start+i] = Int(Int32(truncatingIfNeeded: residual << 1))
                }
                var pred = order/2
                for t in a.indices { pred += product(shortTerm[15+i-t],a[t]) }
                let value = Int(Int32(clamping: Int(Int32(clamping: Int64(pred) << 4))+residual))
                shortTerm.append(value)
                let scaled = product(value,gain >> 6)
                pcm.append(Int(Int16(clamping: (scaled+128) >> 8)))
            }
            lpcMemory = Array(shortTerm.suffix(16))
        }
        history = Array(pcm.suffix(memoryLength))
        pitch = (frame.pitch.last ?? 0)*(48/rate)
        plc.update(frame,rate: rate,coefficients: plc.count > 0 ? second : unexpanded,exc: excitation,frameGains: frameGains)
        var output = Array(pcm.dropFirst(memoryLength))
        #if OSCE
        if rate == 16 && frame.gains.count == 4 && method != 0 {
            if enhancer?.noLACE != (method == 2) {
                enhancer = try? (method == 2 ? OSCESpeechEnhancer.noLace : OSCESpeechEnhancer.lace).get()
            }
            if enhancer != nil { output = enhancer!.enhance(output,frame: frame,lpc: [first,second],gains: frameGains,bits: bits) }
        } else { enhancer = nil }
        #endif
        #if DeepPLC
        if rate == 16 { plc.count = 0 } else { plc.glue(&output) }
        #else
        plc.glue(&output)
        #endif
        return output
    }
}

extension SILKSynthesis {
    mutating func conceal(rate: Int, subframes: Int, replacement: [Int]? = nil) -> [Int] {
        #if OSCE
        enhancer = nil
        #endif
        let output = plc.conceal(rate: rate,subframes: subframes,history: &history,memory: &lpcMemory,replacement: replacement)
        lastGainIndex = 10
        pitch = plc.type == 2 ? ((plc.lagQ8+128) >> 8)*(48/rate) : 0
        return output
    }
}
