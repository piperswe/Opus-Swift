// Gain analysis from silk/control_SNR.c and silk/float/noise_shape_analysis_FLP.c.
// Copyright 2006-2011 Skype Limited. See LICENSE.
import Foundation

enum SILKNoiseGains {
    private static let narrow = [
        0, 15, 39, 52, 61, 68, 74, 79, 84, 88, 92, 95, 99, 102, 105, 108, 111, 114, 117, 119,
        122, 124, 126, 129, 131, 133, 135, 137, 139, 142, 143, 145, 147, 149, 151, 153, 155, 157, 158, 160,
        162, 163, 165, 167, 168, 170, 171, 173, 174, 176, 177, 179, 180, 182, 183, 185, 186, 187, 189, 190,
        192, 193, 194, 196, 197, 199, 200, 201, 203, 204, 205, 207, 208, 209, 211, 212, 213, 215, 216, 217,
        219, 220, 221, 223, 224, 225, 227, 228, 230, 231, 232, 234, 235, 236, 238, 239, 241, 242, 243, 245,
        246, 248, 249, 250, 252, 253, 255,
    ]
    private static let medium = [
        0, 0, 28, 43, 52, 59, 65, 70, 74, 78, 81, 85, 87, 90, 93, 95, 98, 100, 102, 105,
        107, 109, 111, 113, 115, 116, 118, 120, 122, 123, 125, 127, 128, 130, 131, 133, 134, 136, 137, 138,
        140, 141, 143, 144, 145, 147, 148, 149, 151, 152, 153, 154, 156, 157, 158, 159, 160, 162, 163, 164,
        165, 166, 167, 168, 169, 171, 172, 173, 174, 175, 176, 177, 178, 179, 180, 181, 182, 183, 184, 185,
        186, 187, 188, 188, 189, 190, 191, 192, 193, 194, 195, 196, 197, 198, 199, 200, 201, 202, 203, 203,
        204, 205, 206, 207, 208, 209, 210, 211, 212, 213, 214, 214, 215, 216, 217, 218, 219, 220, 221, 222,
        223, 224, 224, 225, 226, 227, 228, 229, 230, 231, 232, 233, 234, 235, 236, 236, 237, 238, 239, 240,
        241, 242, 243, 244, 245, 246, 247, 248, 249, 250, 251, 252, 253, 254, 255,
    ]
    private static let wide = [
        0, 0, 0, 8, 29, 41, 49, 56, 62, 66, 70, 74, 77, 80, 83, 86, 88, 91, 93, 95,
        97, 99, 101, 103, 105, 107, 108, 110, 112, 113, 115, 116, 118, 119, 121, 122, 123, 125, 126, 127,
        129, 130, 131, 132, 134, 135, 136, 137, 138, 140, 141, 142, 143, 144, 145, 146, 147, 148, 149, 150,
        151, 152, 153, 154, 156, 157, 158, 159, 159, 160, 161, 162, 163, 164, 165, 166, 167, 168, 169, 170,
        171, 171, 172, 173, 174, 175, 176, 177, 177, 178, 179, 180, 181, 181, 182, 183, 184, 185, 185, 186,
        187, 188, 189, 189, 190, 191, 192, 192, 193, 194, 195, 195, 196, 197, 198, 198, 199, 200, 200, 201,
        202, 203, 203, 204, 205, 206, 206, 207, 208, 209, 209, 210, 211, 211, 212, 213, 214, 214, 215, 216,
        216, 217, 218, 219, 219, 220, 221, 221, 222, 223, 224, 224, 225, 226, 226, 227, 228, 229, 229, 230,
        231, 232, 232, 233, 234, 234, 235, 236, 237, 237, 238, 239, 240, 240, 241, 242, 243, 243, 244, 245,
        246, 246, 247, 248, 249, 249, 250, 251, 252, 253, 255,
    ]

    static func targetSNR(rate: Int, bitrate: Int, blocks: Int) -> Int {
        let table = rate == 16 ? wide : (rate == 12 ? medium : narrow)
        let adjusted = bitrate - (blocks == 2 ? 2000+rate/16 : 0)
        let index = min((adjusted+200)/400-10, table.count-1)
        return index <= 0 ? 0 : table[index]*21
    }

    private static func warpedCorrelation(_ input: [Float], order: Int, warp: Float) -> [Float] {
        let w = Double(warp)
        var state = [Double](repeating: 0, count: order+1), sum = state
        for sample in input {
            var x = Double(sample)
            for i in stride(from: 0, to: order, by: 2) {
                let y = state[i]+w*state[i+1]-w*x
                state[i] = x
                sum[i] += state[0]*x
                x = state[i+1]+w*state[i+2]-w*y
                state[i+1] = y
                sum[i+1] += state[0]*y
            }
            state[order] = x
            sum[order] += state[0]*x
        }
        return sum.map(Float.init)
    }

    struct Result {
        let gains: [Float]
        let codingQuality: Float
        let snr: Float
    }

    static func analyze(_ samples: [Float], rate: Int, complexity: Int, bitrate: Int, cbr: Bool,
                        activity: Int, bandQuality: [Int]) -> Result {
        let blocks = (samples.count-25*rate)/(5*rate)
        let snr = Float(targetSNR(rate: rate, bitrate: bitrate, blocks: blocks))/128
        let codingQuality = Float(1/(1+exp(Double(-0.25*(snr-20)))))
        let inputQuality = Float(bandQuality[0]+bandQuality[1])/65536
        var adjusted = snr
        if !cbr {
            let inactivity = 1-Float(activity)/256
            adjusted -= 2*codingQuality*(0.5+0.5*inputQuality)*inactivity*inactivity
        }
        adjusted += (-0.4*snr+6)*(1-inputQuality)
        let multiplier = Float(pow(2.0, Double(-0.16*adjusted)))
        let floor = Float(pow(2.0, Double(Float(0.16)*2)))
        let order = [12,14,12,14,16,16,20,20,24,24,24][complexity]
        let lookahead = (complexity == 0 || complexity == 2 ? 3 : 5)*rate
        let flat = 3*rate, length = 5*rate+2*lookahead, taper = (length-flat)/2
        let warp = complexity >= 4 ? Float(rate*983)/65536 + 0.01*codingQuality : 0
        var gains = [Float]()
        for k in 0..<blocks {
            let start = (20+k*5)*rate-lookahead
            var window = Array(samples[start..<start+length])
            SILKPitchAnalysis.sineWindow(&window, start: 0, length: taper, rising: true)
            SILKPitchAnalysis.sineWindow(&window, start: taper+flat, length: taper, rising: false)
            var correlation = warp == 0
                ? (0...order).map { Float(SILKLinearPrediction.innerProduct(window, 0, $0, length-$0)) }
                : warpedCorrelation(window, order: order, warp: warp)
            correlation[0] += correlation[0]*3e-5+1
            let (reflection, energy) = SILKPitchAnalysis.reflectionCoefficients(correlation)
            var gain = energy.squareRoot()
            if warp != 0 {
                let coefficients = SILKPitchAnalysis.predictionCoefficients(reflection)
                var response = coefficients[order-1]
                for i in (0..<order-1).reversed() { response = -warp*response+coefficients[i] }
                gain *= 1/(1+warp*response)
            }
            gains.append(gain*multiplier+floor)
        }
        return Result(gains: gains, codingQuality: codingQuality, snr: snr)
    }
}

extension SILKNoiseGains {
    struct Quantized {
        var symbols: [Int]
        var steps: [Float]
        var last: Int

        init(constant index: Int, blocks: Int) {
            symbols = [index]+Array(repeating: 4, count: blocks-1)
            steps = Array(repeating: Float(SILKNoiseGains.levelQ16(index))/65536, count: blocks)
            last = index
        }

        init() {
            symbols = []; steps = []; last = 0
        }
    }

    static func levelQ16(_ index: Int) -> Int {
        let log = 2090+((1907825*index) >> 16)
        if log >= 3967 { return Int(Int32.max) }
        let fraction = log & 127, base = 1 << (log >> 7)
        return base+(base >> 7)*(fraction+((fraction*(128-fraction) * -174) >> 16))
    }

    static func quantize(_ gainsQ16: [Int], previous: Int, conditional: Bool, multiplierQ8: Int = 256) -> Quantized {
        var result = Quantized(), last = previous
        for (k, gain) in gainsQ16.enumerated() {
            let scaled = multiplierQ8 == 256 ? gain : min(Int(Int32.max), ((gain*multiplierQ8) >> 16) << 8)
            let log = SILKVoiceActivity.logQ7(scaled)
            var index = ((65536*63/(86*128/6))*(log-2090)) >> 16
            if index < last { index += 1 }
            index = min(63, max(0, index))
            if k == 0 && !conditional {
                last = max(last-4, index)
                result.symbols.append(last)
            } else {
                var delta = index-last
                let threshold = 8+last
                if delta > threshold { delta = threshold+((delta-threshold+1) >> 1) }
                delta = max(-4, min(36, delta))
                last = min(63, last+delta+max(0,delta-threshold))
                result.symbols.append(delta+4)
            }
            result.steps.append(Float(levelQ16(last))/65536)
        }
        result.last = last
        return result
    }

    static func residualGains(_ analysis: [Float], coefficients: [Float], subframe: Int, noise: Result) -> [Int] {
        let order = coefficients.count, stride = order+subframe
        let inverseLimit = Float(pow(2.0, Double(0.33*(21-noise.snr)))/Double(subframe))
        var residual = [Float](repeating: 0, count: subframe)
        return noise.gains.enumerated().map { k, gain in
            for i in 0..<subframe {
                let pos = k*stride+order+i
                var prediction = analysis[pos-1]*coefficients[0]
                for j in 1..<order { prediction += analysis[pos-j-1]*coefficients[j] }
                residual[i] = analysis[pos]-prediction
            }
            let energy = Float(Double(gain*gain)*SILKLinearPrediction.innerProduct(residual, 0, 0, subframe))
            let limited = min(32767, (gain*gain+energy*inverseLimit).squareRoot())
            return Int(limited*65536)
        }
    }
}
