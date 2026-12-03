#if DeepPLC
// LPCNet analysis and pitch estimation from dnn/freq.c, lpcnet_enc.c and pitchdnn.c.
import Foundation
import OpusNeural

private struct PitchConvolution: Sendable {
    let inputs: Int, outputs: Int
    let weights: [Float], bias: [Float]
    var history: [Float]
    init(_ model: NeuralWeights, _ name: String, inputs: Int, outputs: Int) throws {
        self.inputs = inputs; self.outputs = outputs
        weights = try model.floatArray(name+"_weight_float",count: 9*inputs*outputs)
        bias = try model.floatArray(name+"_bias",count: outputs)
        history = .init(repeating: 0,count: 2*inputs*226)
    }

    mutating func apply(_ input: [Float]) -> [Float] {
        let full = history+input
        history = Array(full.dropFirst(input.count))
        var out = [Float](repeating: 0,count: outputs*226)
        for row in 0..<outputs {
            for channel in 0..<inputs {
                let base = (row*inputs+channel)*9
                for j in 0..<224 {
                    var sum: Float = 0
                    for t in 0..<3 {
                        let start = (t*inputs+channel)*226+j
                        for k in 0..<3 { sum += weights[base+3*t+k]*full[start+k] }
                    }
                    out[226*row+1+j] += sum
                }
            }
            for j in 1...224 { out[226*row+j] = NeuralLayer.tanh(out[226*row+j]+bias[row]) }
        }
        return out
    }
}

private struct PitchNetwork: Sendable {
    let up1: NeuralLayer, up2: NeuralLayer, down: NeuralLayer, output: NeuralLayer
    let gru: NeuralGRU
    var first: PitchConvolution, second: PitchConvolution
    var state = [Float](repeating: 0,count: 64)
    init(_ w: NeuralWeights) throws {
        up1 = try w.layer("dense_if_upsampler_1",inputs: 88,outputs: 64)
        up2 = try w.layer("dense_if_upsampler_2",inputs: 64,outputs: 64)
        down = try w.layer("dense_downsampler",inputs: 288,outputs: 64)
        output = try w.layer("dense_final_upsampler",inputs: 64,outputs: 192)
        gru = try NeuralGRU(weights: w,name: "gru_1",inputs: 64,size: 64)
        first = try PitchConvolution(w,"conv2d_1",inputs: 1,outputs: 4)
        second = try PitchConvolution(w,"conv2d_2",inputs: 4,outputs: 1)
    }

    mutating func estimate(frequencies: [Float], correlations: [Float]) -> Float {
        let up = up2(up1(frequencies).map(NeuralLayer.tanh)).map(NeuralLayer.tanh)
        let filtered = second.apply(first.apply([0]+correlations+[0]))
        gru.update(&state,input: down(filtered[1...224]+up).map(NeuralLayer.tanh))
        let logits = output(state)
        var best = 0, maximum: Float = -1
        for i in 0..<180 where logits[i] > maximum { best = i; maximum = logits[i] }
        var sum: Float = 0, count: Float = 0
        for i in max(0,best-2)...min(179,best+2) {
            let p = Float(exp(Double(logits[i])))
            sum += p*Float(i); count += p
        }
        return (1/Float(60))*(sum/count)-1.5
    }
}

public struct LPCNetAnalysis: Sendable {
    static let edges = [0,1,2,3,4,5,6,7,8,10,12,14,16,20,24,28,34,40].map { 4*$0 }
    static let fft = try! CELTFFT(size: 320)
    private var overlap = [Float](repeating: 0,count: 160)
    private var previous = [ComplexPair](repeating: .zero,count: 30)
    private var pitchMemory = [Float](repeating: 0,count: 16)
    private var excitation = [Float](repeating: 0,count: 416), filtered = [Float](repeating: 0,count: 416)
    private var preemphasis: Float = 0, lastResidual: Float = 0, filter0: Float = 0, filter1: Float = 0
    package private(set) var pitchFeatures = [Float]()
    private var network: PitchNetwork
    public init() throws { network = try PitchNetwork(SpeechModel.weights.get()) }

    static func transform(_ x: [Float], inverse: Bool) -> [Float] {
        (0..<18).map { i in
            var sum: Float = 0
            for j in 0..<18 { sum += x[j]*SpeechTables.dct[inverse ? i*18+j : j*18+i] }
            return Float(Double(sum)*sqrt(2.0/18))
        }
    }

    public static func linearPrediction(cepstrum: [Float]) throws -> [Float] {
        guard cepstrum.count >= 18, cepstrum.prefix(18).allSatisfy(\.isFinite) else { throw OpusError.badArgument }
        let compensation: [Float] = [0.8,1,1,1,1,1,1,1,0.666667,0.5,0.5,0.5,0.333333,0.25,0.25,0.2,0.166667,0.173913]
        var tmp = Array(cepstrum.prefix(18))
        tmp[0] += 4
        let energies = zip(transform(tmp,inverse: true),compensation).map { Float(pow(10,Double($0))*Double($1)) }
        var spectrum = [ComplexPair](repeating: .zero,count: 320)
        for i in 0..<17 {
            let range = edges[i]..<edges[i+1]
            for j in range {
                let frac = Float(j-range.lowerBound)/Float(range.count)
                spectrum[j].x = (1-frac)*energies[i]+frac*energies[i+1]
                if j != 0 { spectrum[320-j] = spectrum[j] }
            }
        }
        let result = fft.transform(spectrum)
        var ac = (0...16).map { 320*result[(320-$0)%320].x }
        ac[0] = Float(Double(ac[0])+(Double(ac[0])*1e-4+26.0/38))
        for i in 1...16 { ac[i] = Float(Double(ac[i])*(1-6e-5*Double(i*i))) }
        var lpc = [Float](repeating: 0,count: 16), error = ac[0]
        for i in 0..<16 where error != 0 {
            var rr: Float = 0
            for j in 0..<i { rr += lpc[j]*ac[i-j] }
            let r = -(rr+ac[i+1])/error
            lpc[i] = r
            for j in 0..<(i+1)/2 {
                let k = i-1-j, a = lpc[j], b = lpc[k]
                lpc[j] = a+r*b; lpc[k] = b+r*a
            }
            error -= r*r*error
            if error < 0.001*ac[0] { break }
        }
        return lpc
    }

    public mutating func features(_ pcm: [Int16]) throws -> [Float] { try analyze(pcm.map(Float.init)) }
    package mutating func analyze(_ samples: [Float]) throws -> [Float] {
        guard samples.count == 160 else { throw OpusError.badArgument }
        let input = samples.map { x -> Float in
            defer { preemphasis = -0.85*x }
            return x+preemphasis
        }
        let aligned = Array(overlap.suffix(80))+input.prefix(80)
        var window = overlap+input
        overlap = input
        for i in 0..<160 {
            window[i] *= SpeechTables.window[i]; window[319-i] *= SpeechTables.window[i]
        }
        let spectrum = Self.fft.transform(window.map { ComplexPair($0,0) })
        var energy = [Float](repeating: 0,count: 18), frequencies = [Float](repeating: 0,count: 88)
        for band in 0..<17 {
            let r = Self.edges[band]..<Self.edges[band+1]
            for bin in r {
                let frac = Float(bin-r.lowerBound)/Float(r.count)
                let z = spectrum[bin], power = z.x*z.x+z.y*z.y
                energy[band] += (1-frac)*power
                energy[band+1] += frac*power
            }
        }
        energy[0] *= 2; energy[17] *= 2
        var follow: Float = -2, peak: Float = -2
        for i in 0..<18 {
            energy[i] = max(peak-8,follow-2.5,0.3010299957*CELTMath.log2(1e-2+energy[i]))
            peak = max(peak,energy[i]); follow = max(follow-2.5,energy[i])
        }
        var features = Self.transform(energy,inverse: false)
        features[0] -= 4
        let coefficients = try Self.linearPrediction(cepstrum: features)
        for i in 0..<30 {
            let a = spectrum[i], b = previous[i]
            frequencies[3*i] = max(-1,min(1,(10*(0.3010299957*CELTMath.log2(1e-15+a.x*a.x+a.y*a.y))-6)/64))
            if i > 0 {
                let real = a.x*b.x+a.y*b.y, imag = a.y*b.x-a.x*b.y
                let norm = Float(1/sqrt(Double(1e-15+real*real+imag*imag)))
                frequencies[3*i-2] = real*norm; frequencies[3*i-1] = imag*norm
            }
            previous[i] = a
        }
        let x = pitchMemory+aligned
        pitchMemory = Array(aligned.suffix(16))
        excitation.removeFirst(160); filtered.removeFirst(160)
        for i in 0..<160 {
            var residual = x[16+i]
            for j in 0..<16 { residual += coefficients[15-j]*x[i+j] }
            excitation.append(residual+0.7*lastResidual)
            lastResidual = residual
            let old = filter0, y = residual+old
            filter0 = (-0.84946+1.54220)*residual+filter1+1.54220*old
            filter1 = (1-0.70781)*residual+1e-30-0.70781*old
            filtered.append(y)
        }
        func dot(_ x: [Float], _ a: Int, _ b: Int) -> Float {
            var sum: Float = 0
            for i in 0..<160 { sum += x[a+i]*x[b+i] }
            return sum
        }
        let fixed = dot(excitation,256,256)
        var sliding = Double(dot(excitation,0,0)), correlations = [Float]()
        for i in 0..<224 {
            correlations.append(2*dot(excitation,256,i)/Float(Double(1+fixed)+sliding))
            let added = Double(excitation[i+160]), removed = Double(excitation[i])
            sliding += added*added-removed*removed
        }
        pitchFeatures = correlations+frequencies
        let pitch = network.estimate(frequencies: frequencies,correlations: correlations)
        let lag = min(256,max(1,Int(floor(0.5+256/pow(2,Double(pitch)+1.5)))))
        let xx = dot(filtered,256,256), yy = dot(filtered,256-lag,256-lag)
        let corr = Float(Double(dot(filtered,256,256-lag))/sqrt(Double(1+xx*yy)))
        return features+[pitch,Float(log(1+exp(Double(5*corr)))/log(1+exp(5.0)))-0.5]+coefficients
    }
}
extension LPCNetAnalysis {
    mutating func archive(_ ar: inout SpeechStateArchive) {
        ar.array(&overlap)
        for i in previous.indices { ar.float(&previous[i].x); ar.float(&previous[i].y) }
        ar.array(&pitchMemory); ar.array(&excitation); ar.array(&filtered)
        ar.float(&preemphasis); ar.float(&lastResidual); ar.float(&filter0); ar.float(&filter1)
        ar.array(&network.first.history); ar.array(&network.second.history); ar.array(&network.state)
    }
}
#endif
