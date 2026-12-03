// SILK mid/side analysis from stereo_LR_to_MS.c, stereo_find_predictor.c and
// stereo_quant_pred.c. Copyright 2006–2011 Skype Limited. See LICENSE.
struct SILKStereoAnalysis {
    struct Indices {
        var joint = 12
        var coarse = [1,1]
        var fine = [2,2]

        func encode(_ coder: inout RangeEncoder) {
            coder.silkSymbol(joint, SILKTables.stereo_pred_joint_iCDF)
            for n in 0..<2 {
                coder.silkSymbol(coarse[n], SILKTables.uniform3_iCDF)
                coder.silkSymbol(fine[n], SILKTables.uniform5_iCDF)
            }
        }
    }

    var midMemory = [0,0], sideMemory = [0,0], previous = [0,0]
    var amplitude = [0,1,0,1]
    var previousWidth = 0, smoothedWidth = 16384, silentSamples = 0

    mutating func mono(_ samples: [Int]) -> [Int] {
        let extended = midMemory+samples
        midMemory = Array(extended.suffix(2))
        return Array(extended[1...samples.count])
    }

    private mutating func predictor(_ x: [Int], _ y: [Int], offset: Int, smoothing: Int) -> (coefficient: Int, ratio: Int) {
        let a = SILKConcealment.power(x), b = SILKConcealment.power(y)
        let shift = (max(a.shift, b.shift)+1) & ~1
        let norm = max(1, a.value >> (shift-a.shift))
        var residual = b.value >> (shift-b.shift)
        let correlation = zip(x,y).reduce(0) { $0 + (($1.0*$1.1) >> shift) }
        let p = max(-16384, min(16384, SILKLinearPrediction.divide(correlation, by: norm, q: 13)))
        let square = (p*p) >> 16, factor = max(smoothing, abs(square))
        let mid = SILKConcealment.sqrtApprox(norm) << (shift/2)
        amplitude[offset] += ((mid-amplitude[offset])*factor) >> 16
        residual -= ((correlation*p) >> 16) << 4
        residual += ((norm*square) >> 16) << 6
        let side = SILKConcealment.sqrtApprox(residual) << (shift/2)
        amplitude[offset+1] += ((side-amplitude[offset+1])*factor) >> 16
        let ratio = SILKLinearPrediction.divide(amplitude[offset+1], by: max(1,amplitude[offset]), q: 14)
        return (p, max(0,min(32767,ratio)))
    }

    private static func quantize(_ values: inout [Int]) -> Indices {
        let table = SILKTables.stereo_pred_quant_Q13
        var indices = Indices()
        indices.joint = 0
        for n in 0..<2 {
            var best = 0, error = Int.max, level = 0
            search: for i in 0..<(table.count-1) {
                let step = ((table[i+1]-table[i])*6554) >> 16
                for j in 0..<5 {
                    let candidate = table[i]+step*(2*j+1), difference = abs(candidate-values[n])
                    if difference >= error { break search }
                    best = i
                    indices.fine[n] = j
                    level = candidate
                    error = difference
                }
            }
            indices.joint = 5*indices.joint+best/3
            indices.coarse[n] = best%3
            values[n] = level
        }
        values[0] -= values[1]
        return indices
    }

    mutating func convert(_ left: [Int], _ right: [Int], rate: Int, bitrate: Int, activity: Int, toMono: Bool)
        -> (mid: [Int], side: [Int], indices: Indices, midOnly: Bool, rates: [Int]) {
        let n = left.count
        let mid = midMemory + zip(left,right).map { ($0+$1+1) >> 1 }
        let side = sideMemory + zip(left,right).map { Int(Int16(clamping: ($0-$1+1) >> 1)) }
        midMemory = Array(mid.suffix(2))
        sideMemory = Array(side.suffix(2))
        func split(_ input: [Int]) -> ([Int],[Int]) {
            var low = [Int](repeating: 0, count: n), high = low
            for i in 0..<n {
                let center = input[i+1]
                low[i] = (input[i]+2*center+input[i+2]+2) >> 2
                high[i] = Int(Int16(truncatingIfNeeded: center-low[i]))
            }
            return (low,high)
        }
        let (lowMid,highMid) = split(mid), (lowSide,highSide) = split(side)
        let short = n == rate*10
        let smoothing = (activity*activity*(short ? 328 : 655)) >> 16
        let low = predictor(lowMid, lowSide, offset: 0, smoothing: smoothing)
        let high = predictor(highMid, highSide, offset: 2, smoothing: smoothing)
        let fraction = min(65536, high.ratio+3*low.ratio)
        let total = max(1, bitrate-(short ? 1200 : 600)), minimum = 2000+rate*600
        var midRate = SILKLinearPrediction.divide(total, by: 13*65536+3*fraction, q: 19)
        var width = 16384
        if midRate < minimum {
            midRate = minimum
            let divisor = ((65536+3*fraction)*minimum) >> 16
            width = max(0, min(16384, SILKLinearPrediction.divide(2*(total-midRate)-minimum, by: divisor, q: 16)))
        }
        var sideRate = total-midRate
        smoothedWidth += ((width-smoothedWidth)*smoothing) >> 16
        let panned = (fraction*smoothedWidth) >> 16
        var midOnly = false, coefficients = [low.coefficient,high.coefficient]
        let collapse = previousWidth == 0 ? (8*total < 13*minimum || panned < 819) : (8*total < 11*minimum || panned < 328)
        let indices: Indices
        if toMono {
            width = 0
            coefficients = [0,0]
            indices = Self.quantize(&coefficients)
        } else {
            if collapse || smoothedWidth <= 15565 {
                coefficients = coefficients.map { ($0*smoothedWidth) >> 14 }
                width = smoothedWidth
            } else { width = 16384 }
            indices = Self.quantize(&coefficients)
            if collapse {
                if previousWidth == 0 { midRate = total; sideRate = 0; midOnly = true }
                width = 0
                coefficients = [0,0]
            }
        }
        let interpolation = 8*rate
        if midOnly {
            silentSamples += n-interpolation
            if silentSamples < 5*rate { midOnly = false }
            else { silentSamples = 10000 }
        } else { silentSamples = 0 }
        if !midOnly && sideRate < 1 { sideRate = 1; midRate = max(1,total-1) }
        let denominator = 65536/interpolation
        let delta = (0..<2).map { -(((coefficients[$0]-previous[$0])*denominator+32768) >> 16) }
        var p0 = -previous[0], p1 = -previous[1], w = previousWidth << 10
        let dw = (((width-previousWidth)*denominator) >> 16) << 10
        var output = [Int](repeating: 0, count: n)
        for i in 0..<n {
            if i < interpolation { p0 += delta[0]; p1 += delta[1]; w += dw }
            else { p0 = -coefficients[0]; p1 = -coefficients[1]; w = width << 10 }
            let sum = (mid[i]+2*mid[i+1]+mid[i+2]) << 9
            let value = ((w*side[i+1]) >> 16) + ((sum*p0) >> 16) + (((mid[i+1] << 11)*p1) >> 16)
            output[i] = Int(Int16(clamping: (value+128) >> 8))
        }
        previous = coefficients
        previousWidth = width
        return (Array(mid[1...n]), output, indices, midOnly, [midRate,sideRate])
    }
}

extension SILKStereoAnalysis {
    static let storageWords = 13

    var words: [UInt32] {
        var state = midMemory+sideMemory
        state += previous
        state += amplitude
        state += [previousWidth, smoothedWidth, silentSamples]
        return state.map { UInt32(bitPattern: Int32($0)) }
    }

    init(restoring data: UnsafePointer<UInt32>) {
        let values = UnsafeBufferPointer(start: data, count: Self.storageWords).map { Int(Int32(bitPattern: $0)) }
        midMemory = Array(values[0..<2])
        sideMemory = Array(values[2..<4])
        previous = Array(values[4..<6])
        amplitude = Array(values[6..<10])
        previousWidth = values[10]; smoothedWidth = values[11]; silentSamples = values[12]
    }
}
