#if FixedPoint
// Fixed-point pyramid vector quantization and partition angles from celt/vq.c.
extension CELTFixedMath {
    static func pulseSearch(_ input: [Float], pulses: Int) -> [Int] {
        var x = input.map { abs(Int(($0*16384).rounded())) }
        var counts = [Int](repeating: 0, count: x.count)
        var left = pulses, dot = 0, energy = 0
        if pulses > x.count/2 {
            var sum = x.reduce(0,+)
            if sum <= pulses {
                x = .init(repeating: 0, count: x.count)
                x[0] = 16384
                sum = 16384
            }
            let scale = Int(Int16(truncatingIfNeeded: (pulses*reciprocal(sum)) >> 16))
            for i in x.indices {
                counts[i] = q15(x[i],scale)
                left -= counts[i]
                dot += x[i]*counts[i]
                energy += counts[i]*counts[i]
            }
        }
        if left > x.count+3 {
            counts[0] += left
            left = 0
        }
        for i in 0..<left {
            let shift = 1+integerLog(pulses-left+i+1)
            energy += 1
            var best = 0, numerator = -1, denominator = 0
            for j in x.indices {
                let correlation = (dot+x[j]) >> shift
                let score = q15(correlation,correlation), norm = energy+2*counts[j]
                if denominator*score > numerator*norm {
                    best = j
                    numerator = score
                    denominator = norm
                }
            }
            dot += x[best]
            energy += 2*counts[best]
            counts[best] += 1
        }
        return zip(input,counts).map { $0 < 0 ? -$1 : $1 }
    }

    static func partitionAngle(_ left: [Float], _ right: [Float], stereo: Bool) -> Int {
        var midEnergy = 1, sideEnergy = 1
        for i in left.indices {
            let l = Int((left[i]*16384).rounded()), r = Int((right[i]*16384).rounded())
            let mid = stereo ? (l >> 1)+(r >> 1) : l
            let side = stereo ? (l >> 1)-(r >> 1) : r
            midEnergy += mid*mid
            sideEnergy += side*side
        }
        let mid = squareRoot(Int(Int32(truncatingIfNeeded: midEnergy)))
        let side = squareRoot(Int(Int32(truncatingIfNeeded: sideEnergy)))
        let maximum = max(mid,side)
        let argument = maximum > 0 ? min(32767, ((min(mid,side) << 15)*reciprocal(maximum)) >> 31) : 0
        let poly = 32767+p15(argument,-21+p15(argument,-11943+p15(4936,argument)))
        let angle = p15(argument,poly) >> 1
        return q15(20861,side < mid ? angle : 25736-angle)
    }
}
#endif
