#if FixedPoint
// Modified Burg analysis from silk/fixed/burg_modified_FIX.c.
// Copyright 2006-2011 Skype Limited. See LICENSE.
extension SILKLinearPrediction {
    static func fixedBurg(_ input: [Int], order: Int, blocks: Int, minimumGainQ30: Int)
        -> (coefficientsQ16: [Int], energy: Int, energyQ: Int) {
        let length = input.count/blocks
        let energy = input.reduce(0) { $0+$1*$1 }
        let shift = max(-16, min(7, 36-UInt64(energy).leadingZeroBitCount))
        let scaledEnergy = energy >> shift
        let conditioning = (42950*scaledEnergy) >> 32
        var first = [Int](repeating: 0, count: order)
        for s in 0..<blocks {
            let start = s*length
            for lag in 1...order {
                var sum = 0
                for i in start+lag..<start+length { sum += input[i]*input[i-lag] }
                first[lag-1] += sum >> shift
            }
        }
        var last = first, a = [Int](repeating: 0, count: order)
        var forward = [Int](repeating: 0, count: order+1)
        forward[0] = scaledEnergy+conditioning+1
        var backward = forward, inverseGain = 1 << 30
        func word(_ x: Int) -> Int { Int(Int32(truncatingIfNeeded: x)) }
        for n in 0..<order {
            for s in 0..<blocks {
                let left = s*length+n, right = (s+1)*length-n-1
                let x1 = input[left], x2 = input[right]
                if shift > -2 {
                    let w1 = word(-x1 << (16-shift)), w2 = word(-x2 << (16-shift))
                    var t1 = x1 << 9, t2 = x2 << 9
                    for k in 0..<n {
                        let l = input[left-k-1], r = input[right+k+1]
                        first[k] += (w1*l) >> 16
                        last[k] += (w2*r) >> 16
                        t1 += (a[k]*l) >> 16
                        t2 += (a[k]*r) >> 16
                    }
                    t1 = word(-t1 << (7-shift))
                    t2 = word(-t2 << (7-shift))
                    for k in 0...n {
                        forward[k] += (t1*input[left-k]) >> 16
                        backward[k] += (t2*input[right+k]) >> 16
                    }
                } else {
                    let w1 = -x1 << -shift, w2 = -x2 << -shift
                    var t1 = x1 << 17, t2 = x2 << 17
                    for k in 0..<n {
                        let l = input[left-k-1], r = input[right+k+1], tap = (a[k]+128) >> 8
                        first[k] += w1*l
                        last[k] += w2*r
                        t1 += tap*l
                        t2 += tap*r
                    }
                    t1 = word(-t1)
                    t2 = word(-t2)
                    for k in 0...n {
                        forward[k] += (t1*(input[left-k] << (-shift-1))) >> 16
                        backward[k] += (t2*(input[right+k] << (-shift-1))) >> 16
                    }
                }
            }
            var left = first[n], right = last[n]
            var numerator = 0, denominator = backward[0]+forward[0]
            for k in 0..<n {
                let headroom = min(7, UInt32(abs(a[k])).leadingZeroBitCount-1)
                let tap = a[k] << headroom
                func apply(_ x: Int) -> Int { ((x*tap) >> 32) << (7-headroom) }
                left += apply(last[n-k-1])
                right += apply(first[n-k-1])
                numerator += apply(backward[n-k])
                denominator += apply(backward[k+1]+forward[k+1])
            }
            forward[n+1] = left
            backward[n+1] = right
            numerator = word(-2*(numerator+right))
            var reflection = abs(numerator) < denominator ? divide(numerator, by: denominator, q: 31)
                            : (numerator > 0 ? Int(Int32.max) : Int(Int32.min))
            let attenuation = (1 << 30)-((reflection*reflection) >> 32)
            let nextGain = ((inverseGain*attenuation) >> 32) << 2
            let limited = nextGain <= minimumGainQ30
            if limited {
                let target = (1 << 30)-divide(minimumGainQ30, by: inverseGain, q: 30)
                let root = SILKConcealment.sqrtApprox(target)
                reflection = root > 0 ? ((root+target/root) >> 1) << 16 : 0
                if numerator < 0 { reflection = -reflection }
            }
            inverseGain = limited ? minimumGainQ30 : nextGain
            for k in 0..<((n+1)/2) {
                let j = n-k-1, l = a[k], r = a[j]
                a[k] = word(l+(((r*reflection) >> 32) << 1))
                a[j] = word(r+(((l*reflection) >> 32) << 1))
            }
            a[n] = reflection >> 6
            if limited {
                var remaining = scaledEnergy
                for s in 0..<blocks {
                    var preceding = 0
                    for x in input[s*length..<s*length+order] { preceding += x*x }
                    remaining -= preceding >> shift
                }
                return (a.map { -(($0+256) >> 9) }, ((inverseGain*remaining) >> 32) << 2, -shift)
            }
            for k in 0...n+1 {
                let j = n+1-k, l = forward[k], r = backward[j]
                forward[k] = word(l+(((r*reflection) >> 32) << 1))
                backward[j] = word(r+(((l*reflection) >> 32) << 1))
            }
        }
        let taps = a.map { ($0+256) >> 9 }
        var residual = forward[0], power = 65536
        for k in taps.indices {
            residual += (forward[k+1]*taps[k]) >> 16
            power = word(power+((taps[k]*taps[k]) >> 16))
        }
        return (taps.map { -$0 }, residual+((conditioning * -power) >> 16), -shift)
    }
}
#endif
