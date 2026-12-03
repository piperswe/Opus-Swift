#if OSCE
// Neural adaptive convolution, comb filtering and temporal shaping from dnn/nndsp.c.
import Foundation
import OpusNeural

private let overlap = (0..<40).map { Float(0.5+0.5*cos(.pi*(Double($0)+0.5)/40)) }

private func normalize(_ kernel: inout [Float], gains: [Float]) {
    let stride = kernel.count/gains.count
    for (row,gain) in gains.enumerated() {
        let range = stride*row..<stride*(row+1)
        let power = kernel[range].reduce(Float(0)) { $0+$1*$1 }
        let factor = Float(1/(1e-6+sqrt(Double(power))))*gain
        for i in range { kernel[i] *= factor }
    }
}

struct AdaptiveComb {
    let kernelLayer: NeuralLayer, gainLayer: NeuralLayer, globalLayer: NeuralLayer
    var previous = [Float](repeating: 0,count: 16), history = [Float](repeating: 0,count: 316)
    var lastLag = 0, lastGain: Float = 0

    mutating func filter(_ x: [Float], features: [Float], lag: Int) -> [Float] {
        let gain = Float(exp(Double(1.151293-max(0,gainLayer(features)[0]))))
        let global = Float(exp(Double(0.690776*NeuralLayer.tanh(globalLayer(features)[0]))))
        var kernel = kernelLayer(features)
        normalize(&kernel,gains: [gain])
        let input = history+x
        let result = x.indices.map { i -> Float in
            var now: Float = 0, old: Float = 0
            for j in 0..<16 { now += kernel[j]*input[308+i-lag+j] }
            if i >= 40 { return global*(now+x[i]) }
            for j in 0..<16 { old += previous[j]*input[308+i-lastLag+j] }
            let a = lastGain*overlap[i], b = global*(1-overlap[i])
            return a*old+b*now+(a+b)*x[i]
        }
        previous = kernel; lastLag = lag; lastGain = global
        history = Array(input.suffix(316))
        return result
    }
    mutating func archive(_ ar: inout SpeechStateArchive) {
        ar.array(&previous); ar.array(&history); ar.integers(&lastLag); ar.float(&lastGain)
    }
}

struct AdaptiveConvolution {
    let inputs: Int, outputs: Int, kernelLayer: NeuralLayer, gainLayer: NeuralLayer
    var previous: [Float], history: [[Float]]
    init(inputs: Int, outputs: Int, kernel: NeuralLayer, gain: NeuralLayer) {
        self.inputs = inputs; self.outputs = outputs; kernelLayer = kernel; gainLayer = gain
        previous = .init(repeating: 0,count: 16*inputs*outputs)
        history = .init(repeating: .init(repeating: 0,count: 16),count: inputs)
    }
    mutating func filter(_ x: [Float], features: [Float]) -> [Float] {
        let gains = gainLayer(features).map { Float(exp(Double(1.381551*NeuralLayer.tanh($0)))) }
        var kernel = kernelLayer(features), result = [Float](repeating: 0,count: 80*outputs)
        normalize(&kernel,gains: gains)
        for c in 0..<inputs {
            let frame = history[c]+x[80*c..<80*(c+1)]
            for row in 0..<outputs {
                let offset = 16*(row*inputs+c)
                for i in 0..<80 {
                    var now: Float = 0, old: Float = 0
                    for j in 0..<16 { now += kernel[offset+j]*frame[i+1+j] }
                    if i < 40 {
                        for j in 0..<16 { old += previous[offset+j]*frame[i+1+j] }
                        result[row*80+i] += overlap[i]*old
                        result[row*80+i] += (1-overlap[i])*now
                    } else { result[row*80+i] += now }
                }
            }
            history[c] = Array(frame.suffix(16))
        }
        previous = kernel
        return result
    }
    mutating func archive(_ ar: inout SpeechStateArchive) { ar.array(&previous); ar.matrix(&history) }
}

struct AdaptiveShape {
    let alphaF: NeuralLayer, alphaT: NeuralLayer, alpha2: NeuralLayer
    var featuresMemory = [Float](repeating: 0,count: 160), timeMemory = [Float](repeating: 0,count: 21)
    var activationMemory = [Float](repeating: 0,count: 80)
    mutating func filter(_ x: [Float], features: [Float]) -> [Float] {
        var envelope = (0..<20).map { i in
            Float(log(Double(x[4*i..<4*i+4].reduce(Float.zero) { $0+abs($1) }/4+1.52587890625e-5)))
        }
        let mean = envelope.reduce(0,+)/20
        envelope = envelope.map { $0-mean }+[mean]
        let a = alphaF(featuresMemory+features), b = alphaT(timeMemory+envelope)
        let activation = zip(a,b).map { first,second in
            let sum = first+second
            return sum >= 0 ? sum : 0.2*sum
        }
        let control = alpha2(activationMemory+activation)
        featuresMemory = features; timeMemory = envelope; activationMemory = activation
        return zip(x,control).map { Float(Double($0)*exp(Double($1))) }
    }
    mutating func archive(_ ar: inout SpeechStateArchive) { ar.array(&featuresMemory); ar.array(&timeMemory); ar.array(&activationMemory) }
}
#endif
