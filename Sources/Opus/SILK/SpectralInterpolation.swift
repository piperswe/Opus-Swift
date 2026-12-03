// Spectral interpolation from silk/float/find_LPC_FLP.c and silk/process_NLSFs.c.
// Copyright 2006-2011 Skype Limited. See LICENSE.
extension SILKLinearPrediction {
    static func interpolate(from old: [Int], to new: [Int], factor: Int) -> [Int] {
        zip(old,new).map { $0 + ((($1-$0)*factor) >> 2) }
    }

    static func residualEnergy(_ input: [Float], start: Int, count: Int, coefficients: [Float]) -> Double {
        var residual = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let pos = start+i
            var prediction = input[pos-1]*coefficients[0]
            for j in 1..<coefficients.count { prediction += input[pos-j-1]*coefficients[j] }
            residual[i] = input[pos]-prediction
        }
        return innerProduct(residual, 0, 0, count)
    }

    static func analyzeSpectrum(_ input: [Float], order: Int, blocks: Int, minimumGain: Float, previous: [Int]) -> (frequencies: [Int], factor: Int) {
        let length = input.count/blocks
        let (full, fullEnergy) = burg(input, order: order, blocks: blocks, minimumInverseGain: minimumGain)
        func frequencies(_ coefficients: [Float]) -> [Int] {
            spectralFrequencies(coefficients.map { Int(($0*65536).rounded(.toNearestOrEven)) })
        }
        if blocks == 4 && previous.count == order {
            let second = Array(input.suffix(2*length))
            let (half, halfEnergy) = burg(second, order: order, blocks: 2, minimumInverseGain: minimumGain)
            let target = frequencies(half)
            var best = fullEnergy-halfEnergy, last = Float.greatestFiniteMagnitude, factor = 4
            for i in (0..<4).reversed() {
                let mixed = interpolate(from: previous, to: target, factor: i)
                let lpc = coefficients(mixed).map { Float($0)/4096 }
                let e0 = residualEnergy(input, start: order, count: length-order, coefficients: lpc)
                let e1 = residualEnergy(input, start: length+order, count: length-order, coefficients: lpc)
                let energy = Float(e0+e1)
                if energy < best { best = energy; factor = i }
                else if energy > last { break }
                last = energy
            }
            if factor != 4 { return (target,factor) }
        }
        return (frequencies(full),4)
    }
}
