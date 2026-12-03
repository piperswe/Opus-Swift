#if DRED
// Recurrent encoder, resampling and quantization from dred_rdovae_enc.c and dred_encoder.c.
import Foundation
import OpusDREDWeights
import OpusNeural

struct RedundancyEncoder: Sendable {
    static let initial = Result { try RedundancyEncoder() }
    let dense: NeuralLayer, latent: NeuralLayer, hidden: NeuralLayer, state: NeuralLayer
    let gru: [NeuralGRU], conv: [NeuralLayer]
    var memory = Array(repeating: [Float](repeating: 0,count: 64),count: 5)
    var history = (0..<5).map { [Float](repeating: 0,count: (128+160*$0)*($0 == 0 ? 1 : 2)) }
    var filter = [Float](repeating: 0,count: 9), input = [Float](repeating: 0,count: 320), fill = 11
    var analysis: LPCNetAnalysis
    var states = Array(repeating: [Float](repeating: 0,count: 19),count: 52)
    var latents = Array(repeating: [Float](repeating: 0,count: 21),count: 52)
    var activity = [Float](repeating: 0,count: 416)
    var length = 0, frameOffset = 0, latentOffset = 0, lastExtra = 0

    init() throws {
        let w = try NeuralWeights(DREDWeights.load())
        dense = try w.layer("enc_dense1",inputs: 40,outputs: 64)
        latent = try w.layer("enc_zdense",inputs: 864,outputs: 24)
        hidden = try w.layer("gdense1",inputs: 864,outputs: 128)
        state = try w.layer("gdense2",inputs: 128,outputs: 24)
        gru = try (0..<5).map { try NeuralGRU(weights: w,name: "enc_gru\($0+1)",inputs: 64+160*$0,size: 64) }
        conv = try (0..<5).map { try w.layer("enc_conv\($0+1)",inputs: (128+160*$0)*2,outputs: 96) }
        analysis = try LPCNetAnalysis()
    }

    mutating func process(_ pcm: [Float], rate: Int, channels: Int, delay: Int, active: Bool?) throws {
        let up = rate == 12000 ? 4 : (rate == 8000 || rate == 24000 ? 2 : 1)
        let down = rate == 12000 || rate == 24000 || rate == 48000 ? 3 : 1
        frameOffset = Int(floor(Double(60+delay*16000/rate-fill)/40))
        latentOffset = 0
        var pos = 0
        let frames = pcm.count/channels
        let blockSize = rate/50
        // dred_compute_latents advances the source pointer by one sample per frame
        // after each 20 ms block, including for interleaved stereo input.
        for start in stride(from: 0, to: frames, by: blockSize) {
            let count = min(blockSize,frames-start)
            for index in stride(from: start, to: start+count*channels, by: channels) {
                let mix = channels == 1 ? pcm[index] : 0.5*(pcm[index]+pcm[index+1])
                let scaled = min(32767,max(-32768,(32768*Float(up)*mix).rounded(.toNearestOrEven)))
                for phase in 0..<up {
                    var x = phase == 0 ? scaled : 0
                    if rate != 16000 {
                        let (b0,b,a) = DREDResampling.filters[rate == 8000 ? 2 : (rate == 12000 ? 1 : 0)]
                        let y = x*b0+filter[0]
                        for k in 0..<8 { filter[k] = filter[k+1]+b[k]*x-a[k]*y }
                        x = y
                    }
                    if pos.isMultiple(of: down) {
                        input[fill] = x; fill += 1
                        if fill == 320 {
                            let first = try analysis.analyze(Array(input.prefix(160))).prefix(20)
                            let second = try analysis.analyze(Array(input.suffix(160))).prefix(20)
                            var features = dense(Array(first+second)).map(NeuralLayer.tanh)
                            for stage in 0..<5 {
                                gru[stage].update(&memory[stage],input: features)
                                features += memory[stage]
                                let old = history[stage].prefix(features.count)
                                history[stage] = Array(history[stage].dropFirst(features.count))+features
                                features += conv[stage](Array(old)+features).map(NeuralLayer.tanh)
                            }
                            latents.removeLast(); latents.insert(Array(latent(features).prefix(21)),at: 0)
                            states.removeLast(); states.insert(Array(state(hidden(features).map(NeuralLayer.tanh)).prefix(19)),at: 0)
                            length = min(52,length+1); fill = 0
                            if frameOffset < 6 { frameOffset += 8 } else { latentOffset += 1 }
                        }
                    }
                    pos += 1
                }
            }
        }
        let ticks = pcm.count/channels*400/rate
        // The byte history stores VAD_NO_DECISION (-1) as 255. Only 1 marks voice.
        let decision: Float = active.map { $0 ? 1 : 0 } ?? 255
        activity = Array(repeating: decision,count: ticks)+activity.dropLast(ticks)
    }

    mutating func clearAvailableHistory() {
        // opus_encode_frame_native invalidates the latents and clears DRED_MAX_FRAMES activity entries.
        length = 0
        for index in 0..<104 { activity[index] = 0 }
    }

    private func voiced(_ index: Int) -> Bool { activity[8*index..<8*index+16].contains(1) }

    mutating func payload(chunks: Int, capacity: Int, q0: Int, delta: Int) -> [UInt8] {
        guard chunks > 0, capacity >= 8 else { return [] }
        var start = latentOffset, extra = 0
        let delayed = activity[0] != 0 && lastExtra > 0
        if delayed { start = lastExtra; lastExtra = 0 }
        // Each voice decision spans two 20 ms latents (sixteen 2.5 ms activity ticks).
        let availableWindows = min(length, activity.count / 8 - 1)
        while start < availableWindows && !voiced(start) { start += 1; extra += 1 }
        if !delayed { lastExtra = extra }
        guard start+1 < length else { return [] }
        var coder = RangeEncoder(capacity: capacity)
        coder.encodeUInt(UInt32(q0),total: 16); coder.encodeUInt(UInt32(delta),total: 8)
        let offset = 16-frameOffset+extra*8
        coder.encodeUInt(offset > 31 ? 1 : 0,total: 2)
        if offset > 31 { coder.encodeUInt(UInt32(offset >> 5),total: 256) }
        coder.encodeUInt(UInt32(offset & 31),total: 32)
        if q0 < 14 && delta > 0 { coder.encode(0,UInt32(14-q0),total: UInt32(2*(14-q0))) }
        typealias Q = DREDQuantizers
        func vector(_ x: [Float], _ q: Int, _ scale: [Int], _ dead: [Int], _ r: [Int], _ p0: [Int]) {
            for (i,v) in x.enumerated() {
                let k = q*x.count+i
                if r[k] == 0 || p0[k] == 255 { continue }
                let dz = Float(dead[k])/256, scaled = v*Float(scale[k])/256
                let y = Int(floor(0.5+scaled-dz*NeuralLayer.tanh(scaled/(dz+0.1))))
                let nonzero = 32768-(p0[k] << 7)
                coder.encodeSymbol(y == 0 ? 0 : (y > 0 ? 1 : 2),icdf: [nonzero,nonzero/2,0],bits: 15)
                if y != 0 {
                    let decay = r[k] << 7
                    var table = [max(7,decay)]
                    for j in 1..<7 { table.append(max(7-j,(table[j-1]*decay) >> 15)) }
                    table.append(0)
                    var value = abs(y)-1
                    while value >= 0 { coder.encodeSymbol(min(7,value),icdf: table,bits: 15); value -= 7 }
                }
            }
        }
        vector(states[start],q0,Q.stateScale,Q.stateDeadZone,Q.stateDecay,Q.stateZero)
        var accepted: RangeEncoder?, previousVoice = false
        for i in stride(from: 0,to: min(2*chunks,length-start-1),by: 2) {
            let q = min(15,q0+([0,2,3,4,6,8,12,16][delta]*(i/2)+8)/16)
            vector(latents[start+i],q,Q.latentScale,Q.latentDeadZone,Q.latentDecay,Q.latentZero)
            if coder.tell > 8*capacity { break }
            let active = voiced(start+i)
            if (active || previousVoice) && (extra == 0 || i > 0) { accepted = coder }
            previousVoice = active
        }
        guard var final = accepted else { return [] }
        final.shrink(to: (final.tell+7)/8); final.finish()
        return [68,10]+final.buffer
    }

    struct Budget {
        let bitrate: Int, targetChunks: Int, q0: Int, delta: Int
    }

    static func budget(rate: Int, percent: Int, fec: Bool, frames: Int, sampleRate: Int, chunks: Int) -> Budget {
        let bits: [Float] = [73.2,68.1,62.5,57,51.5,45.7,39.9,32.4,26.4,20.4,16.3,13,9.3,8.2,7.2,6.4]
        let available = max(0,rate-(fec ? 20000 : 12000))
        let q0 = min(15,max(4,51-3*(Int.bitWidth-max(1,available).leadingZeroBitCount)))
        let delta = available > 36000 ? 3 : 5
        let share: Float = fec ? min(0.7,Float(3*percent)/100) : (percent > 5 ? min(0.8,0.55+Float(percent)/100) : Float(12*percent)/100)
        let fraction = share/(share+(1-share)*Float(frames*50)/Float(sampleRate))
        let targetRate = Int(fraction*Float(available))
        let target = targetRate*frames/sampleRate
        var estimated: Float = 90+bits[q0], affordable = 0
        for i in 0..<chunks {
            estimated += bits[min(15,q0+((delta == 3 ? 4 : 8)*i+8)/16)]
            if estimated < Float(target) { affordable = i+1 }
        }
        let rate = affordable >= 2 ? min(targetRate,Int(floor(estimated+0.5))*sampleRate/frames) : 0
        return Budget(bitrate: rate,targetChunks: affordable,q0: q0,delta: delta)
    }

    mutating func archive(_ ar: inout SpeechStateArchive) {
        ar.matrix(&memory); ar.matrix(&history); ar.array(&filter); ar.array(&input); ar.integers(&fill)
        analysis.archive(&ar); ar.matrix(&states); ar.matrix(&latents); ar.array(&activity)
        ar.integers(&length); ar.integers(&frameOffset); ar.integers(&latentOffset); ar.integers(&lastExtra)
    }
    static let storageWords: Int = {
        var prototype = try! initial.get(), ar = SpeechStateArchive()
        prototype.archive(&ar)
        return ar.output.count
    }()
}
#endif
