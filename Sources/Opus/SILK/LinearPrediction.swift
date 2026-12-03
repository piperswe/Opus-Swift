// Port of silk/LPC_inv_pred_gain.c and silk/Inlines.h.
// Copyright 2006–2011 Skype Limited. See LICENSE.

enum SILKLinearPrediction {
    static func linearGain(_ log: Int) -> Int {
        if log < 0 { return 0 }
        if log >= 3967 { return Int(Int32.max) }
        let base = 1 << (log >> 7), fraction = log & 127
        let adjust = fraction+((fraction*(128-fraction) * -174) >> 16)
        return base+(log < 2048 ? (base*adjust) >> 7 : (base >> 7)*adjust)
    }

    // silk_DIV32_varQ, including the signed residual of the first approximation.
    static func divide(_ numerator: Int, by denominator: Int, q: Int) -> Int {
        let ah = UInt32(abs(numerator)).leadingZeroBitCount-1
        let bh = UInt32(abs(denominator)).leadingZeroBitCount-1
        let a = numerator << ah, b = denominator << bh
        let inverse = (Int(Int32.max) >> 2)/(b >> 16)
        let first = (a*inverse) >> 16
        let error = Int(Int32(truncatingIfNeeded: a - (((b*first) >> 32) << 3)))
        let refined = first + ((error*inverse) >> 16)
        return Int(Int32(clamping: refined >> (29+ah-bh-q)))
    }

    /// Reciprocal refinement in the Q domain used by SILK's reflection-coefficient recursion.
    static func reciprocal(_ gain: Int32, outputQ: Int) -> Int32 {
        let headroom = gain.leadingZeroBitCount - 1
        let normal = gain << headroom
        let approximation = (Int32.max >> 2) / (normal >> 16)
        let residual = ((1 << 29) - Int32((Int64(normal) * Int64(approximation)) >> 16)) << 3
        let refined = (approximation << 16) &+ Int32((Int64(residual) * Int64(approximation)) >> 16)
        let shift = 61 - headroom - outputQ
        if shift <= 0 { return Int32(clamping: Int64(refined) << -shift) }
        return refined >> shift
    }

    /// Returns zero for an unstable or excessively high-gain predictor.
    static func inverseGainQ30(_ coefficientsQ12: ArraySlice<Int16>) -> Int32 {
        guard !coefficientsQ12.isEmpty, coefficientsQ12.reduce(0, { $0 + Int($1) }) < 4096 else { return 0 }
        var predictor = coefficientsQ12.map { Int32($0) << 12 }
        var gain: Int32 = 1 << 30
        for k in predictor.indices.reversed() {
            let a = predictor[k]
            guard a >= -16773022 && a <= 16773022 else { return 0 }
            let reflection = -(a << 7)
            let attenuation = (1 << 30) - Int32((Int64(reflection) * Int64(reflection)) >> 32)
            gain = Int32((Int64(gain) * Int64(attenuation)) >> 32) << 2
            guard gain >= 107374 else { return 0 }
            if k == 0 { break }
            let q = 32 - attenuation.leadingZeroBitCount
            let inverse = reciprocal(attenuation, outputQ: q + 30)
            func update(_ left: Int32, _ right: Int32) -> Int32? {
                let product = (Int64(right) * Int64(reflection) + (1 << 30)) >> 31
                let difference = Int32(clamping: Int64(left) - product)
                let rounded = (Int64(difference) * Int64(inverse) + (1 << (q - 1))) >> q
                return Int32(exactly: rounded)
            }
            for i in 0..<((k + 1) >> 1) {
                let j = k - i - 1
                let left = predictor[i], right = predictor[j]
                guard let nextLeft = update(left, right), let nextRight = update(right, left) else { return 0 }
                predictor[i] = nextLeft
                predictor[j] = nextRight
            }
        }
        return gain
    }
}
