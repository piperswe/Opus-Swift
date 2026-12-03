#if FixedPoint
// Derived from silk/fixed/pitch_analysis_core_FIX.c. Copyright Skype Limited. See LICENSE.
enum SILKFixedPitchSearch {
    private static func product(_ x: [Int], _ a: Int, _ b: Int, length: Int) -> Int {
        var sum = 0
        for i in 0..<length { sum += x[a+i]*x[b+i] }
        return sum
    }

    private static func candidates(_ decimated: [Int], blocks: Int, complexity: Int, thresholdQ16: Int) -> [Int] {
        var signal = SILKPitchSearch.halfRate(decimated)
        for i in (1..<signal.count).reversed() { signal[i] = Int(Int16(clamping: signal[i]+signal[i-1])) }
        var scores = [Int](repeating: 0, count: 73)
        for k in 0..<blocks/2 {
            let start = 80+40*k, target = 160000+product(signal, start, start, length: 40)
            for lag in 8...72 {
                let base = start-lag
                let cross = product(signal, start, base, length: 40)
                let energy = target+product(signal, base, base, length: 40)
                scores[lag] += SILKLinearPrediction.divide(cross, by: energy, q: 14)
            }
        }
        for lag in 8...72 {
            let sum = blocks == 2 ? scores[lag]*2 : scores[lag]
            scores[lag] = sum+((sum * -lag) >> 12)
        }
        let ranked = (8...72).sorted { scores[$0] == scores[$1] ? $0 < $1 : scores[$0] > scores[$1] }
        let best = scores[ranked[0]]
        guard best >= 3277 else { return [] }
        let threshold = (thresholdQ16*best) >> 16
        return ranked.prefix(4+2*complexity).filter { scores[$0] > threshold }.map { 2*$0 }
    }

    static func search(_ input: [Int], rate: Int, blocks: Int, complexity: Int, previousLag: Int,
                       previousCorrelationQ15: Int, firstThresholdQ16: Int, finalThresholdQ13: Int) -> SILKPitchSearch.Result {
        var samples = Array(input.prefix((20+5*blocks)*rate))
        let (energy, scale) = SILKConcealment.power(samples)
        let shift = (scale+4-UInt32(energy).leadingZeroBitCount) >> 1
        if shift > 0 { samples = samples.map { $0 >> shift } }
        let decimated = rate == 8 ? samples : (rate == 16 ? SILKPitchSearch.halfRate(samples) : SILKPitchSearch.twoThirdsRate(samples))
        let coarse = candidates(decimated, blocks: blocks, complexity: complexity, thresholdQ16: firstThresholdQ16)
        let unvoiced = SILKPitchSearch.Result(lags: .init(repeating: 0, count: blocks))
        guard !coarse.isEmpty else { return unvoiced }
        let centers = Set(coarse.flatMap { ($0-1)...($0+1) }).filter { (16...143).contains($0) }.sorted()
        let needed = Set(coarse.flatMap { ($0-2)...($0+3) }).filter { (14...144).contains($0) }
        var scores = Array(repeating: [Int](repeating: 0, count: 149), count: blocks)
        for k in 0..<blocks {
            let start = 160+40*k, target = 1+product(decimated, start, start, length: 40)
            for lag in needed {
                let base = start-lag, cross = product(decimated, start, base, length: 40)
                if cross > 0 {
                    scores[k][lag] = SILKLinearPrediction.divide(cross, by: target+product(decimated, base, base, length: 40), q: 14)
                }
            }
        }
        var table = blocks == 4 ? SILKTables.CB_lags_stage2 : SILKTables.CB_lags_stage2_10_ms
        let columns = table.count/blocks, count = rate == 8 && complexity > 0 ? columns : 3
        let previous = previousLag*8/rate
        let previousLog = previous > 0 ? SILKVoiceActivity.logQ7(previous) : 0
        var bestScore = Int.min, bestLag = 0, bestContour = 0, correlationQ15 = 0
        for lag in centers {
            var maximum = -1, contour = 0
            for j in 0..<count {
                var sum = 0
                for k in 0..<blocks { sum += scores[k][lag+table[k*columns+j]] }
                if sum > maximum { maximum = sum; contour = j }
            }
            let logLag = SILKVoiceActivity.logQ7(lag)
            var score = maximum-((blocks*1638*logLag) >> 7)
            if previous > 0 {
                let delta = logLag-previousLog, squared = (delta*delta) >> 7
                let bias = (blocks*1638*previousCorrelationQ15) >> 15
                score -= bias*squared/(squared+64)
            }
            if score > bestScore && maximum > blocks*finalThresholdQ13 {
                bestScore = score
                bestLag = lag
                bestContour = contour
                correlationQ15 = (maximum/blocks) << 2
            }
        }
        guard bestLag > 0 else { return unvoiced }
        if rate > 8 {
            table = blocks == 4 ? SILKTables.CB_lags_stage3 : SILKTables.CB_lags_stage3_10_ms
            (bestLag,bestContour) = refine(samples, rate: rate, blocks: blocks, complexity: complexity, lag: bestLag, table: table)
        }
        let lags = (0..<blocks).map { min(18*rate, max(2*rate, bestLag+table[$0*(table.count/blocks)+bestContour])) }
        return SILKPitchSearch.Result(lags: lags, lagIndex: bestLag-2*rate, contour: bestContour, correlation: Float(correlationQ15)/32768)
    }

    private static func refine(_ signal: [Int], rate: Int, blocks: Int, complexity: Int, lag: Int, table: [Int]) -> (Int, Int) {
        let highest = 18*rate-1, center = min(highest, max(2*rate, lag*rate/8))
        let first = max(center-2, 2*rate), last = min(center+2, highest)
        let length = 5*rate, columns = table.count/blocks, count = blocks == 2 ? columns : [16,24,34][complexity]
        let target = 1+product(signal, 20*rate, 20*rate, length: blocks*length)
        let contourBiasQ15 = 1638/center
        var cross = Array(repeating: [Int](repeating: 0, count: highest+16), count: blocks)
        var energies = cross
        for k in 0..<blocks {
            let start = 20*rate+k*length, row = table[k*columns..<k*columns+count]
            for d in first+row.min()!...last+row.max()! {
                cross[k][d] = product(signal, start, start-d, length: length)
                energies[k][d] = product(signal, start-d, start-d, length: length)
            }
        }
        var best = -1, result = (center,0)
        for d in first...last {
            for j in 0..<count where d+SILKTables.CB_lags_stage3[j] <= highest {
                var total = 0, energy = target
                for k in 0..<blocks {
                    let offset = d+table[k*columns+j]
                    total += cross[k][offset]
                    energy += energies[k][offset]
                }
                let correlation = total > 0 ? SILKLinearPrediction.divide(total, by: energy, q: 14) : 0
                let score = (correlation*(32767-j*contourBiasQ15)) >> 16
                if score > best { best = score; result = (d,j) }
            }
        }
        return result
    }
}
#endif
