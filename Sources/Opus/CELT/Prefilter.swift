// Pitch-doubling removal and analysis comb filter from celt/pitch.c and celt_encoder.c.
struct CELTPrefilter {
    static let storageWords = 2053
    var history = Array(repeating: [CELTEncoderSignal](repeating: 0,count: 1024),count: 2)
    var previous = CombFilter.off
    var highFrequencyAverage = 0
    var tapDecision = 0

    private func periodAndGain(_ channels: [[CELTEncoderSignal]], count: Int) -> (Int,Float) {
        #if FixedPoint
        let x = CELTFixedPitch.downsample(channels)
        let (period,gain) = CELTFixedPitch.periodAndGain(x,count: count,previousPeriod: previous.period,
                                                        previousGain: Int(previous.gain*32768))
        return (period,Float(gain)/32768)
        #else
        let x = CELTPitch.downsample(channels[...]), base = 512, n = count/2
        let initial = min(511,CELTPitch.search(x,origin: base,length: n,range: (1024-45)/2)/2)
        func correlation(_ lag: Int) -> Float {
            var sum: Float = 0
            for i in 0..<n { sum += x[base+i]*x[base+i-lag] }
            return sum
        }
        let xx = correlation(0)
        var energy = [xx], yy = xx
        for i in 1...base {
            let tail = x[base-i], head = x[base+n-i]
            yy = yy+tail*tail-head*head
            energy.append(max(0,yy))
        }
        var bestXY = correlation(initial), bestYY = energy[initial], period = initial
        let initialGain = bestXY/(1+xx*bestYY).squareRoot()
        var gain = initialGain
        let second = [0,0,3,2,3,2,5,2,3,2,3,2,5,2,3,2]
        for k in 2...15 {
            let lag = (2*initial+k)/(2*k)
            guard lag >= 7 else { break }
            let other = k == 2 ? (lag+initial > base ? initial : initial+lag) : (2*second[k]*initial+k)/(2*k)
            let xy = 0.5*(correlation(lag)+correlation(other)), yy = 0.5*(energy[lag]+energy[other])
            let candidate = xy/(1+xx*yy).squareRoot(), distance = abs(lag-previous.period/2)
            let continuity = distance <= 1 ? previous.gain : (distance <= 2 && 5*k*k < initial ? 0.5*previous.gain : 0)
            let threshold = lag < 21 ? max(0.4,0.85*initialGain-continuity) : max(0.3,0.7*initialGain-continuity)
            if candidate > threshold { bestXY = xy; bestYY = yy; period = lag; gain = candidate }
        }
        let a = correlation(period-1), b = correlation(period), c = correlation(period+1)
        let offset = c-a > 0.7*(b-a) ? 1 : (a-c > 0.7*(b-c) ? -1 : 0)
        let scale = bestYY <= max(0,bestXY) ? 1 : max(0,bestXY)/(bestYY+1)
        return (max(15,2*period+offset),min(scale,gain))
        #endif
    }

    mutating func apply(_ time: inout [[CELTEncoderSignal]], geometry: CELTGeometry, enabled: Bool,
                        capacity: Int, loss: Int, pitchRatio: Float = 1) -> (period: Int, gainIndex: Int, tap: Int)? {
        let overlap = geometry.window.count, n = time[0].count-overlap
        let original = time.indices.map { history[$0]+time[$0].dropFirst(overlap) }
        var (period,gain) = enabled ? periodAndGain(original,count: n) : (15,Float.zero)
        period = min(1022,period)
        #if FixedPoint
        var gainQ15 = CELTFixedMath.q15(22938,Int(gain*32768))
        if loss > 2 { gainQ15 >>= 1 }
        if loss > 4 { gainQ15 >>= 1 }
        if loss > 8 { gainQ15 = 0 }
        gainQ15 = Int(Float(gainQ15)*pitchRatio)
        let lastGain = Int(previous.gain*32768)
        var threshold = abs(period-previous.period)*10 > period ? 13108 : 6554
        if capacity < 25 { threshold += 3277 }
        if capacity < 35 { threshold += 3277 }
        if lastGain > 13107 { threshold -= 3277 }
        if lastGain > 18022 { threshold -= 3277 }
        let on = gainQ15 >= max(6554,threshold)
        if abs(gainQ15-lastGain) < 3277 { gainQ15 = lastGain }
        let q = max(0,min(7,((gainQ15+1536) >> 10)/3-1))
        #else
        gain *= loss > 8 ? 0 : (loss > 4 ? 0.175 : (loss > 2 ? 0.35 : 0.7))
        gain *= pitchRatio
        var threshold: Float = abs(period-previous.period)*10 > period ? 0.4 : 0.2
        if capacity < 25 { threshold += 0.1 }
        if capacity < 35 { threshold += 0.1 }
        if previous.gain > 0.4 { threshold -= 0.1 }
        if previous.gain > 0.55 { threshold -= 0.1 }
        let on = gain >= max(0.2,threshold)
        if abs(gain-previous.gain) < 0.1 { gain = previous.gain }
        let q = max(0,min(7,Int(0.5+gain*32/3)-1))
        #endif
        let filter = CombFilter(period: period,gain: on ? 0.09375*Float(q+1) : 0,tap: tapDecision)
        let start = geometry.shortSize-overlap
        for ch in original.indices {
            let x = original[ch]
            if filter.gain != 0 || previous.gain != 0 {
                for j in 0..<n {
                    let i = 1024+j
                    let next = j < start ? previous : filter
                    let fraction = j < start ? 1 : geometry.combFraction(at: j-start)
                    #if FixedPoint
                    time[ch][overlap+j] = previous.fixedSample(to: next,at: i,fraction: Int(fraction*32768),sign: -1) { x[$0] }
                    #else
                    time[ch][overlap+j] = previous.transition(to: next,input: x,at: i,fraction: fraction,sign: -1)
                    #endif
                }
            }
            history[ch] = Array(x.suffix(1024))
        }
        previous = filter
        return on ? (period,q,tapDecision) : nil
    }

    func archive() -> [UInt32] {
        [UInt32(previous.period),previous.gain.bitPattern,UInt32(previous.tap),UInt32(highFrequencyAverage),
         UInt32(tapDecision)] + history.flatMap { $0.map(CELTGeometry.signalWord) }
    }

    init() {}
    init(_ words: UnsafePointer<UInt32>) {
        previous = CombFilter(period: Int(words[0]),gain: Float(bitPattern: words[1]),tap: Int(words[2]))
        highFrequencyAverage = Int(words[3]); tapDecision = Int(words[4])
        history = (0..<2).map { ch in
            UnsafeBufferPointer(start: words+5+1024*ch,count: 1024).map(CELTGeometry.encoderSignal)
        }
    }
}
