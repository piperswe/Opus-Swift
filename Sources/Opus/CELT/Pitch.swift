// Pitch search and LPC extrapolation from celt/pitch.c, celt_lpc.c and celt_decoder.c.
// Copyright Xiph.Org Foundation and contributors. See LICENSE.
enum CELTPitch {
    static func predictor(_ samples: [Float], order: Int, window: [Float] = []) -> [Float] {
        var input = samples
        for i in window.indices {
            input[i] *= window[i]; input[input.count-1-i] *= window[i]
        }
        var ac = [Float](repeating: 0,count: order+1)
        for lag in ac.indices {
            // _celt_autocorr sums the shared-length correlations and their tails separately.
            let split = lag+input.count-order
            var sum: Float = 0, tail: Float = 0
            for i in lag..<split { sum += input[i]*input[i-lag] }
            for i in split..<input.count { tail += input[i]*input[i-lag] }
            sum += tail
            if lag == 0 {
                ac[lag] = sum*1.0001
            } else if window.isEmpty {
                let damping = 0.008*Float(lag)
                ac[lag] = sum-sum*damping*damping
            } else {
                let damping: Float = 0.008*0.008
                ac[lag] = sum-sum*damping*Float(lag)*Float(lag)
            }
        }
        var lpc = [Float](repeating: 0,count: order), energy = ac[0]
        guard energy > 1e-10 else { return lpc }
        for i in lpc.indices {
            var sum: Float = 0
            for j in 0..<i { sum += lpc[j]*ac[i-j] }
            let reflection = -(sum+ac[i+1])/energy
            lpc[i] = reflection
            for j in 0..<((i+1)/2) {
                let k = i-1-j, a = lpc[j], b = lpc[k]
                lpc[j] = a+reflection*b
                lpc[k] = b+reflection*a
            }
            energy -= reflection*reflection*energy
            if energy <= 0.001*ac[0] { break }
        }
        return lpc
    }

    static func downsample(_ channels: ArraySlice<[Float]>) -> [Float] {
        let half = (channels.first?.count ?? 0)/2
        var down = [Float](repeating: 0,count: half)
        for x in channels {
            down[0] += 0.25*x[1]+0.5*x[0]
            for i in 1..<half { down[i] += 0.25*x[2*i-1]+0.25*x[2*i+1]+0.5*x[2*i] }
        }
        var a = predictor(down,order: 4), weight: Float = 1
        for i in a.indices { weight *= 0.9; a[i] *= weight }
        let taps = [a[0]+0.8,a[1]+0.8*a[0],a[2]+0.8*a[1],a[3]+0.8*a[2],0.8*a[3]]
        for i in down.indices.reversed() {
            var sum = down[i]
            for j in 0..<min(5,i) { sum += taps[j]*down[i-j-1] }
            down[i] = sum
        }
        return down
    }

    static func period(_ channels: ArraySlice<[CELTSignal]>) -> Int {
        #if FixedPoint
        return CELTFixedPitch.search(CELTFixedPitch.downsample(Array(channels)),origin: 360,length: 664,range: 310)
        #else
        return search(downsample(channels), origin: 360, length: 664, range: 310)
        #endif
    }

    static func search(_ down: [Float], origin: Int, length samples: Int, range: Int) -> Int {
        func best(_ step: Int, near candidates: [Int]) -> (Int,Int,[Float]) {
            let length = samples/step, count = range/step
            var energy = Float(1), correlation = [Float](repeating: 0,count: count)
            var best = [0,1], numerator: [Float] = [-1,-1], denominator: [Float] = [0,0]
            for j in 0..<length { energy += down[j*step]*down[j*step] }
            for i in 0..<count {
                if candidates.isEmpty || candidates.contains(where: { abs(i-2*$0) <= 2 }) {
                    var sum = Float(0)
                    for j in 0..<length { sum += down[origin+j*step]*down[(i+j)*step] }
                    correlation[i] = max(-1,sum)
                    if sum > 0 {
                        let dot = sum*1e-12, score = dot*dot
                        if score*denominator[1] > numerator[1]*energy {
                            var slot = 1
                            if score*denominator[0] > numerator[0]*energy {
                                numerator[1] = numerator[0]; denominator[1] = denominator[0]; best[1] = best[0]
                                slot = 0
                            }
                            numerator[slot] = score; denominator[slot] = energy; best[slot] = i
                        }
                    }
                }
                let head = down[i*step], tail = down[(i+length)*step]
                energy = max(1,energy+(tail*tail-head*head))
            }
            return (best[0],best[1],correlation)
        }
        let coarse = best(2,near: [])
        let (index,_,corr) = best(1,near: [coarse.0,coarse.1])
        var offset = 0
        if index > 0 && index < range-1 {
            let a = corr[index-1], b = corr[index], c = corr[index+1]
            if c-a > 0.7*(b-a) { offset = 1 } else if a-c > 0.7*(b-c) { offset = -1 }
        }
        return 2*(origin-index)+offset
    }

    static func extrapolate(_ history: [Float], period: Int, count: Int, filter: [Float], first: Bool) -> [Float] {
        let length = min(period*2,1024)
        var exc = Array(history.suffix(length))
        for i in exc.indices {
            let base = history.count-length+i
            for j in filter.indices { exc[i] += filter[j]*history[base-j-1] }
        }
        var e1: Float = 1, e2: Float = 1
        for j in 0..<(length/2) {
            let a = exc[length-1-j], b = exc[length/2-1-j]
            e1 += a*a; e2 += b*b
        }
        let decay = min(1,e1/e2).squareRoot()
        var gain = (first ? 1 : Float(0.8))*decay
        var synthesis = Array(history.suffix(filter.count)), original: Float = 0, predicted: Float = 0
        for i in 0..<count {
            let j = i%period
            if i > 0 && j == 0 { gain *= decay }
            var sample = gain*exc[length-period+j]
            for k in filter.indices { sample -= filter[k]*synthesis[synthesis.count-1-k] }
            synthesis.append(sample)
            let input = history[history.count-period+j]
            original += input*input; predicted += sample*sample
        }
        var output = Array(synthesis.dropFirst(filter.count))
        guard original > 0.2*predicted else { return .init(repeating: 0,count: count) }
        if original < predicted {
            let ratio = ((original+1)/(predicted+1)).squareRoot()
            for i in output.indices { output[i] *= i < 120 ? 1-CELTModeTables.window[i]*(1-ratio) : ratio }
        }
        return output
    }
}
