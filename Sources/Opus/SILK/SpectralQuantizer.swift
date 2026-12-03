// Port of silk/NLSF_encode.c, NLSF_del_dec_quant.c and NLSF_VQ_weights_laroia.c.
// Copyright 2006–2011 Skype Limited. See LICENSE.
enum SILKSpectralQuantizer {
    private struct Path {
        var indices = SIMD16<Int8>()
        var output = 0
        var cost = 0
    }

    struct Result {
        let first: Int
        let residuals: [Int]
        let frequencies: [Int]
        let cost: Int
    }

    private static func search(_ input: [Int], weights: [Int], prediction: [Int], tables: [Int],
                               rates: [Int], wide: Bool, mu: Int) -> Path {
        let step = wide ? 9830 : 11796, inverse = wide ? 427 : 356
        var paths = [Path()]
        for i in input.indices.reversed() {
            var lower = [Path](), upper = [Path]()
            for path in paths {
                let predicted = (prediction[i]*path.output) >> 8
                let index = max(-10, min(9, (inverse*(input[i]-predicted)) >> 16))
                func candidate(_ symbol: Int) -> Path {
                    let level = symbol*1024 - symbol.signum()*102
                    let output = predicted + ((level*step) >> 16)
                    let diff = input[i]-output
                    let rate = abs(symbol) >= 4 ? 280+43*(abs(symbol)-4) : rates[tables[i]+symbol+4]
                    var next = path
                    next.output = output
                    next.cost += diff*diff*weights[i] + mu*rate
                    next.indices[i] = Int8(symbol)
                    return next
                }
                lower.append(candidate(index))
                upper.append(candidate(index+1))
            }
            if lower.count < 4 {
                paths = lower+upper
                continue
            }
            // Keep each pair's better branch in its original slot. The release
            // replaces the worst winning slot with a losing branch only on strict improvement.
            for j in lower.indices where lower[j].cost > upper[j].cost {
                swap(&lower[j], &upper[j])
            }
            var available = 15, replaceable = 15
            while available != 0 {
                var lowest = Int.max, highest = Int.min, losing = 0, winning = 0
                for j in 0..<4 {
                    if available & (1 << j) != 0 && upper[j].cost < lowest {
                        lowest = upper[j].cost
                        losing = j
                    }
                    if replaceable & (1 << j) != 0 && lower[j].cost > highest {
                        highest = lower[j].cost
                        winning = j
                    }
                }
                if lowest >= highest { break }
                lower[winning] = upper[losing]
                available &= ~(1 << losing)
                replaceable &= ~(1 << winning)
            }
            paths = lower
        }
        return paths.min { $0.cost < $1.cost }!
    }

    static func reconstruct(first: Int, symbols: [Int], prediction: [Int]) -> [Int] {
        typealias T = SILKTables
        let order = symbols.count, wide = order == 16
        let cb = wide ? T.NLSF_CB1_WB_Q8 : T.NLSF_CB1_NB_MB_Q8
        let weights = wide ? T.NLSF_CB1_WB_Wght_Q9 : T.NLSF_CB1_Wght_Q9
        let spacing = wide ? T.NLSF_DELTA_MIN_WB_Q15 : T.NLSF_DELTA_MIN_NB_MB_Q15
        var frequencies = symbols, output = 0
        for i in symbols.indices.reversed() {
            let level = symbols[i]*1024 - symbols[i].signum()*102
            output = ((output*prediction[i]) >> 8) + ((level*(wide ? 9830 : 11796)) >> 16)
            let entry = first*order+i
            frequencies[i] = max(0, min(32767, cb[entry]*128 + (output << 14)/weights[entry]))
        }
        return SILKLinearPrediction.stabilize(frequencies, spacing: spacing)
    }

    private static func frequencyWeights(_ input: [Int]) -> [Int] {
        let bounded = [0]+input+[32768]
        let gaps = zip(bounded.dropFirst(), bounded).map { 131072/max(1, $0-$1) }
        return zip(gaps, gaps.dropFirst()).map { min(32767, $0+$1) }
    }

    static func quantize(_ input: [Int], mu: Int, survivors: Int, signalType: Int, previous: [Int] = [], factor: Int = 4) -> Result {
        typealias T = SILKTables
        let order = input.count, wide = order == 16
        let cb = wide ? T.NLSF_CB1_WB_Q8 : T.NLSF_CB1_NB_MB_Q8
        let cbWeights = wide ? T.NLSF_CB1_WB_Wght_Q9 : T.NLSF_CB1_Wght_Q9
        let spacing = wide ? T.NLSF_DELTA_MIN_WB_Q15 : T.NLSF_DELTA_MIN_NB_MB_Q15
        let selection = wide ? T.NLSF_CB2_SELECT_WB : T.NLSF_CB2_SELECT_NB_MB
        let predictors = wide ? T.NLSF_PRED_WB_Q8 : T.NLSF_PRED_NB_MB_Q8
        let rates = wide ? T.NLSF_CB2_BITS_WB_Q5 : T.NLSF_CB2_BITS_NB_MB_Q5
        let icdf = wide ? T.NLSF_CB1_iCDF_WB : T.NLSF_CB1_iCDF_NB_MB
        var weights = frequencyWeights(input)
        if factor < 4 {
            let mixed = SILKLinearPrediction.interpolate(from: previous, to: input, factor: factor)
            let first = frequencyWeights(mixed), square = (factor*factor) << 11
            for i in weights.indices { weights[i] = (weights[i] >> 1)+((first[i]*square) >> 16) }
        }
        let frequencies = SILKLinearPrediction.stabilize(input, spacing: spacing)
        let errors = (0..<32).map { index -> Int in
            var total = 0, previous = 0
            for i in frequencies.indices.reversed() {
                let k = index*order+i
                let difference = (frequencies[i] - cb[k]*128)*cbWeights[k]
                total += abs(difference - (previous >> 1))
                previous = difference
            }
            return total
        }
        var best: Result?
        for index in errors.indices.sorted(by: { errors[$0] < errors[$1] }).prefix(survivors) {
            var residual = [Int](), adjusted = [Int](), pred = [Int](), tables = [Int]()
            for i in frequencies.indices {
                let k = index*order+i, weight = cbWeights[k]
                residual.append(((frequencies[i]-cb[k]*128)*weight) >> 14)
                adjusted.append(SILKLinearPrediction.divide(weights[i], by: weight*weight, q: 21))
                let selector = selection[k/2] >> ((i & 1)*4)
                pred.append(predictors[i+(selector & 1)*(order-1)])
                tables.append(((selector >> 1) & 7)*9)
            }
            let path = search(residual, weights: adjusted, prediction: pred, tables: tables, rates: rates, wide: wide, mu: mu)
            let k = index + (signalType >> 1)*32
            let probability = (index == 0 ? 256 : icdf[k-1])-icdf[k]
            let cost = path.cost+(1024-SILKVoiceActivity.logQ7(probability))*(mu >> 2)
            if let best, cost >= best.cost { continue }
            let symbols = frequencies.indices.map { Int(path.indices[$0]) }
            best = Result(first: index, residuals: symbols, frequencies: reconstruct(first: index, symbols: symbols, prediction: pred), cost: cost)
        }
        return best!
    }
}
