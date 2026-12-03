#if FixedPoint
// From silk/fixed/noise_shape_analysis_FIX.c, schur64_FIX.c,
// warped_autocorrelation_FIX.c and silk/LPC_fit.c. Copyright Skype Limited. See LICENSE.
enum SILKFixedNoiseShape {
    private static func warpedCorrelation(_ input: [Int], order: Int, warp: Int) -> (values: [Int], shift: Int) {
        var state = [Int](repeating: 0, count: order+1), sum = state
        for sample in input {
            var x = sample << 13
            for i in stride(from: 0, to: order, by: 2) {
                let y = state[i]+(((state[i+1]-x)*warp) >> 16)
                state[i] = x
                sum[i] += (state[0]*x) >> 16
                x = state[i+1]+(((state[i+2]-y)*warp) >> 16)
                state[i+1] = y
                sum[i+1] += (state[0]*y) >> 16
            }
            state[order] = x
            sum[order] += (state[0]*x) >> 16
        }
        let shift = min(20, max(-22, UInt64(sum[0]).leadingZeroBitCount-35))
        return (sum.map { $0 << shift }, -10-shift)
    }

    private static func predictor(_ correlation: [Int]) -> (coefficients: [Int], energy: Int) {
        let order = correlation.count-1
        var forward = correlation, backward = correlation, reflection = [Int](repeating: 0, count: order)
        for k in 0..<order {
            if abs(forward[k+1]) >= backward[0] {
                reflection[k] = forward[k+1] > 0 ? -64881 : 64881
                break
            }
            let rc = SILKLinearPrediction.divide(-forward[k+1], by: backward[0], q: 31)
            reflection[k] = (rc+16384) >> 15
            for i in 0..<order-k {
                let l = forward[i+k+1], r = backward[i]
                forward[i+k+1] = l+((Int(Int32(truncatingIfNeeded: r << 1))*rc) >> 32)
                backward[i] = r+((Int(Int32(truncatingIfNeeded: l << 1))*rc) >> 32)
            }
        }
        var coefficients = [Int]()
        for (k, rc) in reflection.enumerated() {
            for i in 0..<((k+1)/2) {
                let j = k-i-1, l = coefficients[i], r = coefficients[j]
                coefficients[i] = l+((r*rc) >> 16)
                coefficients[j] = r+((l*rc) >> 16)
            }
            coefficients.append(-rc << 8)
        }
        return (coefficients, max(1, backward[0]))
    }

    private static func expand(_ a: inout [Int], factor: Int) {
        var chirp = factor
        for i in a.indices {
            a[i] = (a[i]*chirp) >> 16
            chirp += (chirp*(factor-65536)+32768) >> 16
        }
    }

    private static func limit(_ a: inout [Int], warp: Int) {
        let limitQ20 = 4193255 // 3.999 in Q24, shifted down to Q20.
        func convert(_ a: inout [Int]) -> Int {
            for i in (1..<a.count).reversed() { a[i-1] += (a[i] * -warp) >> 16 }
            let numerator = 65536+((-warp*warp) >> 16)
            let denominator = (1 << 24)+((a[0]*warp) >> 16)
            let gain = SILKLinearPrediction.divide(numerator, by: denominator, q: 24)
            for i in a.indices { a[i] = (a[i]*gain) >> 16 }
            return gain
        }
        var gain = warp > 0 ? convert(&a) : 0
        for iteration in 0..<10 {
            var peak = 0
            for i in 1..<a.count where abs(a[i]) > abs(a[peak]) { peak = i }
            let magnitude = abs(a[peak])
            let chirp: Int
            if warp > 0 {
                let maximum = magnitude >> 4
                if maximum <= limitQ20 { break }
                for i in 1..<a.count { a[i-1] += (a[i]*warp) >> 16 }
                let inverse = Int(SILKLinearPrediction.reciprocal(Int32(gain), outputQ: 32))
                for i in a.indices { a[i] = (a[i]*inverse) >> 16 }
                let excess = ((maximum-limitQ20)*(819+102*iteration)) >> 16
                chirp = 64881-SILKLinearPrediction.divide(excess, by: maximum*(peak+1), q: 22)
            } else {
                let maximum = min(163838, (magnitude+1024) >> 11)
                if maximum <= 32767 { break }
                chirp = 65470-((maximum-32767) << 14)/((maximum*(peak+1)) >> 2)
            }
            expand(&a, factor: chirp)
            if warp > 0 { gain = convert(&a) }
        }
    }

    private static func filter(_ window: [Int], order: Int, warp: Int, bandwidth: Int) -> (arQ13: [Int], gainQ16: Int) {
        var (correlation, scale) = warp > 0 ? warpedCorrelation(window, order: order, warp: warp)
                                              : CELTFixedPitch.autocorrelation(window, order: order)
        correlation[0] += max(1, ((correlation[0] >> 4)*31) >> 16)
        var (coefficients, energy) = predictor(correlation)
        var q = -scale
        if !q.isMultiple(of: 2) { q -= 1; energy >>= 1 }
        let gainShift = 16-(q >> 1)
        var gain = min(Int(Int32.max) >> gainShift, SILKConcealment.sqrtApprox(energy)) << gainShift
        if warp > 0 {
            var response = coefficients[order-1]
            for i in (0..<order-1).reversed() { response = coefficients[i]+((response * -warp) >> 16) }
            let denominator = (1 << 24)+((response*warp) >> 16)
            let multiplier = Int(SILKLinearPrediction.reciprocal(Int32(denominator), outputQ: 40))
            if gain < 16384 { gain = (gain*multiplier) >> 16 }
            else {
                let half = (((gain+1) >> 1)*multiplier) >> 16
                gain = half >= Int(Int32.max) >> 1 ? Int(Int32.max) : half << 1
            }
        }
        expand(&coefficients, factor: bandwidth)
        limit(&coefficients, warp: warp)
        return (coefficients.map { Int(Int16(clamping: ($0+1024) >> 11)) }, gain)
    }

    static func analyze(_ samples: [Int], rate: Int, complexity: Int, bitrate: Int, cbr: Bool, activity: Int,
                        bandQuality: [Int], predictionGainQ16: Int, previousTilt: Float,
                        pitch: SILKPitchSearch.Result?, previousHarmonic: Float) -> SILKNoiseGains.Result {
        let blocks = (samples.count-25*rate)/(5*rate)
        let snr = SILKNoiseGains.targetSNR(rate: rate, bitrate: bitrate, blocks: blocks)
        let quality = (bandQuality[0]+bandQuality[1]) >> 2
        let coding = SILKVoiceActivity.sigmoid((snr-2560+8) >> 4) >> 1
        var adjusted = snr
        if !cbr {
            let inactive = 256-activity, squared = (inactive*inactive) >> 8
            adjusted += (-8*squared*(((16384+quality)*coding) >> 16)) >> 16
        }
        let corr = Int((pitch?.correlation ?? 0)*32768)
        if pitch != nil { adjusted += (512*corr) >> 16 }
        else { adjusted += ((3072+((-104858*snr) >> 16))*(16384-quality)) >> 16 }
        let multiplier = SILKLinearPrediction.linearGain(2048-((adjusted*10486) >> 16))
        let floor = SILKLinearPrediction.linearGain(2048+((256*10486) >> 16))
        let order = [12,14,12,14,16,16,20,20,24,24,24][complexity]
        let lookahead = (complexity == 0 || complexity == 2 ? 3 : 5)*rate
        let flat = 3*rate, length = 5*rate+2*lookahead, taper = (length-flat)/2
        let warp = complexity >= 4 ? rate*983+((coding*2621) >> 16) : 0
        let strength = (predictionGainQ16*66) >> 16
        let bandwidth = SILKLinearPrediction.divide(61604, by: 65536+((strength*strength) >> 16), q: 16)
        var filters = [[Int]](), gains = [Int]()
        for k in 0..<blocks {
            let start = (20+k*5)*rate-lookahead
            var window = Array(samples[start..<start+length])
            SILKFixedPitchAnalysis.sineWindow(&window, start: 0, length: taper, rising: true)
            SILKFixedPitchAnalysis.sineWindow(&window, start: taper+flat, length: taper, rising: false)
            let shape = filter(window, order: order, warp: warp, bandwidth: bandwidth)
            gains.append(min(Int(Int32.max), ((shape.gainQ16*multiplier) >> 16)+floor))
            filters.append(shape.arQ13)
        }
        let lowStrength = (64*(4096+((4096*(bandQuality[0]-32768)) >> 16))*activity) >> 8
        let b = 21299/rate, ma = b-16384, ar = 16384-b-((lowStrength*((39322*b) >> 16)) >> 16)
        let tilt = pitch == nil ? -16384 : -16384-((49152*((5872026*activity) >> 16)) >> 16)
        var harmonic = 0
        if pitch != nil {
            let target = 19661+(((65536-(((262144-(coding << 4))*quality) >> 16))*13107) >> 16)
            harmonic = ((2*target)*SILKConcealment.sqrtApprox(corr << 15)) >> 16
        }
        var smoothTilt = Int(previousTilt*65536), smoothHarmonic = Int(previousHarmonic*65536)
        var tiltValues = [Float](), harmonicValues = [Float]()
        // The state always advances four smoothing steps, including for 10 ms frames.
        for _ in 0..<4 {
            smoothTilt += ((tilt-smoothTilt)*26214) >> 16
            smoothHarmonic += ((harmonic-smoothHarmonic)*26214) >> 16
            tiltValues.append(Float((smoothTilt+2) >> 2)/16384)
            harmonicValues.append(Float((smoothHarmonic+2) >> 2)/16384)
        }
        let states = [1,1,2,2,2,2,3,3,4,4,4][complexity]
        let lambda = 1229-50*states+((-52428*activity) >> 16)+((-409*quality) >> 16)+((-818*coding) >> 16)
        var shaping = SILKNoiseGains.Shaping(arQ13: filters, warpQ16: complexity >= 4 ? rate*983 : 0, tilt: tiltValues,
                                             lfAR: ar, lfMA: ma, lambda: Float(lambda)/1024, states: states)
        shaping.harmonic = harmonicValues
        shaping.fixedLambdaQ10 = lambda
        if let pitch {
            for lag in pitch.lags {
                let b = 3277/rate+49152/lag
                shaping.voicedAR.append(16384-b-((lowStrength*b) >> 16))
                shaping.voicedMA.append(b-16384)
            }
        }
        var result = SILKNoiseGains.Result(gains: gains.map { Float($0)/65536 }, codingQuality: Float(coding)/16384,
                                           snr: Float(snr)/128, shaping: shaping)
        result.fixedGainsQ16 = gains
        result.finalTilt = Float(smoothTilt)/65536
        result.finalHarmonic = Float(smoothHarmonic)/65536
        return result
    }
}
#endif
