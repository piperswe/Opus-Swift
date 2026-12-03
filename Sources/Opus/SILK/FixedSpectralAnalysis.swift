#if FixedPoint
// From silk/fixed/find_pred_coefs_FIX.c, find_LPC_FIX.c and LTP_analysis_filter_FIX.c.
// Copyright Skype Limited. See LICENSE.
extension SILKLinearPrediction {
    static func fixedResidual(_ signal: [Int], coefficientsQ12: [Int]) -> [Int] {
        let order = coefficientsQ12.count
        var residual = [Int](repeating: 0, count: signal.count)
        for i in order..<signal.count {
            var error = signal[i] << 12
            for k in 0..<order { error -= coefficientsQ12[k]*signal[i-k-1] }
            residual[i] = Int(Int16(clamping: (Int(Int32(truncatingIfNeeded: error))+2048) >> 12))
        }
        return residual
    }

    static func predictionInput(_ signal: [Int], rate: Int, order: Int, gainsQ16: [Int], voice: SILKNoiseQuantizer.Voice?)
        -> (samples: [Int], localGains: [Int]) {
        let length = 5*rate, minimum = min(Int(Int32.max) >> 6, gainsQ16.min()!)
        var samples = [Int](), localGains = [Int]()
        samples.reserveCapacity(gainsQ16.count*(order+length))
        for k in gainsQ16.indices {
            let inverse = max(100, divide(minimum, by: gainsQ16[k], q: 14))
            localGains.append(65536/inverse)
            let start = 20*rate+k*length-order
            let taps = voice?.ltp.coefficients[k].map { Int($0*16384) }
            for i in start..<start+order+length {
                var sample = signal[i]
                if let taps, let voice {
                    let base = i-voice.pitch.lags[k]+2
                    var estimate = 0
                    for j in 0..<5 { estimate += taps[j]*signal[base-j] }
                    sample = Int(Int16(clamping: sample-((Int(Int32(truncatingIfNeeded: estimate))+8192) >> 14)))
                }
                samples.append((sample*inverse) >> 16)
            }
        }
        return (samples, localGains)
    }

    static func fixedSpectrum(_ input: [Int], order: Int, blocks: Int, minimumGainQ30: Int, previous: [Int]) -> ([Int], Int) {
        let full = fixedBurg(input, order: order, blocks: blocks, minimumGainQ30: minimumGainQ30)
        if blocks == 4 && previous.count == order {
            let length = input.count/blocks
            let half = fixedBurg(Array(input.suffix(2*length)), order: order, blocks: 2, minimumGainQ30: minimumGainQ30)
            let target = spectralFrequencies(half.coefficientsQ16)
            var bestQ = min(full.energyQ, half.energyQ)
            var best = (full.energy >> (full.energyQ-bestQ))-(half.energy >> (half.energyQ-bestQ))
            var factor = 4
            let first = Array(input.prefix(2*length))
            for k in (0..<4).reversed() {
                let mixed = interpolate(from: previous, to: target, factor: k)
                let residual = fixedResidual(first, coefficientsQ12: coefficients(mixed))
                let power0 = SILKConcealment.power(Array(residual[order..<length]))
                let power1 = SILKConcealment.power(Array(residual[length+order..<2*length]))
                let shift = max(power0.shift, power1.shift)
                let power = (power0.value >> (shift-power0.shift))+(power1.value >> (shift-power1.shift))
                let commonQ = min(-shift, bestQ)
                if (power >> (-shift-commonQ)) < (best >> (bestQ-commonQ)) {
                    best = power
                    bestQ = -shift
                    factor = k
                }
            }
            if factor < 4 { return (target, factor) }
        }
        return (spectralFrequencies(full.coefficientsQ16), 4)
    }

    static func fixedGains(_ samples: [Int], localGains: [Int], coefficientsQ12: [[Int]], gainsQ16: [Int],
                           subframe: Int, snrQ7: Int, predictionGainQ7: Int?) -> [Int] {
        let order = coefficientsQ12[0].count, stride = order+subframe
        let inverseLimit = linearGain(((8894-snrQ7)*21627) >> 16)/subframe
        let reduction = predictionGainQ7.map { -SILKVoiceActivity.sigmoid(($0-1536+8) >> 4) } ?? 0
        return gainsQ16.indices.map { k in
            let start = k*stride
            let filtered = fixedResidual(Array(samples[start..<start+stride]), coefficientsQ12: coefficientsQ12[k/2])
            let (power, shift) = SILKConcealment.power(Array(filtered.dropFirst(order)))
            let lz1 = UInt32(power).leadingZeroBitCount-1, lz2 = UInt32(localGains[k]).leadingZeroBitCount-1
            let scaled = localGains[k] << lz2
            let scaledEnergy = (((scaled*scaled) >> 32)*(power << lz1)) >> 32
            let q = lz1+2*lz2-64-shift
            let part = (scaledEnergy*inverseLimit) >> 16
            let energy: Int
            if q > 0 {
                energy = (part+(1 << (q-1))) >> q
            } else {
                energy = part >= Int(Int32.max) >> -q ? Int(Int32.max) : part << -q
            }
            let gain = gainsQ16[k]+((gainsQ16[k]*reduction) >> 16)
            let square = min(Int(Int32.max), energy+((gain*gain) >> 32))
            if square < 32767 {
                let precise = (energy << 16)+((gain*gain) >> 16)
                return min(Int(Int32.max) >> 8, SILKConcealment.sqrtApprox(precise)) << 8
            }
            return min(32767, SILKConcealment.sqrtApprox(square)) << 16
        }
    }
}
#endif
