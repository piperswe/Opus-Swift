// Port of silk/float/burg_modified_FLP.c and dnn/burg.c.
// Copyright 2006–2011 Skype Limited. See LICENSE.
extension SILKLinearPrediction {
    /// Each block starts with the preceding `order` samples and may have a separate gain.
    static func burg(_ x: [Float], order: Int, blocks: Int, minimumInverseGain: Float) -> ([Float], Float) {
        let length = x.count / blocks
        func product(_ left: Int, _ right: Int, _ count: Int) -> Double {
            // The scalar release groups four products before adding to the accumulator.
            var sum = 0.0
            var i = 0
            while i + 4 <= count {
                let p0 = Double(x[left+i]) * Double(x[right+i])
                let p1 = Double(x[left+i+1]) * Double(x[right+i+1])
                let p2 = Double(x[left+i+2]) * Double(x[right+i+2])
                let p3 = Double(x[left+i+3]) * Double(x[right+i+3])
                sum += p0 + p1 + p2 + p3
                i += 4
            }
            while i < count {
                sum += Double(x[left+i]) * Double(x[right+i])
                i += 1
            }
            return sum
        }
        let energy = product(0, 0, x.count)
        let conditioning = Double(Float(1e-5)) * energy
        var first = [Double](repeating: 0, count: order)
        for start in stride(from: 0, to: x.count, by: length) {
            for lag in 1...order {
                first[lag-1] += product(start, start+lag, length-lag)
            }
        }
        var last = first
        var forward = [Double](repeating: 0, count: order+1)
        forward[0] = energy + conditioning + Double(Float(1e-9))
        var backward = forward
        var ar = [Double](repeating: 0, count: order)
        var inverseGain = 1.0
        let minimum = Double(minimumInverseGain)
        for i in 0..<order {
            for start in stride(from: 0, to: x.count, by: length) {
                let front = start+i, back = start+length-i-1
                var left = Double(x[front]), right = Double(x[back])
                for k in 0..<i {
                    first[k] -= Double(x[front]*x[front-k-1])
                    last[k] -= Double(x[back]*x[back+k+1])
                    left += Double(x[front-k-1])*ar[k]
                    right += Double(x[back+k+1])*ar[k]
                }
                for k in 0...i {
                    forward[k] -= left * Double(x[front-k])
                    backward[k] -= right * Double(x[back+k])
                }
            }
            var left = first[i], right = last[i]
            for k in 0..<i {
                left += last[i-k-1]*ar[k]
                right += first[i-k-1]*ar[k]
            }
            forward[i+1] = left
            backward[i+1] = right
            var numerator = right, f = forward[0], b = backward[0]
            for k in 0..<i {
                numerator += backward[i-k]*ar[k]
                f += forward[k+1]*ar[k]
                b += backward[k+1]*ar[k]
            }
            var reflection = -2*numerator/(f+b)
            let newGain = inverseGain*(1-reflection*reflection)
            if newGain <= minimum {
                reflection = (numerator > 0 ? -1 : 1) * (1-minimum/inverseGain).squareRoot()
            }
            for k in 0..<((i+1)/2) {
                let j = i-k-1, a = ar[k], b = ar[j]
                ar[k] = a+reflection*b
                ar[j] = b+reflection*a
            }
            ar[i] = reflection
            if newGain <= minimum {
                var residual = energy
                for start in stride(from: 0, to: x.count, by: length) {
                    residual -= product(start, start, order)
                }
                return (ar.map { Float(-$0) }, Float(residual*minimum))
            }
            inverseGain = newGain
            for k in 0...i+1 {
                let old = forward[k]
                forward[k] += reflection*backward[i-k+1]
                backward[i-k+1] += reflection*old
            }
        }
        var residual = forward[0], norm = 1.0
        for k in ar.indices {
            residual += forward[k+1]*ar[k]
            norm += ar[k]*ar[k]
        }
        return (ar.map { Float(-$0) }, Float(residual-conditioning*norm))
    }
}
