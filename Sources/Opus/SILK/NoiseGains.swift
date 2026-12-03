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
        let shaping: Shaping
        #if FixedPoint
        var fixedGainsQ16 = [Int]()
        var finalTilt: Float = 0, finalHarmonic: Float = 0
        #endif
    }

    struct Shaping {
        let arQ13: [[Int]]
        let warpQ16: Int
        let tilt: [Float]
        let lfAR: Int
        let lfMA: Int
        let lambda: Float
        let states: Int
        var harmonic: [Float] = []
        var voicedAR: [Int] = [], voicedMA: [Int] = []
        #if FixedPoint
        var fixedLambdaQ10: Int?
        #endif

        func lambda(for offsetQ10: Int) -> Float {
            #if FixedPoint
            if let fixedLambdaQ10 { return Float(fixedLambdaQ10+((52429*offsetQ10) >> 16))/1024 }
            #endif
            return lambda+0.8*Float(offsetQ10)/1024
        }
    }

    private static func expand(_ coefficients: inout [Float], chirp: Float) {
        var scale = chirp
        for i in coefficients.indices {
            coefficients[i] *= scale
            scale *= chirp
        }
    }

    private static func limit(_ coefficients: inout [Float], warp: Float) {
        func convert(_ a: inout [Float]) -> Float {
            guard warp != 0 else { return 1 }
            for i in (1..<a.count).reversed() { a[i-1] -= warp*a[i] }
            let gain = (1-warp*warp)/(1+warp*a[0])
            for i in a.indices { a[i] *= gain }
            return gain
        }
        var gain = convert(&coefficients)
        for iteration in 0..<10 {
            var peak = 0
            for i in 1..<coefficients.count where abs(coefficients[i]) > abs(coefficients[peak]) { peak = i }
            let magnitude = abs(coefficients[peak])
            if magnitude <= 3.999 { break }
            if warp != 0 {
                for i in 1..<coefficients.count { coefficients[i-1] += warp*coefficients[i] }
                let inverse = 1/gain
                for i in coefficients.indices { coefficients[i] *= inverse }
            }
            let chirp = 0.99-(0.8+0.1*Float(iteration))*(magnitude-3.999)/(magnitude*Float(peak+1))
            expand(&coefficients, chirp: chirp)
            gain = convert(&coefficients)
        }
    }

    static func analyze(_ samples: [Float], rate: Int, complexity: Int, bitrate: Int, cbr: Bool,
                        activity: Int, bandQuality: [Int], predictionGain: Float, previousTilt: Float,
                        pitch: SILKPitchSearch.Result? = nil, previousHarmonic: Float = 0) -> Result {
        let blocks = (samples.count-25*rate)/(5*rate)
        let snr = Float(targetSNR(rate: rate, bitrate: bitrate, blocks: blocks))/128
        let codingQuality = Float(1/(1+exp(Double(-0.25*(snr-20)))))
        let inputQuality = Float(bandQuality[0]+bandQuality[1])/65536
        var adjusted = snr
        if !cbr {
            let inactivity = 1-Float(activity)/256
            adjusted -= 2*codingQuality*(0.5+0.5*inputQuality)*inactivity*inactivity
        }
        if let pitch { adjusted += 2*pitch.correlation }
        else { adjusted += (-0.4*snr+6)*(1-inputQuality) }
        let multiplier = Float(pow(2.0, Double(-0.16*adjusted)))
        let floor = Float(pow(2.0, Double(Float(0.16)*2)))
        let order = [12,14,12,14,16,16,20,20,24,24,24][complexity]
        let lookahead = (complexity == 0 || complexity == 2 ? 3 : 5)*rate
        let flat = 3*rate, length = 5*rate+2*lookahead, taper = (length-flat)/2
        let warp = complexity >= 4 ? Float(rate*983)/65536 + 0.01*codingQuality : 0
        let strength = 0.001*predictionGain, bandwidth = 0.94/(1+strength*strength)
        var gains = [Float](), filters = [[Int]]()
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
            var coefficients = SILKPitchAnalysis.predictionCoefficients(reflection)
            if warp != 0 {
                var response = coefficients[order-1]
                for i in (0..<order-1).reversed() { response = -warp*response+coefficients[i] }
                gain *= 1/(1+warp*response)
            }
            expand(&coefficients, chirp: bandwidth)
            limit(&coefficients, warp: warp)
            filters.append(coefficients.map { Int(($0*8192).rounded(.toNearestOrEven)) })
            gains.append(gain*multiplier+floor)
        }
        let b = 1.3/Float(rate)
        var lowShape = 4*(1+0.5*(Float(bandQuality[0])/32768-1))
        lowShape *= Float(activity)/256
        let ar = 1-b-b*lowShape*0.6, ma = -1+b
        let tiltTarget: Float = pitch == nil ? -0.25 : -0.25-0.75*0.35*Float(activity)/256
        let harmonicTarget: Float = pitch.map { (0.3+0.2*(1-(1-codingQuality)*inputQuality))*$0.correlation.squareRoot() } ?? 0
        var smoothed = previousTilt, tilt = [Float]()
        var harmonic = previousHarmonic, harmonicGains = [Float]()
        for _ in 0..<blocks {
            harmonic += 0.4*(harmonicTarget-harmonic)
            harmonicGains.append(harmonic)
            smoothed += 0.4*(tiltTarget-smoothed)
            tilt.append(smoothed)
        }
        let states = [1,1,2,2,2,2,3,3,4,4,4][complexity]
        let lambda = 1.2-0.05*Float(states)-0.2*Float(activity)/256-0.1*inputQuality-0.2*codingQuality
        var shaping = Shaping(arQ13: filters, warpQ16: complexity >= 4 ? rate*983 : 0, tilt: tilt,
                              lfAR: Int((ar*16384).rounded(.toNearestOrEven)), lfMA: Int((ma*16384).rounded(.toNearestOrEven)),
                              lambda: lambda, states: states)
        shaping.harmonic = harmonicGains
        if let pitch {
            for lag in pitch.lags {
                let b = 0.2/Float(rate)+3/Float(lag)
                shaping.voicedAR.append(Int(((1-b-b*lowShape)*16384).rounded(.toNearestOrEven)))
                shaping.voicedMA.append(Int(((-1+b)*16384).rounded(.toNearestOrEven)))
            }
        }
        return Result(gains: gains, codingQuality: codingQuality, snr: snr, shaping: shaping)
    }
}

extension SILKNoiseGains {
    struct Quantized {
        var symbols: [Int]
        var steps: [Float]
        var last: Int

        init(constant index: Int, blocks: Int, conditional: Bool = false) {
            symbols = [conditional ? 4 : index]+Array(repeating: 4, count: blocks-1)
            steps = Array(repeating: Float(SILKNoiseGains.levelQ16(index))/65536, count: blocks)
            last = index
        }

        init() {
            symbols = []; steps = []; last = 0
        }
    }

    static func decode(_ index: Int, absolute: Bool, last: inout Int) -> Int {
        if absolute { last = max(index, last-16) }
        else {
            let delta = index-4, threshold = 8+last
            last = min(63, max(0, last + delta + max(0,delta-threshold)))
        }
        return SILKNoiseGains.levelQ16(last)
    }

    static func levelQ16(_ index: Int) -> Int {
        SILKLinearPrediction.linearGain(2090+((1907825*index) >> 16))
    }

    static func quantize(_ gainsQ16: [Int], previous: Int, conditional: Bool) -> Quantized {
        var result = Quantized(), last = previous
        for (k, gain) in gainsQ16.enumerated() {
            let log = SILKVoiceActivity.logQ7(gain)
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

    static func residualGains(_ analysis: [Float], coefficients: [[Float]], subframe: Int, noise: Result, predictionGainDB: Float? = nil) -> [Int] {
        let order = coefficients[0].count, stride = order+subframe
        let inverseLimit = Float(pow(2.0, Double(0.33*(21-noise.snr)))/Double(subframe))
        let reduction = predictionGainDB.map { 1 - 0.5*Float(1/(1+exp(Double(-0.25*($0-12))))) } ?? 1
        return noise.gains.enumerated().map { k, gain in
            let lpc = coefficients[k/2]
            let power = SILKLinearPrediction.residualEnergy(analysis, start: k*stride+order, count: subframe, coefficients: lpc)
            let energy = Float(Double(gain*gain)*power)
            let reduced = gain*reduction
            let limited = min(32767, (reduced*reduced+energy*inverseLimit).squareRoot())
            return Int(limited*65536)
        }
    }
}
