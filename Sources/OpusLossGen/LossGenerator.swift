// Loss simulation from dnn/lossgen.c. Copyright Amazon, see NOTICES.
import Foundation
import OpusNeural

package struct LossGenerator {
    private let input: NeuralLayer, output: NeuralLayer
    private let first: NeuralGRU, second: NeuralGRU
    private var warmed = false
    private var last: Float = 0
    private var state1 = [Float](repeating: 0, count: 16)
    private var state2 = [Float](repeating: 0, count: 32)

    package init() throws {
        guard let url = Bundle.module.url(forResource: "lossgen", withExtension: "bin") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let weights = try NeuralWeights(Data(contentsOf: url))
        input = try weights.layer("lossgen_dense_in", inputs: 2, outputs: 8)
        output = try weights.layer("lossgen_dense_out", inputs: 32, outputs: 1)
        first = try NeuralGRU(weights: weights, name: "lossgen_gru1", inputs: 8, size: 16)
        second = try NeuralGRU(weights: weights, name: "lossgen_gru2", inputs: 16, size: 32)
    }

    package mutating func sample(probability: Float, random: inout DemoRandom) -> Int {
        if !warmed {
            for _ in 0..<100 { _ = step(probability, random: &random) }
            warmed = true
        }
        return step(probability, random: &random)
    }

    private mutating func step(_ probability: Float, random: inout DemoRandom) -> Int {
        let hidden = input([last,probability]).map(NeuralLayer.tanh)
        first.update(&state1,input: hidden)
        second.update(&state2,input: state1)
        let threshold = NeuralLayer.sigmoid(output(state2)[0])
        last = Float(random.next())/Float(Int32.max) < threshold ? 1 : 0
        return Int(last)
    }
}
