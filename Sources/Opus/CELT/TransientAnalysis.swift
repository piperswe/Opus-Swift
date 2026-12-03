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
        return rise/Float(channels*(end-first)) > 1
    }

    static func measure(_ input: [[Float]], weak: Bool) -> (transient: Bool, estimate: Float, channel: Int, weakTransient: Bool) {
        let decay: Float = weak ? 0.03125 : 0.0625
        var metric = 0, selected = 0
        for (index,channel) in input.enumerated() {
            let half = channel.count/2
            guard half > 17 else { continue }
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
            if score > metric { metric = score; selected = index }
        }
        let peak = min(163,max(0,Float(27*metric).squareRoot()-42))
        return (metric > 200 && (!weak || metric >= 600),max(0,0.0069*peak-0.139).squareRoot(),selected,weak && metric > 200 && metric < 600)
    }
}
