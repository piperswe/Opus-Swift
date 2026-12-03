// dnn/lossgen.c and lossgen_demo.c. The release uses the platform C random
// sequence so that running the two executables on the same host is comparable.
import Foundation
import OpusNeural
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct LossGenerator {
    let input: NeuralLayer, output: NeuralLayer
    let first: NeuralGRU, second: NeuralGRU
    private var random = DemoRandom(seed: 1)
    var last: Float = 0
    var state1 = [Float](repeating: 0, count: 16)
    var state2 = [Float](repeating: 0, count: 32)

    init() throws {
        guard let url = Bundle.module.url(forResource: "lossgen", withExtension: "bin") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let weights = try NeuralWeights(Data(contentsOf: url))
        input = try weights.layer("lossgen_dense_in", inputs: 2, outputs: 8)
        output = try weights.layer("lossgen_dense_out", inputs: 32, outputs: 1)
        first = try NeuralGRU(weights: weights, name: "lossgen_gru1", inputs: 8, size: 16)
        second = try NeuralGRU(weights: weights, name: "lossgen_gru2", inputs: 16, size: 32)
    }

    mutating func sample(probability: Float) -> Int {
        let hidden = input([last,probability]).map(NeuralLayer.tanh)
        first.update(&state1,input: hidden)
        second.update(&state2,input: state1)
        let threshold = NeuralLayer.sigmoid(output(state2)[0])
        last = Float(random.next())/Float(Int32.max) < threshold ? 1 : 0
        return Int(last)
    }
}

let args = CommandLine.arguments
guard args.count == 3 else {
    FileHandle.standardError.write(Data("usage: \(args[0]) <percent_loss> <nb packets>\n".utf8))
    exit(1)
}
let count = atol(args[2]), probability = Float(atof(args[1]))*0.01
do {
    var generator = try LossGenerator()
    if count > 0 {
        for _ in 0..<100 { _ = generator.sample(probability: probability) }
        for _ in 0..<count { print(generator.sample(probability: probability)) }
    }
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
