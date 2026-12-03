// Input history and shaping lookahead from silk/float/encode_frame_FLP.c
// and silk/control_codec.c. Copyright 2006-2011 Skype Limited. See LICENSE.
struct SILKAnalysisBuffer: Sendable {
    static let capacity = 45*16
    var samples = [Float](repeating: 0, count: capacity)
    var lastDuration = 0

    mutating func changeRate(from old: Int, to new: Int, apiRate: Int, resampler: inout SILKResampler) {
        resampler = SILKResampler()
        guard old > 0, lastDuration > 0 else { return }
        let duration = lastDuration*2 + 5
        let oldSamples = samples.prefix(duration*old).map { Int(Int16(clamping: Int($0.rounded(.toNearestOrEven)))) }
        var toAPI = SILKResampler()
        let intermediate = toAPI.process(oldSamples, from: old, to: apiRate)
        let newSamples = resampler.process(intermediate, from: apiRate, to: new, encoding: true)
        samples.replaceSubrange(0..<newSamples.count, with: newSamples.map(Float.init))
    }

    mutating func frame(_ input: [Int], rate: Int) -> (history: [Float], signal: [Float], window: [Float]) {
        let start = 20*rate, write = start + 5*rate
        samples.replaceSubrange(write..<write+input.count, with: input.map(Float.init))
        #if !FixedPoint
        for i in 0..<8 {
            samples[write+i*(input.count/8)] += Float(1-(i & 2))*1e-6
        }
        #endif
        let history = Array(samples[start-16..<start])
        let signal = Array(samples[start..<start+input.count])
        let window = Array(samples.prefix(write+input.count))
        let retained = samples[input.count..<input.count+write]
        samples.replaceSubrange(0..<write, with: retained)
        lastDuration = input.count/rate
        return (history,signal,window)
    }
}
