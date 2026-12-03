// CELT analysis and synthesis filters from celt_encoder.c and celt_decoder.c.
struct CELTEmphasis {
    #if FixedPoint
    private var memory: [Int] = [0,0]
    var words: [UInt32] { memory.map { UInt32(bitPattern: Int32($0)) } }

    mutating func preemphasize(_ x: Int, coefficients: [Float], channel: Int) -> Int {
        let a = Int((coefficients[0]*32768).rounded())
        if coefficients[1] == 0 {
            let y = (x << 12)-memory[channel]
            memory[channel] = (a*x) >> 3
            return y
        }
        let b = Int((coefficients[1]*32768).rounded()), gain = Int((coefficients[2]*4096).rounded())
        let scaled = gain*x, y = scaled+memory[channel]
        memory[channel] = ((b*y) >> 15)-((a*scaled) >> 15)
        return y
    }

    mutating func deemphasize(_ x: Int, coefficients: [Float], channel: Int) -> Int16 {
        let a = Int((coefficients[0]*32768).rounded())
        var y = x+memory[channel]
        memory[channel] = (a*y) >> 15
        if coefficients[1] != 0 {
            let b = Int((coefficients[1]*32768).rounded()), gain = Int((coefficients[3]*8192).rounded())
            memory[channel] -= (b*x) >> 15
            y = ((gain*y) >> 15) << 2
        }
        return Int16(clamping: (y+2048) >> 12)
    }
    #else
    private var memory: [Float] = [0,0]
    var words: [UInt32] { memory.map(\.bitPattern) }
    #endif

    init() {}
    init(restoring words: UnsafePointer<UInt32>) {
        #if FixedPoint
        memory = (0..<2).map { Int(Int32(bitPattern: words[$0])) }
        #else
        memory = (0..<2).map { Float(bitPattern: words[$0]) }
        #endif
    }

    mutating func analysis(_ x: Float, geometry: CELTGeometry, channel: Int) -> Float {
        #if FixedPoint
        let sample = Int(Int16(clamping: Int(x.rounded(.toNearestOrEven))))
        return Float(preemphasize(sample,coefficients: geometry.preemphasis,channel: channel))/4096
        #else
        let coefficients = geometry.preemphasis
        if coefficients[1] == 0 {
            let y = x-memory[channel]
            memory[channel] = x*coefficients[0]
            return y
        }
        let scaled = x*coefficients[2], y = scaled+memory[channel]
        memory[channel] = coefficients[1]*y-coefficients[0]*scaled
        return y
        #endif
    }

    mutating func synthesis(_ x: Float, geometry: CELTGeometry, channel: Int) -> Float {
        #if FixedPoint
        let sample = deemphasize(CELTGeometry.signalQ12(x),coefficients: geometry.preemphasis,channel: channel)
        return Float(sample)/32768
        #else
        let coefficients = geometry.preemphasis
        let sample = x+1e-30+memory[channel]
        memory[channel] = coefficients[0]*sample-coefficients[1]*x
        return coefficients[3]*sample/32768
        #endif
    }
}
