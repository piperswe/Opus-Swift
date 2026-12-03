#if FixedPoint
// The scalar CELT pitch analysis uses Q12 signal samples and Q15 pitch gains.
enum CELTFixedPitch {
    private typealias F = CELTFixedMath

    private static func fractionalDivide(_ numerator: Int, _ denominator: Int) -> Int {
        let shift = F.integerLog(denominator)-29
        let a = numerator >> shift, b = denominator >> shift
        let reciprocal = (F.reciprocal((b+32768) >> 16)+4) >> 3
        var result = F.q15(reciprocal,a)
        let remainder = ((a+2) >> 2)-((result*b) >> 31)
        result += F.q15(reciprocal,remainder) << 2
        return max(-2147483647,min(2147483647,result << 2))
    }

    static func autocorrelation(_ input: [Int], order: Int) -> (values: [Int], shift: Int) {
        let roughPower = input.reduce(1+(input.count << 7)) { $0+(($1*$1) >> 9) }
        let shift = max(0,(F.integerLog(roughPower)-20)/2)
        let x = shift == 0 ? input : input.map { ($0+(1 << (shift-1))) >> shift }
        var ac = (0...order).map { lag in
            (lag..<x.count).reduce(0) { $0+x[$1]*x[$1-lag] }
        }
        if shift == 0 { ac[0] += 1 }
        let normalShift = F.integerLog(ac[0])-28
        for i in ac.indices { ac[i] >>= normalShift }
        return (ac, 2*shift + normalShift)
    }

    static func predictor(_ input: [Int], order: Int) -> [Int] {
        var ac = autocorrelation(input, order: order).values
        ac[0] += ac[0] >> 13
        for i in 1...order { ac[i] -= F.q15(2*i*i,ac[i]) }

        var lpc = [Int](repeating: 0,count: order), error = ac[0]
        for i in lpc.indices {
            var sum = ac[i+1] >> 6
            for j in 0..<i { sum += (lpc[j]*ac[i-j]) >> 31 }
            let reflection = -fractionalDivide(sum << 6,error)
            lpc[i] = reflection >> 6
            for j in 0..<((i+1)/2) {
                let k = i-1-j, a = lpc[j], b = lpc[k]
                lpc[j] = a+((reflection*b) >> 31)
                lpc[k] = b+((reflection*a) >> 31)
            }
            error -= (((reflection*reflection) >> 31)*error) >> 31
            if error <= ac[0] >> 10 { break }
        }
        for _ in 0..<10 {
            var index = 0
            for i in lpc.indices where abs(lpc[i]) > abs(lpc[index]) { index = i }
            let largest = min(163838,(abs(lpc[index])+4096) >> 13)
            if largest <= 32767 { return lpc.map { ($0+4096) >> 13 } }
            let factor = 65470-((largest-32767) << 14)/((largest*(index+1)) >> 2)
            var chirp = factor
            for i in lpc.indices {
                lpc[i] = (chirp*lpc[i]) >> 16
                chirp += (chirp*(factor-65536)+32768) >> 16
            }
        }
        return [4096]+[Int](repeating: 0,count: order-1)
    }

    static func downsample(_ input: [[Int]]) -> [Int] {
        let peak = input.reduce(1) { peak, channel in channel.reduce(peak) { max($0,abs($1)) } }
        let shift = max(0,F.integerLog(peak)-10)+(input.count == 2 ? 1 : 0)
        var samples = [Int](repeating: 0,count: input[0].count/2)
        for x in input {
            samples[0] += (x[1] >> (shift+2))+(x[0] >> (shift+1))
            for i in 1..<samples.count {
                samples[i] += (x[2*i-1] >> (shift+2))+(x[2*i+1] >> (shift+2))+(x[2*i] >> (shift+1))
            }
        }
        var lpc = predictor(samples,order: 4), weight = 32767
        for i in lpc.indices {
            weight = F.q15(29491,weight)
            lpc[i] = F.q15(lpc[i],weight)
        }
        let taps = [lpc[0]+3277,lpc[1]+F.q15(26214,lpc[0]),lpc[2]+F.q15(26214,lpc[1]),
                    lpc[3]+F.q15(26214,lpc[2]),F.q15(26214,lpc[3])]
        for i in samples.indices.reversed() {
            var sum = samples[i] << 12
            for j in 0..<min(i,5) { sum += taps[j]*samples[i-j-1] }
            samples[i] = Int(Int16(truncatingIfNeeded: (sum+2048) >> 12))
        }
        return samples
    }

    private static func interpolate(_ a: Int, _ b: Int, _ c: Int) -> Int {
        if c-a > F.q15(22938,b-a) { return 1 }
        if a-c > F.q15(22938,b-c) { return -1 }
        return 0
    }

    static func search(_ x: [Int], origin: Int, length: Int, range: Int) -> Int {
        let coarse = (0..<(length/2)).map { x[origin+2*$0] }
        let past = stride(from: 0,to: ((length+range)/2)*2,by: 2).map { x[$0] }
        let peak = max(coarse.reduce(1) { max($0,abs($1)) },past.reduce(1) { max($0,abs($1)) })
        let shift = max(0,F.integerLog(peak)-11)
        func best(_ corr: [Int], _ y: [Int], length: Int, shift: Int) -> [Int] {
            var denominator = [0,0], numerator = [-1,-1], best = [0,1]
            let scale = F.integerLog(max(1,corr.max() ?? 1))-14
            var yy = y.prefix(length).reduce(1) { $0+(($1*$1) >> shift) }
            for i in corr.indices {
                if corr[i] > 0 {
                    let dot = corr[i] >> scale, score = F.q15(dot,dot)
                    if F.q15(score,denominator[1]) > F.q15(numerator[1],yy) {
                        var k = 1
                        if F.q15(score,denominator[0]) > F.q15(numerator[0],yy) {
                            numerator[1] = numerator[0]; denominator[1] = denominator[0]; best[1] = best[0]
                            k = 0
                        }
                        numerator[k] = score; denominator[k] = yy; best[k] = i
                    }
                }
                let tail = y[i+length], head = y[i]
                yy = max(1,yy+((tail*tail) >> shift)-((head*head) >> shift))
            }
            return best
        }
        let y = past.map { $0 >> shift }, current = coarse.map { $0 >> shift }
        let corr = (0..<(range/2)).map { i in
            current.indices.reduce(0) { $0+current[$1]*y[i+$1] }
        }
        let candidates = best(corr,y,length: current.count,shift: 0)
        var fine = [Int](repeating: 0,count: range)
        for i in fine.indices where candidates.contains(where: { abs(i-2*$0) <= 2 }) {
            var dot = 0
            for j in 0..<length { dot += (x[origin+j]*x[i+j]) >> (2*shift) }
            fine[i] = max(-1,dot)
        }
        let index = best(fine,x,length: length,shift: 2*shift+1)[0]
        let offset = index > 0 && index < range-1 ? interpolate(fine[index-1],fine[index],fine[index+1]) : 0
        return 2*(origin-index)+offset
    }

    private static func gain(xy: Int, xx: Int, yy: Int) -> Int {
        guard xy != 0 && xx > 0 && yy > 0 else { return 0 }
        let sx = F.integerLog(xx)-14, sy = F.integerLog(yy)-14
        var shift = sx+sy, power = ((xx >> sx)*(yy >> sy)) >> 14
        if shift & 1 != 0 {
            if power < 32768 { power <<= 1; shift -= 1 }
            else { power >>= 1; shift += 1 }
        }
        return min(32767,F.q15(F.reciprocalRoot(power),xy) >> ((shift >> 1)-1))
    }

    static func periodAndGain(_ x: [Int], count: Int, previousPeriod: Int, previousGain: Int) -> (Int,Int) {
        let base = 512, n = count/2
        let initial = min(511,search(x,origin: base,length: n,range: (1024-45)/2)/2)
        func correlation(_ lag: Int) -> Int {
            (0..<n).reduce(0) { $0+x[base+$1]*x[base+$1-lag] }
        }
        let xx = correlation(0)
        var energy = [xx], yy = xx
        for i in 1...base {
            let tail = x[base-i], head = x[base+n-i]
            yy += tail*tail-head*head
            energy.append(max(0,yy))
        }
        var bestXY = correlation(initial), bestYY = energy[initial], period = initial
        let initialGain = gain(xy: bestXY,xx: xx,yy: bestYY)
        var chosenGain = initialGain
        let second = [0,0,3,2,3,2,5,2,3,2,3,2,5,2,3,2]
        for k in 2...15 {
            let lag = (2*initial+k)/(2*k)
            if lag < 7 { break }
            let other = k == 2 ? (lag+initial > base ? initial : initial+lag) : (2*second[k]*initial+k)/(2*k)
            let xy = (correlation(lag)+correlation(other)) >> 1, yy = (energy[lag]+energy[other]) >> 1
            let g = gain(xy: xy,xx: xx,yy: yy), distance = abs(lag-previousPeriod/2)
            let continuity = distance <= 1 ? previousGain : (distance <= 2 && 5*k*k < initial ? previousGain >> 1 : 0)
            let threshold = lag < 21 ? max(13107,F.q15(27853,initialGain)-continuity)
                                     : max(9830,F.q15(22938,initialGain)-continuity)
            if g > threshold { period = lag; bestXY = xy; bestYY = yy; chosenGain = g }
        }
        let offset = interpolate(correlation(period-1),correlation(period),correlation(period+1))
        bestXY = max(0,bestXY)
        let scale = bestYY <= bestXY ? 32767 : fractionalDivide(bestXY,bestYY+1) >> 16
        return (max(15,2*period+offset),min(scale,chosenGain))
    }

    private static func roundSignal(_ x: Int) -> Int { max(-32767,min(32767,(x+2048) >> 12)) }

    static func lossPredictor(_ history: [Int], window: [Int]) -> [Int] {
        var x = history.suffix(1024).map(roundSignal)
        for i in window.indices {
            x[i] = F.q15(x[i],window[i])
            let j = x.count-1-i
            x[j] = F.q15(x[j],window[i])
        }
        var filter = predictor(x,order: 24)
        while filter.reduce(4096, { $0+abs($1) }) >= 65535 {
            var weight = 32767
            for i in filter.indices {
                weight = F.q15(32440,weight)
                filter[i] = F.q15(filter[i],weight)
            }
        }
        return filter
    }

    static func extrapolate(_ history: [Int], period: Int, count: Int, filter: [Int], window: [Int], first: Bool) -> [Int] {
        let length = min(2*period,1024)
        let decoded = history.suffix(length+filter.count).map(roundSignal)
        var excitation = [Int]()
        excitation.reserveCapacity(length)
        for i in filter.count..<decoded.count {
            var sum = decoded[i] << 12
            for j in filter.indices { sum += filter[j]*decoded[i-1-j] }
            excitation.append(roundSignal(sum))
        }
        let peak = excitation.reduce(1) { max($0,abs($1)) }
        let shift = max(0,2*F.integerLog(peak)-20)
        let half = length/2
        var e1 = 1, e2 = 1
        for i in 0..<half {
            let a = excitation[length-half+i], b = excitation[length-2*half+i]
            e1 += (a*a) >> shift
            e2 += (b*b) >> shift
        }
        let decay = F.squareRoot(fractionalDivide(min(e1,e2) >> 1,e2))
        var attenuation = F.q15(first ? 32767 : 26214,decay)
        var memory = Array(decoded.suffix(filter.count))
        var output = [Int](), original = 0, predicted = 0
        for i in 0..<count {
            let j = i%period
            if j == 0 && i > 0 { attenuation = F.q15(attenuation,decay) }
            var signal = F.q15(attenuation,excitation[length-period+j]) << 12
            for k in filter.indices { signal -= filter[k]*memory[memory.count-1-k] }
            memory.append(roundSignal(signal))
            signal = max(-300000000,min(300000000,signal))
            output.append(signal)
            let a = roundSignal(history[history.count-period+j]), b = roundSignal(signal)
            original += (a*a) >> 10
            predicted += (b*b) >> 10
        }
        guard original > predicted >> 2 else { return .init(repeating: 0,count: count) }
        if original < predicted {
            let ratio = F.squareRoot(fractionalDivide((original >> 1)+1,predicted+1))
            for i in output.indices {
                let gain = i < window.count ? 32767-F.q15(window[i],32767-ratio) : ratio
                output[i] = F.q15(gain,output[i])
            }
        }
        return output
    }
}
#endif
