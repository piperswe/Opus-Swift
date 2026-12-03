// Linear prediction from silk/float/find_pitch_lags_FLP.c and the unvoiced
// quantizer offset from noise_shape_analysis_FLP.c. Copyright Skype Limited. See LICENSE.
import Foundation

enum SILKPitchAnalysis {
    static func sineWindow(_ samples: inout [Float], start: Int, length: Int, rising: Bool) {
        let frequency = Float(3.1415926536)/Float(length+1)
        let coefficient = 2 - frequency*frequency
        var s0: Float = rising ? 0 : 1, s1 = rising ? frequency : 0.5*coefficient
        for i in stride(from: start, to: start+length, by: 4) {
            samples[i] = samples[i]*0.5*(s0+s1)
            samples[i+1] *= s1
            s0 = coefficient*s1-s0
            samples[i+2] = samples[i+2]*0.5*(s1+s0)
            samples[i+3] *= s0
            s1 = coefficient*s0-s1
        }
    }

    static func reflectionCoefficients(_ correlation: [Float]) -> ([Float], Float) {
        let order = correlation.count-1
        var forward = correlation.map(Double.init), backward = forward
        var reflection = [Float]()
        for k in 0..<order {
            let coefficient = -forward[k+1]/max(backward[0], 1e-9)
            reflection.append(Float(coefficient))
            for i in 0..<order-k {
                let left = forward[i+k+1], right = backward[i]
                forward[i+k+1] = left+right*coefficient
                backward[i] = right+left*coefficient
            }
        }
        return (reflection, Float(backward[0]))
    }

    static func predictionCoefficients(_ reflection: [Float]) -> [Float] {
        var coefficients = [Float]()
        for (k, rc) in reflection.enumerated() {
            for i in 0..<((k+1)/2) {
                let j = k-i-1, left = coefficients[i], right = coefficients[j]
                coefficients[i] = left+right*rc
                coefficients[j] = right+left*rc
            }
            coefficients.append(-rc)
        }
        return coefficients
    }

    static func filter(_ samples: [Float], rate: Int, complexity: Int) -> (gain: Float, residual: [Float]) {
        let order = min(rate == 16 ? 16 : 10, [6,8,6,8,10,10,12,12,16,16,16][complexity])
        let taper = 2*rate
        var window = Array(samples.dropFirst(18*rate))
        sineWindow(&window, start: 0, length: taper, rising: true)
        sineWindow(&window, start: window.count-taper, length: taper, rising: false)
        var correlation = (0...order).map { Float(SILKLinearPrediction.innerProduct(window, 0, $0, window.count-$0)) }
        correlation[0] += correlation[0]*0.001+1
        let (reflection, energy) = reflectionCoefficients(correlation)
        var coefficients = predictionCoefficients(reflection)
        var chirp: Float = 0.99
        for k in coefficients.indices {
            coefficients[k] *= chirp
            chirp *= 0.99
        }
        var residual = [Float](repeating: 0, count: samples.count)
        for i in order..<samples.count {
            var prediction = samples[i-1]*coefficients[0]
            for k in 1..<order { prediction += samples[i-k-1]*coefficients[k] }
            residual[i] = samples[i]-prediction
        }
        return (correlation[0]/max(1, energy), residual)
    }

    static func unvoicedOffset(_ residual: [Float], rate: Int) -> Int {
        let length = 2*rate, start = 20*rate, segments = (residual.count-start-length)/length
        var previous: Float = 0, variation: Float = 0
        for i in 0..<segments {
            let position = start+i*length
            let energy = Float(length)+Float(SILKLinearPrediction.innerProduct(residual, position, position, length))
            let log = Float(3.32192809488736*log10(Double(energy)))
            if i > 0 { variation += abs(log-previous) }
            previous = log
        }
        return variation > 0.6*Float(segments-1) ? 0 : 1
    }
}
