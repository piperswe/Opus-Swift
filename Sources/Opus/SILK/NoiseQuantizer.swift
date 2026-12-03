// Excitation search from silk/NSQ.c and silk/NSQ_del_dec.c.
// Copyright 2006-2011 Skype Limited. See LICENSE.
struct SILKNoiseQuantizer: Sendable {
    private var lpc = [Int](repeating: 0, count: 16)
    private var ar = [Int](repeating: 0, count: 24)
    private var index = 0, difference = 0, low = 0, shape = 0, gain = 65536
    private var pastPCM = [Int](repeating: 0, count: 320)
    private var pastShape = [Int](repeating: 0, count: 320)
    private var previousLag = 100
    static let storageWords = 686

    struct Voice {
        let pitch: SILKPitchSearch.Result
        let ltp: SILKLongTermPrediction.Result
        let scaleIndex: Int
    }

    init() {}
    init(restoring p: UnsafePointer<UInt32>) {
        func word(_ i: Int) -> Int { Int(Int32(bitPattern: p[i])) }
        lpc = (0..<16).map(word); ar = (16..<40).map(word)
        index = word(40); difference = word(41); low = word(42); shape = word(43); gain = word(44)
        previousLag = word(45); pastPCM = (46..<366).map(word); pastShape = (366..<686).map(word)
    }
    var archive: [UInt32] {
        let short = lpc+ar+[index,difference,low,shape,gain,previousLag]
        return (short+pastPCM+pastShape).map { UInt32(truncatingIfNeeded: $0) }
    }

    private static func wrap(_ x: Int) -> Int { Int(Int32(truncatingIfNeeded: x)) }
    private static func mul(_ x: Int, _ y: Int) -> Int { wrap((x*y) >> 16) }

    private mutating func scale(to next: Int) {
        guard next != gain else { return }
        let ratio = SILKLinearPrediction.divide(gain, by: next, q: 16)
        for j in lpc.indices { lpc[j] = Self.mul(ratio,lpc[j]) }
        for j in ar.indices { ar[j] = Self.mul(ratio,ar[j]) }
        difference = Self.mul(ratio,difference); low = Self.mul(ratio,low); shape = Self.mul(ratio,shape)
        gain = next
    }

    private struct Terms {
        var prediction = 0, shortShape = 0, lowShape = 0, residual = 0
    }
    private mutating func terms(input: Int, predictor: [Int], filter: [Int], warp: Int,
                                tilt: Int, ma: Int, lowAR: Int, delayed: Bool, longPrediction: Int, longShape: Int) -> Terms {
        var pred = predictor.count/2
        for j in predictor.indices { pred += Self.mul(lpc[(index-1-j)&15],predictor[j]) }
        pred = Self.wrap(pred << 4)
        var feedback = filter.count/2
        var value = Self.wrap(difference+Self.mul(ar[0],warp))
        for j in filter.indices {
            feedback += Self.mul(value,filter[j])
            let old = ar[j]
            ar[j] = value
            if j+1 < filter.count { value = Self.wrap(old+Self.mul(Self.wrap(ar[j+1]-value),warp)) }
        }
        feedback = Self.wrap(((feedback << 1)+Self.mul(low,tilt)) << 2)
        let bass = Self.wrap((Self.mul(shape,ma)+Self.mul(low,lowAR)) << 2)
        let combined = Self.wrap(pred+longPrediction-longShape)
        let total = delayed ? Int(Int32(clamping: combined-Int(Int32(clamping: feedback+bass)))) : Self.wrap(combined-feedback-bass)
        return Terms(prediction: Self.wrap(pred+longPrediction), shortShape: feedback, lowShape: bass, residual: input-((total+8) >> 4))
    }

    private struct Choice {
        var level = 0, cost = 0
    }
    private struct Pair {
        var first = Choice(), second = Choice()
    }

    private static func choices(_ residual: Int, offset: Int, lambda: Int, delayed: Bool) -> Pair {
        let r = min(30 << 10, max(-(31 << 10), residual))
        let centered = r-offset
        var pulse = centered >> 10
        if lambda > 2048 {
            let bias = lambda/2-512
            if centered > bias { pulse = (centered-bias) >> 10 }
            else if centered < -bias { pulse = (centered+bias) >> 10 }
            else { pulse = centered < 0 ? -1 : 0 }
        }
        func candidate(_ p: Int) -> Choice {
            let q = p*1024-p.signum()*80+offset
            let error = r-q, cost = abs(q)*lambda+error*error
            return Choice(level: q, cost: delayed ? cost >> 10 : cost)
        }
        let lower = candidate(pulse), upper = candidate(pulse+1)
        if delayed ? lower.cost < upper.cost : lower.cost <= upper.cost { return Pair(first: lower, second: upper) }
        return Pair(first: upper, second: lower)
    }

    private mutating func apply(_ choice: Choice, terms: Terms, input: Int, negative: Bool, delayed: Bool) {
        let excitation = (negative ? -choice.level : choice.level) << 4
        let reconstructed = Self.wrap(terms.prediction+excitation)
        lpc[index] = reconstructed
        index = (index+1)&15
        difference = Self.wrap(reconstructed-(input << 4))
        low = Self.wrap(difference-terms.shortShape)
        shape = delayed ? Int(Int32(clamping: low-terms.lowShape)) : Self.wrap(low-terms.lowShape)
    }

    private struct Path {
        var state: SILKNoiseQuantizer
        var seed: Int32, initial: Int, cost = 0
        var random = [Int32](repeating: 0, count: 40)
        var pulses = [Int](repeating: 0, count: 40)
        var xq = [Int](repeating: 0, count: 40)
        var excitation = [Int](repeating: 0, count: 40)
        var shaping = [Int](repeating: 0, count: 40)
    }

    mutating func quantize(_ samples: [Float], gains: [Float], coefficients: [[Float]], shaping: SILKNoiseGains.Shaping,
                           initialSeed: Int, offset: Int, extraLambda: Float, voice: Voice? = nil, interpolated: Bool = false) -> (pulses: [Int], seed: Int) {
        let blocks = gains.count, length = samples.count/blocks, lanes = shaping.states
        let delayed = lanes > 1 || shaping.warpQ16 != 0
        let shortest = voice?.pitch.lags.min() ?? previousLag
        let delay = min(40,length,shortest > 0 ? shortest-3 : 40)
        let offsetQ10 = voice == nil ? (offset == 0 ? 100 : 240) : (offset == 0 ? 32 : 100)
        let memory = 4*length
        var pcm = Array(pastPCM.suffix(memory))+Array(repeating: 0,count: samples.count)
        var history = Array(pastShape.suffix(memory))+Array(repeating: 0,count: samples.count)
        var excitation = [Int](repeating: 0,count: pcm.count)
        var delayedGain = [Int](repeating: 0,count: 40), segment = 0
        let lambda = min(32767,Int(((shaping.lambda+0.8*Float(offsetQ10)/1024+extraLambda)*1024).rounded(.toNearestOrEven)))
        let predictor = coefficients.map { a in a.map { Int(($0*4096).rounded(.toNearestOrEven)) } }
        var paths = (0..<lanes).map { i in
            let seed = (initialSeed+i)&3
            return Path(state: self, seed: Int32(seed), initial: seed)
        }
        var pairs = [Pair](repeating: Pair(), count: lanes), terms = [Terms](repeating: Terms(), count: lanes)
        var pulses = [Int](repeating: 0, count: samples.count)
        func emit(_ path: Path, _ i: Int, gainQ16: Int? = nil) {
            let pos = memory+i, slot = i%40
            pulses[i] = path.pulses[slot]
            let value: Int
            if let gainQ16 { value = (Self.mul(path.xq[slot],gainQ16)+8192) >> 14 }
            else { value = (Self.mul(path.xq[slot],delayedGain[slot])+128) >> 8 }
            pcm[pos] = Int(Int16(clamping: value))
            history[pos] = path.shaping[slot]
            excitation[pos] = path.excitation[slot]
        }
        for k in 0..<blocks {
            let gainQ16 = Int(Int32(clamping: Int((gains[k]*65536).rounded(.toNearestOrEven))))
            let inverse = (Int(SILKLinearPrediction.reciprocal(Int32(gainQ16), outputQ: 47))+16) >> 5
            let tilt = Int((shaping.tilt[k]*16384).rounded(.toNearestOrEven))
            let lag = voice?.pitch.lags[k] ?? previousLag
            let harmonic = shaping.harmonic.isEmpty ? 0 : Int((shaping.harmonic[k]*16384).rounded(.toNearestOrEven))
            let ma = shaping.voicedMA.isEmpty ? shaping.lfMA : shaping.voicedMA[k]
            let lowAR = shaping.voicedAR.isEmpty ? shaping.lfAR : shaping.voicedAR[k]
            let filter = voice?.ltp.coefficients[k].map { Int($0*16384) } ?? []
            let start = memory+k*length
            let rewhite = voice != nil && (k == 0 || (k == 2 && interpolated))
            if rewhite {
                if k == 2 && delayed {
                    let winner = paths.indices.min { paths[$0].cost < paths[$1].cost }!
                    for j in paths.indices where j != winner { paths[j].cost += Int(Int32.max) >> 4 }
                    for i in k*length-delay..<k*length {
                        emit(paths[winner],i,gainQ16: Int(gains[1]*65536))
                    }
                    segment = k*length
                }
                let a = predictor[k/2]
                var inv = Int(SILKLinearPrediction.reciprocal(Int32(gainQ16), outputQ: 47))
                if k == 0 { inv = Self.mul(inv,SILKTables.LTPScales_table_Q14[voice!.scaleIndex]) << 2 }
                for t in start-lag-2..<start {
                    var residual = pcm[t] << 12
                    for j in a.indices { residual -= pcm[t-1-j]*a[j] }
                    let sample = Int(Int16(clamping: (Self.wrap(residual)+2048) >> 12))
                    excitation[t] = Self.mul(inv,sample)
                }
            }
            if paths[0].state.gain != gainQ16 {
                let ratio = SILKLinearPrediction.divide(paths[0].state.gain, by: gainQ16, q: 16)
                for t in start-memory..<start { history[t] = Self.mul(ratio,history[t]) }
                if voice != nil && !rewhite {
                    let stop = delayed ? start-delay : start
                    for t in start-lag-2..<stop { excitation[t] = Self.mul(ratio,excitation[t]) }
                }
                for j in paths.indices {
                    paths[j].state.scale(to: gainQ16)
                    if delayed {
                        for t in 0..<40 {
                            paths[j].shaping[t] = Self.mul(ratio,paths[j].shaping[t])
                            paths[j].excitation[t] = Self.mul(ratio,paths[j].excitation[t])
                        }
                    }
                }
            }
            for i in k*length..<(k+1)*length {
                let x = Self.mul(Int(samples[i].rounded(.toNearestOrEven)),inverse)
                let slot = i%40, expired = (i+40-delay)%40
                var longPrediction = 0, longShape = 0
                if lag > 0 {
                    let t = memory+i-lag
                    if !filter.isEmpty {
                        var sum = 2
                        for j in 0..<5 { sum += Self.mul(excitation[t+2-j],filter[j]) }
                        longPrediction = Self.wrap(sum << 1)
                    }
                    let ends = Int(Int32(clamping: history[t-1]+history[t+1]))
                    longShape = Self.wrap((Self.mul(ends,harmonic >> 2)+Self.mul(history[t],harmonic >> 1)) << 2)
                }
                var winner = 0
                for j in paths.indices {
                    paths[j].seed = paths[j].seed &* 196314165 &+ 907633515
                    terms[j] = paths[j].state.terms(input: x, predictor: predictor[k/2], filter: shaping.arQ13[k], warp: shaping.warpQ16,
                                                    tilt: tilt, ma: ma, lowAR: lowAR, delayed: delayed, longPrediction: longPrediction, longShape: longShape)
                    let residual = paths[j].seed < 0 ? -terms[j].residual : terms[j].residual
                    pairs[j] = Self.choices(residual, offset: offsetQ10, lambda: lambda, delayed: delayed)
                    if delayed {
                        pairs[j].first.cost += paths[j].cost
                        pairs[j].second.cost += paths[j].cost
                        if pairs[j].first.cost < pairs[winner].first.cost { winner = j }
                    }
                }
                if delayed {
                    let random = paths[winner].random[expired]
                    var worst = 0, next = 0
                    for j in paths.indices {
                        if paths[j].random[expired] != random {
                            pairs[j].first.cost += Int(Int32.max) >> 4
                            pairs[j].second.cost += Int(Int32.max) >> 4
                        }
                        if pairs[j].first.cost > pairs[worst].first.cost { worst = j }
                        if pairs[j].second.cost < pairs[next].second.cost { next = j }
                    }
                    if pairs[next].second.cost < pairs[worst].first.cost {
                        paths[worst] = paths[next]
                        terms[worst] = terms[next]
                        pairs[worst].first = pairs[next].second
                    }
                    if i >= segment+delay { emit(paths[winner],i-delay) }
                }
                delayedGain[slot] = gainQ16 >> 6
                for j in paths.indices {
                    let best = pairs[j].first, pulse = (best.level+512) >> 10
                    paths[j].state.apply(best, terms: terms[j], input: x, negative: paths[j].seed < 0, delayed: delayed)
                    let exc = (paths[j].seed < 0 ? -best.level : best.level) << 4
                    paths[j].xq[slot] = Self.wrap(terms[j].prediction+exc)
                    paths[j].excitation[slot] = Self.wrap((exc+longPrediction) << 1)
                    paths[j].shaping[slot] = paths[j].state.shape
                    paths[j].seed &+= Int32(pulse)
                    paths[j].random[slot] = paths[j].seed
                    paths[j].pulses[slot] = pulse
                    paths[j].cost = best.cost
                    if !delayed { emit(paths[j],i) }
                }
            }
        }
        var winner = 0
        for j in paths.indices where paths[j].cost < paths[winner].cost { winner = j }
        if delayed {
            for i in samples.count-delay..<samples.count { emit(paths[winner],i) }
        }
        self = paths[winner].state
        previousLag = voice?.pitch.lags.last ?? 0
        pastPCM.replaceSubrange(320-memory..<320, with: pcm.suffix(memory))
        pastShape.replaceSubrange(320-memory..<320, with: history.suffix(memory))
        return (pulses,paths[winner].initial)
    }
}
