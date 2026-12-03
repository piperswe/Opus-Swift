#if DeepPLC
// Burg LPC recursion used by the release's dnn/burg.c and dnn/freq.c.
import Foundation

extension LPCNetAnalysis {
    package static func burgCepstrum(_ samples: [Float]) -> [Float] {
        func half(_ pcm: ArraySlice<Float>) -> [Float] {
            let x = zip(pcm.dropFirst(),pcm).map { $0-0.85*$1 }
            let (coefficients, residual) = burg(x)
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

    private static func burg(_ x: [Float]) -> ([Float],Float) {
        let n = x.count, order = 16
        let energy = x.reduce(0.0) { $0 + Double($1)*Double($1) }
        var first = (1...order).map { lag in
            (lag..<n).reduce(0.0) { $0+Double(x[$1])*Double(x[$1-lag]) }
        }
        var last = first, forward = [Double](repeating: 0,count: order+1), backward = forward
        var ar = [Double](repeating: 0,count: order), inverseGain = 1.0, limited = false
        forward[0] = energy+Double(Float(1e-5))*energy+Double(Float(1e-9))
        backward[0] = forward[0]
        for i in 0..<order {
            var left = Double(x[i]), right = Double(x[n-i-1])
            for k in 0..<i {
                first[k] -= Double(x[i]*x[i-k-1])
                last[k] -= Double(x[n-i-1]*x[n-i+k])
                left += Double(x[i-k-1])*ar[k]
                right += Double(x[n-i+k])*ar[k]
            }
            for k in 0...i {
                forward[k] -= left*Double(x[i-k])
                backward[k] -= right*Double(x[n-i+k-1])
            }
            left = first[i]; right = last[i]
            for k in 0..<i {
                left += last[i-k-1]*ar[k]
                right += first[i-k-1]*ar[k]
            }
            forward[i+1] = left; backward[i+1] = right
            var numerator = right, f = forward[0], b = backward[0]
            for k in 0..<i {
                numerator += backward[i-k]*ar[k]
                f += forward[k+1]*ar[k]; b += backward[k+1]*ar[k]
            }
            var reflection = -2*numerator/(f+b)
            let newGain = inverseGain*(1-reflection*reflection)
            let minimum = Double(Float(0.001))
            if newGain <= minimum {
                reflection = (numerator > 0 ? -1 : 1)*sqrt(1-minimum/inverseGain)
                inverseGain = minimum; limited = true
            } else { inverseGain = newGain }
            for k in 0..<(i+1)/2 {
                let j = i-k-1, a = ar[k], b = ar[j]
                ar[k] = a+reflection*b; ar[j] = b+reflection*a
            }
            ar[i] = reflection
            if limited { break }
            for k in 0...i+1 {
                let old = forward[k]
                forward[k] += reflection*backward[i-k+1]
                backward[i-k+1] += reflection*old
            }
        }
        let residual: Double
        if limited {
            residual = (energy-x.prefix(order).reduce(0.0) { $0+Double($1)*Double($1) })*inverseGain
        } else {
            let e = zip(forward.dropFirst(),ar).reduce(forward[0]) { $0+$1.0*$1.1 }
            residual = e-Double(Float(1e-5))*energy*ar.reduce(1.0) { $0+$1*$1 }
        }
        return (ar.map { Float(-$0) },max(0,Float(residual)))
    }
}
#endif
