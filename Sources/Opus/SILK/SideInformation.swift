// Derived from silk/decode_indices.c, decode_pulses.c, shell_coder.c,
// code_signs.c and NLSF_decode.c. Copyright 2006-2011 Skype Limited. See LICENSE.

extension RangeDecoder {
    mutating func silkSymbol(_ table: [Int], offset: Int = 0) -> Int {
        decodeSymbol(icdf: table, offset: offset)
    }
}

struct SILKFrame {
    typealias T = SILKTables
    let type: Int, offset: Int
    let gains: [Int], frequencies: [Int]
    var interpolation: Int
    var pitch: [Int] = [], ltp: [[Int]] = [], scale = 0
    let seed: Int
    let pulses: [Int]

    enum Coding { case independent, conditional, withoutScaling }

    init(coder: inout RangeDecoder, rate: Int, subframes: Int, active: Bool, coding: Coding,
         previousType: inout Int, previousLag: inout Int) {
        let symbol = active ? 2 + coder.silkSymbol(T.type_offset_VAD_iCDF) : coder.silkSymbol(T.type_offset_no_VAD_iCDF)
        type = symbol >> 1
        offset = symbol & 1
        var gain = coding == .conditional ? coder.silkSymbol(T.delta_gain_iCDF) :
            (coder.silkSymbol(T.gain_iCDF, offset: type * 8) * 8 + coder.silkSymbol(T.uniform8_iCDF))
        var indices = [gain]
        for _ in 1..<subframes {
            gain = coder.silkSymbol(T.delta_gain_iCDF)
            indices.append(gain)
        }
        gains = indices
        let wide = rate == 16, order = wide ? 16 : 10
        let first = coder.silkSymbol(wide ? T.NLSF_CB1_iCDF_WB : T.NLSF_CB1_iCDF_NB_MB, offset: (type >> 1) * 32)
        let selection = wide ? T.NLSF_CB2_SELECT_WB : T.NLSF_CB2_SELECT_NB_MB
        let table = wide ? T.NLSF_CB2_iCDF_WB : T.NLSF_CB2_iCDF_NB_MB
        let predictors = wide ? T.NLSF_PRED_WB_Q8 : T.NLSF_PRED_NB_MB_Q8
        var residual = [Int](), pred = [Int]()
        for i in 0..<order {
            let selector = selection[(first*order+i)/2] >> ((i & 1)*4)
            pred.append(predictors[i + (selector & 1)*(order-1)])
            var index = coder.silkSymbol(table, offset: ((selector >> 1) & 7)*9)
            if index == 0 { index -= coder.silkSymbol(T.NLSF_EXT_iCDF) }
            else if index == 8 { index += coder.silkSymbol(T.NLSF_EXT_iCDF) }
            residual.append(index - 4)
        }
        let cb = wide ? T.NLSF_CB1_WB_Q8 : T.NLSF_CB1_NB_MB_Q8
        let weights = wide ? T.NLSF_CB1_WB_Wght_Q9 : T.NLSF_CB1_Wght_Q9
        var output = 0
        for i in residual.indices.reversed() {
            let q = residual[i] * 1024 - residual[i].signum()*102
            output = ((output*pred[i]) >> 8) + ((q * (wide ? 9830 : 11796)) >> 16)
            let k = first*order+i
            residual[i] = max(0, min(32767, cb[k]*128 + (output << 14)/weights[k]))
        }
        frequencies = SILKLinearPrediction.stabilize(residual, spacing: wide ? T.NLSF_DELTA_MIN_WB_Q15 : T.NLSF_DELTA_MIN_NB_MB_Q15)
        interpolation = subframes == 4 ? coder.silkSymbol(T.NLSF_interpolation_factor_iCDF) : 4
        if type == 2 {
            let delta = coding == .conditional && previousType == 2 ? coder.silkSymbol(T.pitch_delta_iCDF) : 0
            let low = rate == 16 ? T.uniform8_iCDF : (wide || rate == 12 ? T.uniform6_iCDF : T.uniform4_iCDF)
            let lag = delta == 0 ? coder.silkSymbol(T.pitch_lag_iCDF)*(rate/2) + coder.silkSymbol(low) : previousLag + delta - 9
            previousLag = lag
            let contourTable = rate == 8 ? (subframes == 4 ? T.pitch_contour_NB_iCDF : T.pitch_contour_10_ms_NB_iCDF)
                : (subframes == 4 ? T.pitch_contour_iCDF : T.pitch_contour_10_ms_iCDF)
            let contours = rate == 8 ? (subframes == 4 ? T.CB_lags_stage2 : T.CB_lags_stage2_10_ms)
                : (subframes == 4 ? T.CB_lags_stage3 : T.CB_lags_stage3_10_ms)
            let contour = coder.silkSymbol(contourTable)
            pitch = (0..<subframes).map { max(2*rate, min(18*rate, 2*rate+lag+contours[$0*contourTable.count+contour])) }
            let period = coder.silkSymbol(T.LTP_per_index_iCDF)
            let gainTable = [T.LTP_gain_iCDF_0, T.LTP_gain_iCDF_1, T.LTP_gain_iCDF_2][period]
            let vq = [T.LTP_gain_vq_0, T.LTP_gain_vq_1, T.LTP_gain_vq_2][period]
            for _ in 0..<subframes {
                let base = 5 * coder.silkSymbol(gainTable)
                ltp.append(vq[base..<base+5].map { $0 << 7 })
            }
            scale = T.LTPScales_table_Q14[coding == .independent ? coder.silkSymbol(T.LTPscale_iCDF) : 0]
        }
        previousType = type
        seed = coder.silkSymbol(T.uniform4_iCDF)
        pulses = Self.excitation(coder: &coder, count: rate * 5 * subframes, type: type, offset: offset)
    }

    private static func excitation(coder: inout RangeDecoder, count: Int, type: Int, offset: Int) -> [Int] {
        let level = coder.silkSymbol(T.rate_levels_iCDF, offset: (type >> 1)*9)
        let blocks = (count+15)/16
        var totals = [Int](), shifts = [Int]()
        for _ in 0..<blocks {
            var total = coder.silkSymbol(T.pulses_per_block_iCDF, offset: level*18)
            var shift = 0
            while total == 17 {
                shift += 1
                total = coder.silkSymbol(T.pulses_per_block_iCDF, offset: 9*18 + (shift == 10 ? 1 : 0))
            }
            totals.append(total)
            shifts.append(shift)
        }
        let tables = [T.shell_code_table0, T.shell_code_table1, T.shell_code_table2, T.shell_code_table3]
        var pulses = [Int](repeating: 0, count: blocks*16)
        func split(_ total: Int, at i: Int, depth: Int) {
            if depth == 0 { pulses[i] = total; return }
            guard total > 0 else { return }
            let left = coder.silkSymbol(tables[depth-1], offset: T.shell_code_table_offsets[total])
            split(left, at: i, depth: depth-1)
            split(total-left, at: i + (1 << (depth-1)), depth: depth-1)
        }
        for block in 0..<blocks { split(totals[block], at: block*16, depth: 4) }
        for i in pulses.indices {
            for _ in 0..<shifts[i/16] { pulses[i] = pulses[i]*2 + coder.silkSymbol(T.lsb_iCDF) }
        }
        for i in pulses.indices where pulses[i] > 0 {
            let p = T.sign_iCDF[7*(offset+2*type) + min(6, totals[i/16])]
            if coder.silkSymbol([p,0]) == 0 { pulses[i] = -pulses[i] }
        }
        return Array(pulses.prefix(count))
    }
}
