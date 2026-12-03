#if DeepPLC
// Framewise autoregressive GAN synthesis from dnn/fargan.c. See LICENSE.
import Foundation
import OpusDeepPLCWeights
import OpusNeural

enum SpeechModel {
    static let weights = Result { try NeuralWeights(DeepPLCWeights.load()) }
}

/// Synthesize 10 ms frames of 16 kHz speech from 20 LPCNet features per frame.
public struct FarganSynthesizer: Sendable {
    private let embedding: [Float]
    private let dense1: NeuralLayer, conditionConv: NeuralLayer, dense2: NeuralLayer
    private let gain: NeuralLayer, signalConv: NeuralLayer, signalGate: NeuralLayer, pitchGates: NeuralLayer
    private let gru: [NeuralGRU], glu: [NeuralLayer]
    private let skip: NeuralLayer, skipGate: NeuralLayer, signal: NeuralLayer
    private var conditionMemory = [Float](repeating: 0,count: 128)
    private var signalMemory = [Float](repeating: 0,count: 164)
    private var states = [160,128,128].map { [Float](repeating: 0,count: $0) }
    private var pitch = [Float](repeating: 0,count: 256)
    private var previousPeriod = 0
    private var deemphasis: Float = 0
    private var initialized = false

    public init() throws {
        let w = try SpeechModel.weights.get()
        embedding = try w.floatArray("cond_net_pembed_weights_float",count: 224*12)
        dense1 = try w.layer("cond_net_fdense1",inputs: 32,outputs: 64)
        conditionConv = try w.layer("cond_net_fconv1",inputs: 192,outputs: 128)
        dense2 = try w.layer("cond_net_fdense2",inputs: 128,outputs: 320)
        gain = try w.layer("sig_net_cond_gain_dense",inputs: 80,outputs: 1)
        signalConv = try w.layer("sig_net_fwc0_conv",inputs: 328,outputs: 192)
        signalGate = try w.layer("sig_net_fwc0_glu_gate",inputs: 192,outputs: 192)
        pitchGates = try w.layer("sig_net_gain_dense_out",inputs: 192,outputs: 4)
        gru = try [160,128,128].enumerated().map { index,size in
            try NeuralGRU(weights: w,name: "sig_net_gru\(index+1)",inputs: [272,240,208][index],size: size)
        }
        glu = try [160,128,128].enumerated().map { index,size in
            try w.layer("sig_net_gru\(index+1)_glu_gate",inputs: size,outputs: size)
        }
        skip = try w.layer("sig_net_skip_dense",inputs: 688,outputs: 128)
        skipGate = try w.layer("sig_net_skip_glu_gate",inputs: 128,outputs: 128)
        signal = try w.layer("sig_net_sig_dense_out",inputs: 128,outputs: 40)
    }

    private func period(_ features: [Float]) -> Int {
        // The pitch network signals a continuous pitch within a three-octave range.
        let value = 256/pow(2,Double(features[18])+1.5)
        return Int(max(1,min(256,floor(0.5+value))))
    }

    private mutating func condition(_ features: [Float], period: Int) -> [Float] {
        let start = 12*max(0,min(223,period-32))
        let hidden = dense1(features+embedding[start..<start+12]).map(NeuralLayer.tanh)
        return dense2(conditionConv.convolve(hidden,memory: &conditionMemory)).map(NeuralLayer.tanh)
    }

    private mutating func subframe(_ condition: [Float], period: Int) -> [Float] {
        let scale = Float(exp(Double(gain(condition)[0])))
        let inverse: Float = 1/(1e-5+scale)
        var pos = 256-period-2
        let predicted = (0..<44).map { _ -> Float in
            let x = max(-1,min(1,inverse*pitch[max(0,pos)]))
            pos += 1
            if pos == 256 { pos -= period }
            return x
        }
        let previous = pitch.suffix(40).map { max(-1,min(1,inverse*$0)) }
        let first = signalGate.gated(signalConv.convolve(condition+predicted+previous,memory: &signalMemory))
        let gates = pitchGates(first).map(NeuralLayer.sigmoid)
        func pitchInput(_ index: Int) -> [Float] { predicted[2..<42].map { $0*gates[index] }+previous }
        var stage = first, combined = [Float]()
        for i in 0..<3 {
            gru[i].update(&states[i],input: stage+pitchInput(i))
            stage = glu[i].gated(states[i])
            combined += stage
        }
        let hidden = skipGate.gated(skip(combined+first+pitchInput(3)).map(NeuralLayer.tanh))
        let raw = signal(hidden).map { NeuralLayer.tanh($0)*scale }
        pitch = Array(pitch.dropFirst(40))+raw
        return raw.map { value in
            deemphasis = value+0.85*deemphasis
            return deemphasis
        }
    }

    /// Prime the recurrence with 320 normalized audio samples and five 20-element feature frames.
    public mutating func prime(pcm: [Float], features: [[Float]]) throws {
        guard pcm.count == 320, pcm.allSatisfy(\.isFinite), features.count == 5,
              features.allSatisfy({ $0.count == 20 && $0.allSatisfy(\.isFinite) }) else { throw OpusError.badArgument }
        var conditioning = [Float](), current = 0
        for frame in features {
            previousPeriod = current
            current = period(frame)
            conditioning = condition(frame,period: current)
        }
        var history = [Float](repeating: 0,count: 320)
        for i in 1..<320 { history[i] = pcm[i]-0.85*pcm[i-1] }
        pitch.replaceSubrange(96..<256,with: history[..<160])
        for i in 0..<4 {
            _ = subframe(Array(conditioning[80*i..<80*(i+1)]),period: previousPeriod)
            pitch.replaceSubrange(216..<256,with: history[160+40*i..<200+40*i])
        }
        deemphasis = pcm[319]
        initialized = true
    }

    public mutating func synthesize(_ features: [Float]) throws -> [Float] {
        guard initialized else { throw OpusError.invalidState }
        guard features.count == 20, features.allSatisfy(\.isFinite) else { throw OpusError.badArgument }
        let current = period(features)
        let conditioning = condition(features,period: current)
        var pcm = [Float]()
        for i in 0..<4 { pcm += subframe(Array(conditioning[80*i..<80*(i+1)]),period: previousPeriod) }
        previousPeriod = current
        return pcm
    }
}
extension FarganSynthesizer {
    mutating func archive(_ ar: inout SpeechStateArchive) {
        ar.array(&conditionMemory); ar.array(&signalMemory); ar.matrix(&states)
        ar.array(&pitch); ar.integers(&previousPeriod); ar.float(&deemphasis); ar.boolean(&initialized)
    }
}
#endif
