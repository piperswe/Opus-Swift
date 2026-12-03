// Pitch estimator from silk/float/pitch_analysis_core_FLP.c and silk/resampler_down2*.c.
// Copyright 2006-2011 Skype Limited. See LICENSE.
import Foundation

enum SILKPitchSearch {
    struct Result {
        var lags: [Int]
        var lagIndex = 0, contour = 0
        var correlation: Float = 0
    }

    private static func halfRate(_ input: [Int]) -> [Int] {
        var even = 0, odd = 0
        return stride(from: 0, to: input.count, by: 2).map { i in
            let a = input[i] << 10, b = input[i+1] << 10
            let x = ((a-even)*39809) >> 16
            let y = ((b-odd)*9872) >> 16
            let output = even+odd+x+y
            even = a+x
            odd = b+y
            return Int(Int16(clamping: (output+1024) >> 11))
        }
    }

    private static func twoThirdsRate(_ input: [Int]) -> [Int] {
        var a = 0, b = 0, filtered = [0,0,0,0]
        for sample in input {
            let value = a+(sample << 8)
            filtered.append(value)
            a = b+((value * -2797) >> 14)
            b = (value * -6507) >> 14
        }
        var output = [Int]()
        for i in stride(from: 0, to: input.count, by: 3) {
            for (offset, taps) in [[4697,10739,8276,1567],[1567,8276,10739,4697]].enumerated() {
                var sum = 0
                for k in taps.indices { sum += (filtered[i+offset+k]*taps[k]) >> 16 }
                output.append(Int(Int16(clamping: (sum+32) >> 6)))
            }
        }
        return output
    }

    private static func correlation(_ samples: [Float], at start: Int, lag: Int, length: Int) -> Float {
        var value: Float = 0
        for i in start..<start+length { value += samples[i]*samples[i-lag] }
        return value
    }

    private static func candidates(_ decimated: [Int], blocks: Int, complexity: Int, threshold: Float) -> [Int] {
        var signal = halfRate(decimated).map(Float.init)
        for i in (1..<signal.count).reversed() { signal[i] = max(-32768,min(32767,signal[i]+signal[i-1])) }
        var scores = [Float](repeating: 0, count: 73)
        for k in 0..<blocks/2 {
            let start = 80+k*40
            let energy = 160000+SILKLinearPrediction.innerProduct(signal,start,start,40)
            for lag in 8...72 {
                let cross = correlation(signal, at: start, lag: lag, length: 40)
                let norm = energy+SILKLinearPrediction.innerProduct(signal,start-lag,start-lag,40)
                scores[lag] += Float(2*Double(cross)/norm)
            }
        }
        for lag in 8...72 { scores[lag] -= scores[lag]*Float(lag)/4096 }
        let order = (8...72).sorted { scores[$0] == scores[$1] ? $0 < $1 : scores[$0] > scores[$1] }
        let maximum = scores[order[0]]
        if maximum < 0.2 { return [] }
        return order.prefix(4+2*complexity).filter { scores[$0] > threshold*maximum }.map { $0*2 }
    }

    static func search(_ signal: [Float], rate: Int, blocks: Int, complexity: Int,
                       previousLag: Int, previousCorrelation: Float, firstThreshold: Float, finalThreshold: Float) -> Result {
        let samples = signal.prefix((20+blocks*5)*rate).map { Int(Int16(clamping: Int($0.rounded(.toNearestOrEven)))) }
        let decimated = rate == 8 ? samples : (rate == 16 ? halfRate(samples) : twoThirdsRate(samples))
        let coarse = candidates(decimated, blocks: blocks, complexity: complexity, threshold: firstThreshold)
        let unvoiced = Result(lags: .init(repeating: 0,count: blocks))
        if coarse.isEmpty { return unvoiced }
        let centers = Set(coarse.flatMap { [$0-1,$0,$0+1] }).filter { (16...143).contains($0) }.sorted()
        let needed = Set(coarse.flatMap { ($0-2)...($0+3) }).filter { (14...144).contains($0) }
        let at8k = rate == 8 ? signal : decimated.map(Float.init)
        var scores = Array(repeating: [Float](repeating: 0,count: 149),count: blocks)
        for k in 0..<blocks {
            let start = 160+k*40
            let norm = SILKLinearPrediction.innerProduct(at8k,start,start,40)+1
            for lag in needed {
                let basis = start-lag
                let cross = SILKLinearPrediction.innerProduct(at8k,basis,start,40)
                if cross > 0 {
                    let energy = SILKLinearPrediction.innerProduct(at8k,basis,basis,40)
                    scores[k][lag] = Float(2*cross/(norm+energy))
                }
            }
        }
        let narrowTable = blocks == 4 ? SILKTables.CB_lags_stage2 : SILKTables.CB_lags_stage2_10_ms
        let columns = narrowTable.count/blocks
        let count = rate == 8 && complexity > 0 ? columns : 3
        let previous = previousLag*8/rate
        let previousLog = previous > 0 ? Float(3.32192809488736*log10(Double(previous))) : 0
        var bestLag = 0, bestContour = 0
        var bestScore: Float = -1000, bestCorrelation: Float = 0
        for lag in centers {
            var maximum: Float = -1000, contour = 0
            for j in 0..<count {
                var sum: Float = 0
                for k in 0..<blocks { sum += scores[k][lag+narrowTable[k*columns+j]] }
                if sum > maximum { maximum = sum; contour = j }
            }
            let logLag = Float(3.32192809488736*log10(Double(lag)))
            var score = maximum-0.2*Float(blocks)*logLag
            if previous > 0 {
                let delta = (logLag-previousLog)*(logLag-previousLog)
                score -= 0.2*Float(blocks)*previousCorrelation*delta/(delta+0.5)
            }
            if score > bestScore && maximum > Float(blocks)*finalThreshold {
                bestScore = score
                bestLag = lag
                bestContour = contour
                bestCorrelation = maximum/Float(blocks)
            }
        }
        if bestLag == 0 { return unvoiced }
        var table = narrowTable
        if rate > 8 {
            table = blocks == 4 ? SILKTables.CB_lags_stage3 : SILKTables.CB_lags_stage3_10_ms
            (bestLag,bestContour) = refine(signal, rate: rate, blocks: blocks, complexity: complexity, lag: bestLag, table: table)
        }
        let lags = (0..<blocks).map { k in min(18*rate,max(2*rate,bestLag+table[k*(table.count/blocks)+bestContour])) }
        return Result(lags: lags, lagIndex: bestLag-2*rate, contour: bestContour, correlation: bestCorrelation)
    }

    private static func refine(_ signal: [Float], rate: Int, blocks: Int, complexity: Int, lag: Int, table: [Int]) -> (Int,Int) {
        let highest = 18*rate-1, center = min(highest,max(2*rate,(lag*rate+4)/8))
        let first = max(center-2,2*rate), last = min(center+2,highest)
        let length = 5*rate, columns = table.count/blocks
        let count = blocks == 2 ? columns : [16,24,34][complexity]
        let targetEnergy = SILKLinearPrediction.innerProduct(signal,20*rate,20*rate,blocks*length)+1
        var cross = Array(repeating: [Float](repeating: 0,count: highest+16),count: blocks)
        var energies = cross
        for k in 0..<blocks {
            let start = 20*rate+k*length
            let row = table[k*columns..<k*columns+count]
            for d in first+row.min()!...last+row.max()! {
                cross[k][d] = correlation(signal,at: start,lag: d,length: length)
                energies[k][d] = Float(SILKLinearPrediction.innerProduct(signal,start-d,start-d,length)+0.001)
            }
        }
        var best: Float = -1000
        var result = (center,0)
        for d in first...last {
            for j in 0..<count where d+SILKTables.CB_lags_stage3[j] <= highest {
                var total = 0.0, energy = targetEnergy
                for k in 0..<blocks {
                    let offset = d+table[k*columns+j]
                    total += Double(cross[k][offset])
                    energy += Double(energies[k][offset])
                }
                let score = max(0,Float(2*total/energy))*(1-(0.05/Float(center))*Float(j))
                if score > best { best = score; result = (d,j) }
            }
        }
        return result
    }
}
