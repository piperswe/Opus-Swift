// Side information and pulses retained for SILK low-bitrate redundancy, from
// silk/encode_indices.c and silk/float/encode_frame_FLP.c. See LICENSE.
struct SILKEncodedFrame: Sendable {
    typealias T = SILKTables
    let type: Int, offset: Int, index: Int, interpolation: Int
    let lag: Int, contour: Int, periodicity: Int, scale: Int, seed: Int
    let gains: [Int], residuals: [Int], ltpIndices: [Int], pulses: [Int]

    enum Coding {
        case independent, independentWithoutScale, conditional(previousLag: Int?)
        var usesDelta: Bool {
            if case .conditional = self { return true }
            return false
        }
        var encodesScale: Bool {
            if case .independent = self { return true }
            return false
        }
    }

    func write(rate: Int, coding: Coding = .independent, coder: inout RangeEncoder) {
        let order = residuals.count, subframes = gains.count
        let active = type != 0
        coder.silkSymbol(offset+(type == 2 ? 2 : 0),active ? T.type_offset_VAD_iCDF : T.type_offset_no_VAD_iCDF)
        let gain = gains[0]
        if coding.usesDelta { coder.silkSymbol(gain,T.delta_gain_iCDF) }
        else {
            coder.silkSymbol(gain/8,T.gain_iCDF,offset: 8*type)
            coder.silkSymbol(gain%8,T.uniform8_iCDF)
        }
        for delta in gains.dropFirst() { coder.silkSymbol(delta,T.delta_gain_iCDF) }
        let wide = rate == 16
        coder.silkSymbol(index,wide ? T.NLSF_CB1_iCDF_WB : T.NLSF_CB1_iCDF_NB_MB, offset: (type >> 1)*32)
        let selection = wide ? T.NLSF_CB2_SELECT_WB : T.NLSF_CB2_SELECT_NB_MB
        let tables = wide ? T.NLSF_CB2_iCDF_WB : T.NLSF_CB2_iCDF_NB_MB
        for i in 0..<order {
            let selector = selection[(index*order+i)/2] >> ((i&1)*4)
            let symbol = residuals[i]
            coder.silkSymbol(min(8, max(0, symbol+4)), tables, offset: ((selector >> 1)&7)*9)
            if abs(symbol) >= 4 { coder.silkSymbol(abs(symbol)-4, T.NLSF_EXT_iCDF) }
        }
        if subframes == 4 { coder.silkSymbol(interpolation,T.NLSF_interpolation_factor_iCDF) }
        if type == 2 {
            var absolute = true
            if case .conditional(let prior?) = coding {
                let difference = lag-prior
                absolute = !(-8...11).contains(difference)
                coder.silkSymbol(absolute ? 0 : difference+9,T.pitch_delta_iCDF)
            }
            if absolute {
                let divisor = rate/2
                coder.silkSymbol(lag/divisor,T.pitch_lag_iCDF)
                coder.silkSymbol(lag%divisor,rate == 16 ? T.uniform8_iCDF : (rate == 12 ? T.uniform6_iCDF : T.uniform4_iCDF))
            }
            let contourTable = rate == 8 ? (subframes == 4 ? T.pitch_contour_NB_iCDF : T.pitch_contour_10_ms_NB_iCDF)
                                     : (subframes == 4 ? T.pitch_contour_iCDF : T.pitch_contour_10_ms_iCDF)
            coder.silkSymbol(contour,contourTable)
            coder.silkSymbol(periodicity,T.LTP_per_index_iCDF)
            let book = [T.LTP_gain_iCDF_0,T.LTP_gain_iCDF_1,T.LTP_gain_iCDF_2][periodicity]
            for index in ltpIndices { coder.silkSymbol(index,book) }
            if coding.encodesScale { coder.silkSymbol(scale,T.LTPscale_iCDF) }
        }
        coder.silkSymbol(seed,T.uniform4_iCDF)
        coder.silkPulses(pulses,type: type,offset: offset)
    }

    // Bound the inline C archive by the largest 20 ms wideband SILK frame.
    static let storageWords = 11+4+16+4+320
    var words: [UInt32] {
        var values = [pulses.count,gains.count,type,offset,index,interpolation,lag,contour,periodicity,scale,seed]
        for (field,capacity) in [(gains,4),(residuals,16),(ltpIndices,4),(pulses,320)] {
            values += field
            values += repeatElement(0,count: capacity-field.count)
        }
        return values.map { UInt32(bitPattern: Int32($0)) }
    }
}

extension SILKEncodedFrame {
    init?(restoring words: UnsafePointer<UInt32>) {
        guard words[0] != 0 else { return nil }
        let count = Int(words[0]), blocks = Int(words[1])
        let rate = count/(blocks*5)
        func read(_ start: Int, _ size: Int) -> [Int] {
            UnsafeBufferPointer(start: words+start,count: size).map { Int(Int32(bitPattern: $0)) }
        }
        self.init(type: Int(words[2]),offset: Int(words[3]),index: Int(words[4]),interpolation: Int(words[5]),
                  lag: Int(words[6]),contour: Int(words[7]),periodicity: Int(words[8]),scale: Int(words[9]),seed: Int(words[10]),
                  gains: read(11,blocks),residuals: read(15,rate == 16 ? 16 : 10),
                  ltpIndices: read(31,words[2] == 2 ? blocks : 0),pulses: read(35,count))
    }
}
