// Input high-pass filters from libopus 1.5.2, src/opus_encoder.c. See LICENSE.
struct EncoderInputFilter {
    #if FixedPoint
    private var memory = [Int](repeating: 0,count: 4)
    var words: [UInt32] { memory.map { UInt32(bitPattern: Int32($0)) } }
    #else
    private var memory = [Float](repeating: 0,count: 4)
    var words: [UInt32] { memory.map(\.bitPattern) }
    #endif

    init() {}

    init(restoring words: UnsafePointer<UInt32>) {
        #if FixedPoint
        memory = (0..<4).map { Int(Int32(bitPattern: words[$0])) }
        #else
        memory = (0..<4).map { Float(bitPattern: words[$0]) }
        #endif
    }

    mutating func apply(_ input: [Float], rate: Int, channels: Int, voiceCutoff: Int?) -> [Float] {
        if let cutoff = voiceCutoff {
            let frequency = 2471*cutoff/(rate/1000)
            let radius = (1 << 28)-471*frequency, r22 = radius >> 6
            let a0 = (r22*(((frequency*frequency) >> 16)-(2 << 22))) >> 16
            let a1 = (r22*r22) >> 16
            #if FixedPoint
            let biquad = SILKBiquad(b0: radius,b1: -2*radius,b2: radius,a0: a0,a1: a1)
            return input.indices.map { i in
                Float(biquad.filter(SILKFrameEncoder.sample(input[i]),memory: &memory,offset: 2*(i%channels)))/32768
            }
            #else
            let b = Float(radius)/268435456, a = Float(a0)/268435456, aa = Float(a1)/268435456
            return input.indices.map { i in
                let s = 2*(i%channels), x = input[i], y = memory[s]+b*x
                memory[s] = memory[s+1]-y*a-2*b*x
                memory[s+1] = -y*aa+b*x+1e-30
                return y
            }
            #endif
        }
        #if FixedPoint
        let shift = Int.bitWidth-1-(rate/12).leadingZeroBitCount
        return input.indices.map { i in
            let s = 2*(i%channels)
            let y = (SILKFrameEncoder.sample(input[i]) << 14)-memory[s]
            memory[s] += (y+(1 << (shift-1))) >> shift
            return Float(max(-32767,min(32767,(y+8192) >> 14)))/32768
        }
        #else
        let coefficient: Float = (Float(6.3)*3)/Float(rate)
        return input.indices.map { i in
            let s = 2*(i%channels), x = input[i], y = x-memory[s]
            memory[s] = coefficient*x+1e-30+(1-coefficient)*memory[s]
            return y
        }
        #endif
    }
}
