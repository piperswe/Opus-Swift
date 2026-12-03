// Recurrent music and activity classifier from src/mlp.c. See LICENSE.
enum TonalityNetwork {
    private static func tanSigmoid(_ x: Float) -> Float {
        let x2 = x*x
        let num = (0.60863042*x2+96.39235687)*x2+952.52801514
        let den = (11.88600922*x2+413.36801147)*x2+952.72399902
        return max(-1, min(1, num*x/den))
    }

    static func classify(_ features: [Float], state: inout [Float]) -> (music: Float, activity: Float) {
        typealias T = TonalityTables
        func layer(_ weights: [Int8], bias: [Int8], input: [Float], stride: Int, offset: Int, count: Int) -> [Float] {
            (0..<count).map { i in
                var result = Float(bias[offset+i])
                for j in input.indices { result += Float(weights[j*stride+offset+i])*input[j] }
                return result
            }
        }
        let dense = layer(T.inputWeights, bias: T.inputBias, input: features, stride: 32, offset: 0, count: 32).map { tanSigmoid($0/128) }
        func gate(_ offset: Int, _ previous: [Float]) -> [Float] {
            var values = layer(T.hiddenWeights, bias: T.hiddenBias, input: dense, stride: 72, offset: offset, count: 24)
            for i in values.indices {
                for j in previous.indices { values[i] += Float(T.recurrentWeights[j*72+offset+i])*previous[j] }
            }
            return values
        }
        func sigmoid(_ x: Float) -> Float { 0.5+0.5*tanSigmoid(x/256) }
        let update = gate(0, state).map(sigmoid)
        let reset = gate(24, state).map(sigmoid)
        let candidate = gate(48, zip(reset, state).map(*))
        for i in state.indices { state[i] = update[i]*state[i] + (1-update[i])*tanSigmoid(candidate[i]/128) }
        let output = layer(T.outputWeights, bias: T.outputBias, input: state, stride: 2, offset: 0, count: 2)
        return (sigmoid(output[0]), sigmoid(output[1]))
    }
}
