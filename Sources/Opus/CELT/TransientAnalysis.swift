// CELT forward and backward masking detector from celt/celt_encoder.c.
import Foundation

enum CELTTransientAnalysis {
    private static let inverse = [
        255, 255, 156, 110, 86, 70, 59, 51, 45, 40, 37, 33, 31, 28, 26, 25,
        23, 22, 21, 20, 19, 18, 17, 16, 16, 15, 15, 14, 13, 13, 12, 12,
        12, 12, 11, 11, 11, 10, 10, 10, 9, 9, 9, 9, 9, 9, 8, 8,
        8, 8, 8, 7, 7, 7, 7, 7, 7, 6, 6, 6, 6, 6, 6, 6,
        6, 6, 6, 6, 6, 6, 6, 6, 6, 5, 5, 5, 5, 5, 5, 5,
        5, 5, 5, 5, 5, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4,
        4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 3, 3,
        3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 2,
    ]
    static func spectralOnset(current: [Float], previous: [Float], bands: Range<Int>, stride: Int, channels: Int) -> Bool {
        let first = max(2,bands.lowerBound), end = bands.upperBound-1
        guard end > first else { return false }
        var spread = [Float](repeating: 0,count: bands.upperBound)
        for i in bands {
            var level = previous[i]
            if channels == 2 { level = max(level,previous[stride+i]) }
            spread[i] = i == bands.lowerBound ? level : max(level,spread[i-1]-1)
        }
        for i in bands.dropLast().reversed() { spread[i] = max(spread[i],spread[i+1]-1) }
        var rise: Float = 0
        for ch in 0..<channels {
            for i in first..<end { rise += max(0,current[ch*stride+i]-max(0,spread[i])) }
        }
        #if FixedPoint
        return Int(rise*1024)/(channels*(end-first)) > 1024
        #else
        return rise/Float(channels*(end-first)) > 1
        #endif
    }

    static func measure(_ input: [[Float]], weak: Bool) -> (transient: Bool, estimate: Float, channel: Int, weakTransient: Bool) {
        var metric = 0, selected = 0
        for (index,channel) in input.enumerated() {
            let half = channel.count/2
            guard half > 17 else { continue }
            #if FixedPoint
            let score = fixedMaskMetric(channel, half: half, weak: weak)
            #else
            let decay: Float = weak ? 0.03125 : 0.0625
            var tmp = [Float](repeating: 0,count: channel.count), a: Float = 0, b: Float = 0
            for i in channel.indices {
                let x = channel[i], old = a
                tmp[i] = i < 12 ? 0 : x+a
                a = a-x+0.5*b; b = x-old
            }
            var mean: Float = 0, peak: Float = 0
            a = 0
            for i in 0..<half {
                let x = tmp[2*i], y = tmp[2*i+1], power = x*x+y*y
                mean += power
                a = power+(1-decay)*a
                tmp[i] = decay*a
            }
            a = 0
            for i in (0..<half).reversed() {
                a = tmp[i]+0.875*a; tmp[i] = 0.125*a; peak = max(peak,tmp[i])
            }
            let norm = Float(half)/(1e-15+(mean*peak*0.5*Float(half)).squareRoot())
            var sum = 0
            for i in stride(from: 12,to: half-5,by: 4) {
                sum += inverse[Int(min(127,max(0,64*norm*(tmp[i]+1e-15))))]
            }
            let score = 256*sum/(6*(half-17))
            #endif
            if score > metric { metric = score; selected = index }
        }
        #if FixedPoint
        let peak = min(163, max(0, CELTFixedMath.squareRoot(27*metric)-42))
        let estimateQ14 = CELTFixedMath.squareRoot(((113 * peak) << 14) - 37_312_528)
        let estimate = Float(estimateQ14)/16384
        #else
        let peak = min(163,max(0,Float(27*metric).squareRoot()-42))
        let estimate = max(0,0.0069*peak-0.139).squareRoot()
        #endif
        return (metric > 200 && (!weak || metric >= 600),estimate,selected,weak && metric > 200 && metric < 600)
    }

    #if FixedPoint
    private static func fixedMaskMetric(_ signal: [Float], half: Int, weak: Bool) -> Int {
        var samples = [Int](repeating: 0, count: signal.count)
        var mem0 = 0, mem1 = 0, largest = 1
        for i in signal.indices {
            let x = CELTGeometry.signalQ12(signal[i]) >> 12
            let y = mem0+x
            mem0 = mem1+y-2*x
            mem1 = x-(y >> 1)
            if i >= 12 {
                samples[i] = min(32767, max(-32767, (y+2) >> 2))
                largest = max(largest, abs(samples[i]))
            }
        }

        let shift = 14-CELTFixedMath.integerLog(largest)
        let forwardShift = weak ? 5 : 4
        let rounding = 1 << (forwardShift-1)
        var energy = 0, mask = 0
        for i in 0..<half {
            let x = samples[2*i] << shift, y = samples[2*i+1] << shift
            let power = (x*x+y*y+32768) >> 16
            energy += power
            mask += (power-mask+rounding) >> forwardShift
            samples[i] = mask
        }
        mask = 0
        var peak = 0
        for i in (0..<half).reversed() {
            mask += (samples[i]-mask+4) >> 3
            samples[i] = mask
            peak = max(peak, mask)
        }

        let mean = CELTFixedMath.squareRoot(energy) * CELTFixedMath.squareRoot(peak*(half >> 1))
        let norm = (half << 20)/(1+(mean >> 1))
        var sum = 0
        for i in stride(from: 12, to: half-5, by: 4) {
            sum += inverse[min(127, ((samples[i]+1)*norm) >> 15)]
        }
        return 256*sum/(6*(half-17))
    }
    #endif
}
