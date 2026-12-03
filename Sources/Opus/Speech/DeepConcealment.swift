#if DeepPLC
// Causal LPCNet prediction and FARGAN continuation from dnn/lpcnet_plc.c.
import Foundation
import OpusNeural

struct DeepConcealment: Sendable {
    static let initial = Result { try DeepConcealment() }
    private let dense: NeuralLayer, output: NeuralLayer
    private let gru1: NeuralGRU, gru2: NeuralGRU
    var analysis: LPCNetAnalysis, synthesizer: FarganSynthesizer
    var state = Array(repeating: [Float](repeating: 0,count: 192),count: 2)
    var backups = Array(repeating: Array(repeating: [Float](repeating: 0,count: 192),count: 2),count: 2)
    var pcm = [Float](repeating: 0,count: 2400)
    var context = Array(repeating: [Float](repeating: 0,count: 20),count: 5)
    var gap = true, blending = false, losses = 0, analysisPosition = 2400, predictionPosition = 2400
    var future = [[Float]](), skip = 0

    private init() throws {
        let w = try SpeechModel.weights.get()
        dense = try w.layer("plc_dense_in",inputs: 57,outputs: 128)
        gru1 = try NeuralGRU(weights: w,name: "plc_gru1",inputs: 128,size: 192)
        gru2 = try NeuralGRU(weights: w,name: "plc_gru2",inputs: 192,size: 192)
        output = try w.layer("plc_dense_out",inputs: 192,outputs: 20)
        analysis = try LPCNetAnalysis(); synthesizer = try FarganSynthesizer()
    }

    private mutating func predict(_ input: [Float]) -> [Float] {
        gru1.update(&state[0],input: dense(input).map(NeuralLayer.tanh))
        let first = state[0]
        gru2.update(&state[1],input: first)
        return output(state[1])
    }

    private mutating func backup() { backups[0] = backups[1]; backups[1] = state }
    private mutating func enqueue(_ features: [Float]) { context.removeFirst(); context.append(features) }

    private mutating func nextFeatures() -> [Float] {
        if !future.isEmpty && skip == 0 {
            let known = future.removeFirst()
            _ = predict([Float](repeating: 0,count: 36)+known+[-1])
            return known
        }
        skip = max(0,skip-1)
        return predict([Float](repeating: 0,count: 57))
    }

    mutating func update(_ input: ArraySlice<Int>) {
        if analysisPosition >= 160 { analysisPosition -= 160 } else { gap = true }
        predictionPosition = max(0,predictionPosition-160)
        pcm.removeFirst(160); pcm += input.map { Float($0)/32768 }
        losses = 0; blending = false
    }

    mutating func conceal() -> [Int] {
        if !blending {
            state = backups[0]
            var frames = 0
            while analysisPosition+160 <= 2400 {
                let samples = pcm[analysisPosition..<analysisPosition+160].map { $0*32768 }
                let features = Array(try! analysis.analyze(samples).prefix(20))
                if (!gap || frames > 0) && analysisPosition >= predictionPosition {
                    enqueue(features); backup()
                    _ = predict(LPCNetAnalysis.burgCepstrum(samples)+features+[1])
                }
                analysisPosition += 160; frames += 1
            }
            for _ in 0..<2 { backup(); let next = nextFeatures(); enqueue(next) }
            try! synthesizer.prime(pcm: Array(pcm.suffix(320)),features: context)
            gap = false
        }
        backup()
        let known = !future.isEmpty && skip == 0
        var next = nextFeatures()
        losses = known ? 0 : losses+1
        let attenuation: [Float] = [0,0,-0.2,-0.2,-0.4,-0.4,-0.8,-0.8,-1.6,-1.6]
        next[0] = max(-10,next[0]+attenuation[min(losses,9)]-Float(2*max(0,losses-9)))
        let frame = try! synthesizer.synthesize(next).map { Int(floor(0.5+min(32767,max(-32767,$0*32768)))) }
        enqueue(next)
        if analysisPosition >= 160 { analysisPosition -= 160 } else { gap = true }
        predictionPosition = 2400
        pcm.removeFirst(160); pcm += frame.map { Float($0)/32768 }
        blending = true
        return frame
    }
}
#endif
