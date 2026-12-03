#if FixedPoint
// Derived from silk/fixed/find_pitch_lags_FIX.c, schur_FIX.c, k2a_FIX.c,
// apply_sine_window_FIX.c and noise_shape_analysis_FIX.c. Copyright Skype Limited. See LICENSE.
enum SILKFixedPitchAnalysis {
    private static let frequenciesQ16 = [
        12111,9804,8235,7100,6239,5565,5022,4575,4202,3885,3612,3375,3167,2984,
        2820,2674,2542,2422,2313,2214,2123,2038,1961,1889,1822,1760,1702
    ]

    static func sineWindow(_ x: inout [Int], start: Int, length: Int, rising: Bool) {
        let frequency = frequenciesQ16[length/4-4]
        let coefficient = (-frequency*frequency) >> 16
        var s0 = rising ? 0 : 65536
        var s1 = rising ? frequency+(length >> 3) : 65536+(coefficient >> 1)+(length >> 4)
        for i in stride(from: start, to: start+length, by: 4) {
            x[i] = (x[i]*((s0+s1) >> 1)) >> 16
            x[i+1] = (x[i+1]*s1) >> 16
            s0 = min(65536, ((s1*coefficient) >> 16)+2*s1-s0+1)
            x[i+2] = (x[i+2]*((s0+s1) >> 1)) >> 16
            x[i+3] = (x[i+3]*s0) >> 16
            s1 = min(65536, ((s0*coefficient) >> 16)+2*s0-s1)
        }
    }

    private static func schur(_ correlation: [Int]) -> (reflection: [Int], energy: Int) {
        let order = correlation.count-1
        let shift = UInt32(correlation[0]).leadingZeroBitCount-2
        var forward = correlation.map { $0 << shift }, backward = forward
        var reflection = [Int](repeating: 0, count: order)
        for k in 0..<order {
            if abs(forward[k+1]) >= backward[0] {
                reflection[k] = forward[k+1] > 0 ? -32440 : 32440
                break
            }
            let rc = Int(Int16(clamping: -forward[k+1]/max(1, backward[0] >> 15)))
            reflection[k] = rc
            for i in 0..<order-k {
                let left = forward[i+k+1], right = backward[i]
                forward[i+k+1] = left+((Int(Int32(truncatingIfNeeded: right << 1))*rc) >> 16)
                backward[i] = right+((Int(Int32(truncatingIfNeeded: left << 1))*rc) >> 16)
            }
        }
        return (reflection, max(1, backward[0]))
    }

    private static func coefficients(_ reflection: [Int]) -> [Int] {
        var lpc = [Int]()
        for (k, rc) in reflection.enumerated() {
            for i in 0..<((k+1)/2) {
                let j = k-i-1, left = lpc[i], right = lpc[j]
                lpc[i] = left+((Int(Int32(truncatingIfNeeded: right << 1))*rc) >> 16)
                lpc[j] = right+((Int(Int32(truncatingIfNeeded: left << 1))*rc) >> 16)
            }
            lpc.append(-(rc << 9))
        }
        return SILKConcealment.expand(lpc.map { Int(Int16(clamping: $0 >> 12)) }, by: 64881)
    }

    static func filter(_ samples: [Int], rate: Int, complexity: Int) -> (gainQ16: Int, residual: [Int]) {
        let order = min(rate == 16 ? 16 : 10, [6,8,6,8,10,10,12,12,16,16,16][complexity])
        let taper = 2*rate
        var window = Array(samples.dropFirst(18*rate))
        sineWindow(&window, start: 0, length: taper, rising: true)
        sineWindow(&window, start: window.count-taper, length: taper, rising: false)
        var correlation = CELTFixedPitch.autocorrelation(window, order: order).values
        correlation[0] += ((correlation[0]*66) >> 16)+1
        let (reflection, energy) = schur(correlation)
        let gain = SILKLinearPrediction.divide(correlation[0], by: energy, q: 16)
        let lpc = coefficients(reflection)
        var residual = [Int](repeating: 0, count: samples.count)
        for i in order..<samples.count {
            var error = samples[i] << 12
            for k in 0..<order { error -= lpc[k]*samples[i-k-1] }
            residual[i] = Int(Int16(clamping: (Int(Int32(truncatingIfNeeded: error))+2048) >> 12))
        }
        return (gain, residual)
    }

    static func unvoicedOffset(_ residual: [Int], rate: Int) -> Int {
        let length = 2*rate, start = 20*rate, count = (residual.count-start-length)/length
        var previous = 0, variation = 0
        for k in 0..<count {
            let first = start+k*length
            let (power, shift) = SILKConcealment.power(Array(residual[first..<first+length]))
            let log = SILKVoiceActivity.logQ7(power+(length >> shift))
            if k > 0 { variation += abs(log-previous) }
            previous = log
        }
        return variation > 77*(count-1) ? 0 : 1
    }
}
#endif
