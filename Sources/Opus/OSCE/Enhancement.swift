#if OSCE
// Feature network and LACE/NoLACE enhancement from dnn/osce.c and osce_features.c.
import Foundation
import OpusNeural
import OpusOSCEWeights

struct OSCESpeechEnhancer {
    static let lace = Result { try OSCESpeechEnhancer(noLACE: false) }
    static let noLace = Result { try OSCESpeechEnhancer(noLACE: true) }
    static let weights = Result { try NeuralWeights(OSCEWeights.load()) }
    let noLACE: Bool
    let dimensions: Int, embedding: [Float]
    let fnet1: NeuralLayer, fnet2: NeuralLayer, transpose: NeuralLayer, gru: NeuralGRU
    var combs: [AdaptiveComb], convolutions: [AdaptiveConvolution], shapes: [AdaptiveShape]
    let post: [NeuralLayer]
    var postMemory: [[Float]], recurrence: [Float], convMemory = [Float](repeating: 0,count: 384)
    var history = [Float](repeating: 0,count: 350), resetFrames = 2
    var preemphasis: Float = 0, deemphasis: Float = 0, bitAverage: Float = 0

    init(noLACE: Bool) throws {
        let w = try Self.weights.get(), dim = noLACE ? 160 : 128, prefix = noLACE ? "nolace_" : "lace_"
        self.noLACE = noLACE
        dimensions = dim
        func layer(_ name: String,_ inputs: Int,_ outputs: Int) throws -> NeuralLayer {
            try w.layer(prefix+name,inputs: inputs,outputs: outputs)
        }
        embedding = try w.floatArray(prefix+"pitch_embedding_weights_float",count: 301*64)
        fnet1 = try layer("fnet_conv1",173,96); fnet2 = try layer("fnet_conv2",768,dim)
        transpose = try layer("fnet_tconv",dim,4*dim)
        gru = try NeuralGRU(weights: w,name: prefix+"fnet_gru",inputs: dim,size: dim)
        recurrence = .init(repeating: 0,count: dim)
        combs = try ["cf1","cf2"].map {
            try AdaptiveComb(kernelLayer: layer($0+"_kernel",dim,16),gainLayer: layer($0+"_gain",dim,1),globalLayer: layer($0+"_global_gain",dim,1))
        }
        convolutions = try (noLACE ? [(1,2),(2,2),(2,2),(2,1)] : [(1,1)]).enumerated().map { i,pair in
            let (m,n) = pair
            return try AdaptiveConvolution(inputs: m,outputs: n,kernel: layer("af\(i+1)_kernel",dim,16*m*n),gain: layer("af\(i+1)_gain",dim,n))
        }
        shapes = try (noLACE ? [1,2,3] : []).map {
            let name = "tdshape\($0)_"
            return try AdaptiveShape(alphaF: layer(name+"alpha1_f",320,80),alphaT: layer(name+"alpha1_t",42,80),alpha2: layer(name+"alpha2",160,80))
        }
        post = try (noLACE ? ["cf1","cf2","af1","af2","af3"] : []).map { try layer("post_"+$0,2*dim,dim) }
        postMemory = .init(repeating: .init(repeating: 0,count: dim),count: post.count)
    }

    private func spectrum(_ x: [Float]) -> [Float] {
        LPCNetAnalysis.fft.transform(x.map { ComplexPair($0,0) }).prefix(161).map {
            Float(320*sqrt(Double($0.x*$0.x+$0.y*$0.y)))
        }
    }

    private func bank(_ signal: [Float], centers: [Int], weights: [Float]) -> [Float] {
        var result = [Float](repeating: 0,count: centers.count)
        for i in 0..<centers.count-1 {
            let span = centers[i]..<centers[i+1]
            for k in span {
                let frac = Float(span.upperBound-k)/Float(span.count)
                result[i] += weights[i]*frac*signal[k]; result[i+1] += weights[i+1]*(1-frac)*signal[k]
            }
        }
        result[result.count-1] += weights.last!*signal[centers.last!]
        return result
    }

    mutating func enhance(_ samples: [Int], frame: SILKFrame, lpc: [[Int]], gains: [Int], bits: Int) -> [Int] {
        typealias T = OSCETables
        let raw = samples.map { Float($0)/32768 }, full = history+raw
        let periods = frame.type == 2 ? frame.pitch : [Int](repeating: 7,count: 4)
        let scales = noLACE ? T.nolaceScales : T.laceScales
        bitAverage = 0.9*bitAverage+0.1*Float(bits)
        let maximum = Float(log(650.0)), center = (maximum+Float(log(50.0)))/2
        var bitFeatures = [Float]()
        for bitCount in [Float(bits),bitAverage] {
            let logged = Float(log(Double(max(bitCount,Float.leastNormalMagnitude))))
            let value = min(logged,maximum)-center
            for scale in scales { bitFeatures.append(Float(sin(Double(value*scale-0.5)))) }
        }
        var frameFeatures = [Float](), clean = [Float](), noisy = [Float]()
        for k in 0..<4 {
            let start = 350+k*80, lag = periods[k]
            if k.isMultiple(of: 2) {
                var filter = [Float](repeating: 0,count: 320)
                filter[0] = 1
                for (j,a) in lpc[k/2].enumerated() { filter[j+1] = -Float(a)/4096 }
                clean = bank(spectrum(filter).map { 1/($0+1e-9) },centers: T.cleanCenters,weights: T.cleanWeights)
                    .map { Float(0.3*log(Double($0+1e-9))) }
                let windowed = zip(full[start-160..<start+160],T.window).map(*)
                noisy = LPCNetAnalysis.transform(bank(spectrum(windowed),centers: T.noisyCenters,weights: T.noisyWeights)
                    .map { Float(log(Double($0+1e-9))) },inverse: false)
            }
            var f = clean+noisy
            for delta in -2...2 {
                var xx: Float = 0, yy: Float = 0, xy: Float = 0
                for i in start..<start+80 {
                    let x = full[i], y = full[i-lag+delta]; xx += x*x; yy += y*y; xy += x*y
                }
                f.append(Float(Double(xy)/sqrt(Double(xx*yy+1e-9))))
            }
            f += frame.type == 2 ? frame.ltp[k].map { Float($0)/16384 } : [Float](repeating: 0,count: 5)
            f.append(Float(log(Double(Float(gains[k])/65536+1e-9))))
            frameFeatures += fnet1(f+embedding[64*lag..<64*(lag+1)]+bitFeatures).map(NeuralLayer.tanh)
        }
        history = Array(full.suffix(350))
        let activations = transpose(fnet2.convolve(frameFeatures,memory: &convMemory)).map(NeuralLayer.tanh)
        let emphasis = raw.map { x -> Float in
            defer { preemphasis = x }
            return x-0.85*preemphasis
        }
        var enhanced = [Float]()
        for k in 0..<4 {
            gru.update(&recurrence,input: Array(activations[dimensions*k..<dimensions*(k+1)]))
            var f = recurrence, x = Array(emphasis[80*k..<80*(k+1)])
            for i in combs.indices {
                x = combs[i].filter(x,features: f,lag: periods[k])
                if noLACE { f = post[i].convolve(f,memory: &postMemory[i]) }
            }
            for i in convolutions.indices {
                if i > 0 {
                    let shaped = shapes[i-1].filter(Array(x.suffix(80)),features: f)
                    x.replaceSubrange(80..<160,with: shaped)
                }
                x = convolutions[i].filter(x,features: f)
                if i+2 < post.count { f = post[i+2].convolve(f,memory: &postMemory[i+2]) }
            }
            for value in x { deemphasis = value+0.85*deemphasis; enhanced.append(deemphasis) }
        }
        if resetFrames == 2 { enhanced = raw }
        else if resetFrames == 1 {
            for i in 0..<160 { enhanced[i] = T.window[i]*enhanced[i]+(1-T.window[i])*raw[i] }
        }
        resetFrames = max(0,resetFrames-1)
        return enhanced.map { Int(min(32767,max(-32767,$0*32768)).rounded(.toNearestOrEven)) }
    }

    mutating func archive(_ ar: inout SpeechStateArchive) {
        ar.integers(&resetFrames); ar.float(&preemphasis); ar.float(&deemphasis); ar.float(&bitAverage)
        ar.array(&history); ar.matrix(&postMemory); ar.array(&recurrence); ar.array(&convMemory)
        for i in combs.indices { combs[i].archive(&ar) }
        for i in convolutions.indices { convolutions[i].archive(&ar) }
        for i in shapes.indices { shapes[i].archive(&ar) }
    }
    static let capacity: Int = {
        var state = try! noLace.get(), archive = SpeechStateArchive()
        state.archive(&archive)
        return archive.output.count
    }()
}
#endif
