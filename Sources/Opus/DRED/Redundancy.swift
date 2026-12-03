#if DRED
import OpusDREDWeights
import OpusNeural

/// Quantized redundancy carried by the experimental 1.5.2 DRED extension.
/// Offsets and available duration use the sample rate supplied to the parser.
public struct OpusRedundancy: Sendable {
    public let sampleCount: Int
    public let endOffset: Int
    let frameOffset: Int
    let state: [Float]
    let latents: [[Float]]

    public static func parse(_ packet: [UInt8], maximumSamples: Int, sampleRate: Int) throws -> Self? {
        guard [8000,12000,16000,24000,48000].contains(sampleRate), (0...Int(Int32.max)).contains(maximumSamples)
        else { throw OpusError.badArgument }
        let packet = try OpusPacket(packet)
        var found: PacketExtension?
        // A malformed extension terminates the scan. The packet payload is still decodable.
        try? PacketExtension.visit(packet.padding) { item in
            if item.id == 126, item.data.count > 2, item.data.prefix(2).elementsEqual([68,10]) {
                found = item
                return false
            }
            return true
        }
        guard let found else { return nil }
        let bytes = found.data.dropFirst(2)
        var coder = RangeDecoder(bytes)
        let q0 = Int(coder.decodeUInt(total: 16)), delta = Int(coder.decodeUInt(total: 8))
        let extra = coder.decodeUInt(total: 2) == 0 ? 0 : 32*Int(coder.decodeUInt(total: 256))
        let frame = found.frame*packet.header.samplesPerFrame(at: 48000)/120
        let offset = 16-Int(coder.decodeUInt(total: 32))-extra+frame
        var maximum = 15
        if q0 < 14 && delta > 0 {
            let values = UInt32(14-q0), total = 2*values, symbol = coder.decode(total: total)
            if symbol >= values {
                maximum = q0+Int(symbol-values)+1
                coder.update(symbol,symbol+1,total: total)
            } else { coder.update(0,values,total: total) }
        }
        typealias Q = DREDQuantizers
        func vector(_ index: Int, _ count: Int, _ scales: [Int], _ decays: [Int], _ zero: [Int]) -> [Float] {
            (0..<count).map { i in
                let k = count*index+i
                guard decays[k] != 0 && zero[k] != 255 else { return 0 }
                let q = coder.decodeDREDLaplace(zero: zero[k] << 7, decay: decays[k] << 7)
                return Float(q)*256/Float(max(1,scales[k]))
            }
        }
        let initial = vector(q0,19,Q.stateScale,Q.stateDecay,Q.stateZero)
        var latents = [[Float]]()
        let count = min(104,2+100*maximumSamples/sampleRate)
        let step = [0,2,3,4,6,8,12,16][delta]
        for i in Swift.stride(from: 0,to: min(52,(count+1)/2),by: 2) {
            guard bytes.count*8-coder.tell > 7 else { break }
            let index = min(maximum,q0+(step*(i/2)+8)/16)
            latents.append(vector(index,21,Q.latentScale,Q.latentDecay,Q.latentZero))
        }
        return Self(sampleCount: max(0,latents.count*sampleRate/25-offset*sampleRate/400),
                    endOffset: max(0,-offset*sampleRate/400),frameOffset: offset,state: initial,latents: latents)
    }

    @_spi(CCompatibility) public func save(to words: UnsafeMutablePointer<UInt32>) {
        words[0] = 1
        words[1] = UInt32(bitPattern: Int32(frameOffset))
        words[2] = UInt32(latents.count)
        let numbers = state + latents.flatMap { $0 }
        (words+3).update(from: numbers.map(\.bitPattern), count: numbers.count)
    }

    @_spi(CCompatibility) public static func processStored(_ words: UnsafeMutablePointer<UInt32>) throws {
        if words[0] == 2 { return }
        guard words[0] == 1 else { throw OpusError.badArgument }
        let count = Int(words[2])
        let initial = (0..<19).map { Float(bitPattern: words[3+$0]) }
        let latents = (0..<count).map { i in (0..<21).map { Float(bitPattern: words[22+21*i+$0]) } }
        let features = try DREDNetwork.bundled.get().decode(state: initial,latents: latents)
        (words+22+26*21).update(from: features.map(\.bitPattern),count: features.count)
        words[0] = 2
    }

    /// Four 10 ms, 20-component feature frames per latent, in reverse time order.
    public func features() throws -> [Float] {
        try DREDNetwork.bundled.get().decode(state: state,latents: latents)
    }
}

private extension RangeDecoder {
    mutating func decodeDREDLaplace(zero: Int, decay: Int) -> Int {
        let nonzero = 32768-zero
        let sign = decodeSymbol(icdf: [nonzero,nonzero/2,0],bits: 15)
        if sign == 0 { return 0 }
        var table = [max(7,decay)]
        for i in 1..<7 { table.append(max(7-i,(table[i-1]*decay) >> 15)) }
        table.append(0)
        var magnitude = 1
        while true {
            let symbol = decodeSymbol(icdf: table,bits: 15)
            magnitude += symbol
            if symbol != 7 { return sign == 2 ? -magnitude : magnitude }
        }
    }
}

// dnn/dred_rdovae_dec.c reuses five 96-unit GRUs and appends each stage's
// gated output and convolution to the input for the subsequent stage.
private struct DREDNetwork: Sendable {
    static let bundled = Result { try DREDNetwork(weights: NeuralWeights(DREDWeights.load())) }
    let initial: NeuralLayer, initialGRU: NeuralLayer, dense: NeuralLayer, output: NeuralLayer
    let gru: [NeuralGRU], gates: [NeuralLayer], convolution: [NeuralLayer]

    init(weights: NeuralWeights) throws {
        initial = try weights.layer("dec_hidden_init",inputs: 19,outputs: 128)
        initialGRU = try weights.layer("dec_gru_init",inputs: 128,outputs: 480)
        dense = try weights.layer("dec_dense1",inputs: 21,outputs: 96)
        output = try weights.layer("dec_output",inputs: 736,outputs: 80)
        gru = try (0..<5).map { try NeuralGRU(weights: weights,name: "dec_gru\($0+1)",inputs: 96+128*$0,size: 96) }
        gates = try (1...5).map { try weights.layer("dec_glu\($0)",inputs: 96,outputs: 96) }
        convolution = try (0..<5).map { try weights.layer("dec_conv\($0+1)",inputs: 384+256*$0,outputs: 32) }
    }

    func decode(state: [Float], latents: [[Float]]) -> [Float] {
        let states = initialGRU(initial(state).map(NeuralLayer.tanh)).map(NeuralLayer.tanh)
        var memory = (0..<5).map { Array(states[96*$0..<96*($0+1)]) }
        var history = (0..<5).map { [Float](repeating: 0,count: 192+128*$0) }
        var features = [Float]()
        for latent in latents {
            var buffer = dense(latent).map(NeuralLayer.tanh)
            for i in 0..<5 {
                gru[i].update(&memory[i],input: buffer)
                buffer += zip(memory[i],gates[i](memory[i])).map { $0*NeuralLayer.sigmoid($1) }
                let next = convolution[i](history[i]+buffer).map(NeuralLayer.tanh)
                history[i] = buffer
                buffer += next
            }
            features += output(buffer)
        }
        return features
    }
}
#endif
