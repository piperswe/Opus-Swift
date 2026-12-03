#if DeepPLC
// Burg LPC recursion used by the release's dnn/burg.c and dnn/freq.c.
import Foundation

extension LPCNetAnalysis {
    package static func burgCepstrum(_ samples: [Float]) -> [Float] {
        func half(_ pcm: ArraySlice<Float>) -> [Float] {
            let x = zip(pcm.dropFirst(),pcm).map { $0-0.85*$1 }
            let (coefficients, residual) = SILKLinearPrediction.burg(x, order: 16, blocks: 1, minimumInverseGain: 0.001)
            var signal = [ComplexPair](repeating: .zero,count: 320)
            signal[0].x = 1
            for i in 0..<16 { signal[i+1].x = Float(-Double(coefficients[i])*pow(0.995,Double(i+1))) }
            let spectrum = fft.transform(signal)
            var energy = [Float](repeating: 0,count: 18)
            for i in 0..<17 {
                let band = edges[i]..<edges[i+1]
                for k in band {
                    let z = spectrum[k], fraction = Float(k-band.lowerBound)/Float(band.count)
                    let sample = 1/(z.x*z.x+z.y*z.y+1e-9)
                    energy[i] += (1-fraction)*sample
                    energy[i+1] += fraction*sample
                }
            }
            energy[0] *= 2; energy[17] *= 2
            var peak: Float = -2, follow: Float = -2
            for i in energy.indices {
                let value = Float(Double(energy[i])*0.45*Double(residual/50)*Double(1/Float(320*320*320)))
                energy[i] = max(peak-8,follow-2.5,Float(log10(1e-2+Double(value))))
                peak = max(peak,energy[i]); follow = max(follow-2.5,energy[i])
            }
            var out = transform(energy,inverse: false)
            out[0] -= 4
            return out
        }
        let pair = zip(half(samples[..<80]),half(samples[80...]))
        return pair.map { 0.5*($0+$1) }+pair.map { $0-$1 }
    }
}
#endif
