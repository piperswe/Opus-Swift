// Floating-point analysis with the 1.5.2 SILK codebooks and entropy representation.
import Foundation

struct SILKFrameEncoder: Sendable {
    typealias T = SILKTables
    var quantizers = [SILKNoiseQuantizer(), SILKNoiseQuantizer()]
    var analysisBuffers = [SILKAnalysisBuffer(), SILKAnalysisBuffer()]
    var smoothedTilt: [Float] = [0,0]
    var frameSeeds = [0,0]
    var frequencies = [[Int](),[Int]()]
    var previousMidOnly = false
    var previousMidOffset = 0
    var excessBits = 0
    var gainIndex = [10,10]
    var previousMid = [Float]()
    var resamplers = [SILKResampler(), SILKResampler()]
    var activity = [SILKVoiceActivity(), SILKVoiceActivity()]
    var stereo = SILKStereoAnalysis()
    var previousIndices = SILKStereoAnalysis.Indices()
    var previousActivity = 0
    var internalRate = 0
    var inputChannels = 0

    private struct Prediction {
        let spectrum: SILKSpectralQuantizer.Result
        let coefficients: [[Float]]
        let interpolation: Int
        let gainsQ16: [Int]
        let shaping: SILKNoiseGains.Shaping
    }

    private static func prediction(_ input: [Float], previous: [Float], rate: Int,
                                   complexity: Int, activity: Int, firstFrame: Bool, previousSpectrum: [Int] = [], noise: SILKNoiseGains.Result? = nil) -> Prediction {
        let order = rate == 16 ? 16 : 10, subframeLength = rate*5
        let blocks = input.count/subframeLength
        let signal = previous.suffix(order)+input
        let start = signal.startIndex
        var analysis = [Float]()
        for k in 0..<blocks {
            let offset = start+k*subframeLength
            let inverseGain = 1/(noise?.gains[k] ?? 1)
            analysis += signal[offset..<(offset+order+subframeLength)].map { $0*inverseGain }
        }
        let minimumGain: Float = firstFrame ? 0.01 : 0.0001/(0.25+0.75*(noise?.codingQuality ?? 1))
        let previousSpectrum = complexity >= 4 && !firstFrame ? previousSpectrum : []
        let (frequencies, factor) = SILKLinearPrediction.analyzeSpectrum(analysis, order: order, blocks: blocks,
                                                                        minimumGain: minimumGain, previous: previousSpectrum)
        var mu = 3146 + ((-268434*activity) >> 16)
        if blocks == 2 { mu += mu >> 1 }
        let survivors = [2,3,2,4,6,6,8,8,16,16,16][complexity]
        let spectrum = SILKSpectralQuantizer.quantize(frequencies, mu: mu, survivors: survivors,
                                                      signalType: activity >= 13 ? 1 : 0, previous: previousSpectrum, factor: factor)
        let second = SILKLinearPrediction.coefficients(spectrum.frequencies).map { Float($0)/4096 }
        let mixed = factor == 4 ? [] : SILKLinearPrediction.interpolate(from: previousSpectrum, to: spectrum.frequencies, factor: factor)
        let first = factor == 4 ? second : SILKLinearPrediction.coefficients(mixed).map { Float($0)/4096 }
        let coefficients = [first,second]
        let gains = noise.map { SILKNoiseGains.residualGains(analysis, coefficients: coefficients, subframe: subframeLength, noise: $0) } ?? []
        let shaping = noise?.shaping ?? SILKNoiseGains.Shaping(arQ13: Array(repeating: [0,0], count: blocks), warpQ16: 0,
                                                              tilt: .init(repeating: 0, count: blocks), lfAR: 0, lfMA: 0, lambda: 1, states: 1)
        return Prediction(spectrum: spectrum, coefficients: coefficients, interpolation: factor, gainsQ16: gains, shaping: shaping)
    }

    private struct Attempt {
        var coder: RangeEncoder
        let state: SILKNoiseQuantizer
        var gains: SILKNoiseGains.Quantized
        let seed: Int, offset: Int
        let pulses: [Int]
    }

    private static func write(_ candidate: Prediction, gains: SILKNoiseGains.Quantized, active: Bool, rate: Int,
                              offset: Int, seed: Int, pulses: [Int], coder: inout RangeEncoder) {
        let index = candidate.spectrum.first, order = candidate.coefficients[0].count, subframes = gains.symbols.count
        let type = active ? 1 : 0
        coder.silkSymbol(offset,active ? T.type_offset_VAD_iCDF : T.type_offset_no_VAD_iCDF)
        let gain = gains.symbols[0]
        coder.silkSymbol(gain/8,T.gain_iCDF,offset: 8*type)
        coder.silkSymbol(gain%8,T.uniform8_iCDF)
        for delta in gains.symbols.dropFirst() { coder.silkSymbol(delta,T.delta_gain_iCDF) }
        let wide = rate == 16
        coder.silkSymbol(index,wide ? T.NLSF_CB1_iCDF_WB : T.NLSF_CB1_iCDF_NB_MB)
        let selection = wide ? T.NLSF_CB2_SELECT_WB : T.NLSF_CB2_SELECT_NB_MB
        let tables = wide ? T.NLSF_CB2_iCDF_WB : T.NLSF_CB2_iCDF_NB_MB
        for i in 0..<order {
            let selector = selection[(index*order+i)/2] >> ((i&1)*4)
            let symbol = candidate.spectrum.residuals[i]
            coder.silkSymbol(min(8, max(0, symbol+4)), tables, offset: ((selector >> 1)&7)*9)
            if abs(symbol) >= 4 { coder.silkSymbol(abs(symbol)-4, T.NLSF_EXT_iCDF) }
        }
        if subframes == 4 { coder.silkSymbol(candidate.interpolation,T.NLSF_interpolation_factor_iCDF) }
        coder.silkSymbol(seed,T.uniform4_iCDF)
        coder.silkPulses(pulses,type: type,offset: offset)
    }

    private func component(_ input: [Float], channel: Int, rate: Int, gains: SILKNoiseGains.Quantized, active: Bool,
                           candidate: Prediction, initialSeed: Int, offset: Int, penalty: Float = 0, coder: RangeEncoder) -> Attempt {
        var state = quantizers[channel], output = coder
        let result = state.quantize(input, gains: gains.steps, coefficients: candidate.coefficients, shaping: candidate.shaping,
                                    initialSeed: initialSeed, offset: offset, extraLambda: penalty)
        Self.write(candidate, gains: gains, active: active, rate: rate, offset: offset, seed: result.seed, pulses: result.pulses, coder: &output)
        return Attempt(coder: output, state: state, gains: gains, seed: result.seed, offset: offset, pulses: result.pulses)
    }

    private func fit(_ input: [Float], candidate: Prediction, channel: Int, rate: Int, active: Bool, initialOffset: Int,
                     limit: Int, fill: Bool, coder: RangeEncoder) throws -> Attempt {
        let blocks = input.count/(5*rate), previous = gainIndex[channel], raw = candidate.gainsQ16
        var q = SILKNoiseGains.quantize(raw, previous: previous, conditional: false)
        var lower: (trial: Attempt, mult: Int)?, upper: (trial: Attempt, mult: Int)?
        var multiplier = 256, offset = initialOffset
        let baseLambda = candidate.shaping.lambda
        var lambda = baseLambda+0.8*Float(offset == 0 ? 100 : 240)/1024
        var bestSum = [Int](repeating: Int.max, count: blocks), bestMult = [Int](repeating: 256, count: blocks)
        var locked = [Bool](repeating: false, count: blocks)
        for iteration in 0...6 {
            var trial: Attempt
            if let lower, lower.trial.gains.symbols == q.symbols { trial = lower.trial }
            else if let upper, upper.trial.gains.symbols == q.symbols { trial = upper.trial }
            else {
                let current = baseLambda+0.8*Float(offset == 0 ? 100 : 240)/1024
                trial = component(input, channel: channel, rate: rate, gains: q, active: active, candidate: candidate,
                                  initialSeed: frameSeeds[channel], offset: offset, penalty: lambda-current, coder: coder)
            }
            let bits = trial.coder.tell
            if iteration == 6 {
                if let lower, bits > limit || lower.trial.gains.symbols == trial.gains.symbols { return lower.trial }
                if bits > limit {
                    trial.gains = .init(constant: previous, blocks: blocks)
                    trial.coder = coder
                    Self.write(candidate, gains: trial.gains, active: active, rate: rate, offset: trial.offset,
                               seed: trial.seed, pulses: .init(repeating: 0, count: input.count), coder: &trial.coder)
                }
                if trial.coder.failed || trial.coder.tell > limit { throw OpusError.bufferTooSmall }
                return trial
            }
            if bits > limit {
                if lower == nil && iteration >= 2 {
                    lambda = max(1.5,lambda*1.5); offset = 0; upper = nil
                } else { upper = (trial,multiplier) }
                if lower == nil {
                    for k in 0..<blocks {
                        let start = k*5*rate, stop = start+5*rate
                        let sum = trial.pulses[start..<stop].reduce(0) { $0+abs($1) }
                        if !locked[k] && sum < bestSum[k] { bestSum[k] = sum; bestMult[k] = multiplier }
                        else { locked[k] = true }
                    }
                }
            } else if (!fill && iteration == 0) || bits >= limit-(fill ? 5 : limit/4) { return trial }
            else { lower = (trial,multiplier) }

            if let lower, let upper {
                let gap = upper.mult-lower.mult
                let adjustment = gap*(limit-lower.trial.coder.tell)/(upper.trial.coder.tell-lower.trial.coder.tell)
                multiplier = min(lower.mult+(gap >> 2),max(upper.mult-(gap >> 2),lower.mult+adjustment))
            } else {
                multiplier = bits > limit ? min(1024,multiplier*3/2) : max(64,multiplier*4/5)
            }
            let scaled = raw.indices.map { k in
                let value = locked[k] ? bestMult[k] : multiplier
                return min(Int(Int32.max), ((raw[k]*value) >> 16) << 8)
            }
            q = SILKNoiseGains.quantize(scaled, previous: previous, conditional: false)
        }
        throw OpusError.internalError
    }

    mutating func encode(_ pcm: [Float], sampleRate: Int, channels: Int, internalRate: Int, complexity: Int, capacity: Int, maxBits: Int, bitrate: Int, cbr: Bool, toMono: Bool, fec: Bool) throws -> (UInt8,RangeEncoder) {
        let rate = min(internalRate,sampleRate/1000), count = pcm.count/channels*rate*1000/sampleRate
        let duration = pcm.count/channels*1000/sampleRate
        let header = UInt8((rate == 16 ? 64 : (rate == 12 ? 32 : 0))+(duration == 20 ? 8 : 0)+(channels-1)*4)
        let firstFrame = self.internalRate != rate || previousMid.isEmpty
        if self.internalRate != rate {
            for ch in 0..<channels {
                analysisBuffers[ch].changeRate(from: self.internalRate, to: rate, apiRate: sampleRate/1000,
                                               resampler: &resamplers[ch])
            }
            quantizers = [SILKNoiseQuantizer(),SILKNoiseQuantizer()]
            gainIndex = [10,10]
            smoothedTilt = [0,0]
            frequencies = [[],[]]
            previousMid.removeAll()
            self.internalRate = rate
        }
        if channels == 2 && inputChannels != 2 {
            resamplers[1] = resamplers[0]
            analysisBuffers[1] = SILKAnalysisBuffer()
            activity[1] = SILKVoiceActivity()
            quantizers[1] = SILKNoiseQuantizer()
            gainIndex[1] = 10
            smoothedTilt[1] = 0
            frequencies[1] = []
            frameSeeds[1] = 0
            let mid = stereo.midMemory
            stereo = SILKStereoAnalysis()
            stereo.midMemory = mid
        }
        inputChannels = channels
        var samples = [[Int]]()
        for ch in 0..<channels {
            let channelInput = stride(from: ch,to: pcm.count,by: channels).map { index in
                Int(Int16(clamping: Int((32768*min(1,max(-1,pcm[index]))).rounded(.toNearestOrEven))))
            }
            let converted = resamplers[ch].process(channelInput,from: sampleRate/1000,to: rate,encoding: true)
            samples.append(converted)
        }
        var indices = SILKStereoAnalysis.Indices(), midOnly = false
        let frameBits = bitrate*duration/1000
        let targetRate = min(max(5000, frameBits*(1000/duration)-2*excessBits), max(5000,bitrate))
        var rates = [targetRate,0]
        if channels == 2 {
            let analysis = stereo.convert(samples[0], samples[1], rate: rate, bitrate: targetRate,
                                          activity: previousActivity, toMono: toMono)
            samples = [analysis.mid, analysis.side]
            indices = analysis.indices
            rates = analysis.rates
            midOnly = analysis.midOnly
        } else { samples[0] = stereo.mono(samples[0]) }
        let coded = midOnly ? 1 : channels
        if coded == 2 && previousMidOnly {
            quantizers[1] = SILKNoiseQuantizer()
            gainIndex[1] = 10
            smoothedTilt[1] = 0
            frequencies[1] = []
        }
        let frames = (0..<coded).map { analysisBuffers[$0].frame(samples[$0], rate: rate) }
        let activityResults = (0..<coded).map { activity[$0].analyze(samples[$0], rate: rate) }
        let activityLevels = samples.indices.map { $0 < coded ? activityResults[$0].activity : 0 }
        previousActivity = activityLevels[0]
        var active = activityLevels.map { $0 >= 13 }
        if midOnly { active[1] = false }
        var coder = RangeEncoder(capacity: capacity)
        let hasFEC = fec && previousMid.count == count && previousMid.contains { abs($0)>1 }
        for (ch,flag) in active.enumerated() {
            coder.encodeBit(flag,logProbability: 1); coder.encodeBit(ch == 0 && hasFEC,logProbability: 1)
        }
        if hasFEC {
            if channels == 2 {
                previousIndices.encode(&coder)
                coder.silkSymbol(1,T.stereo_only_code_mid_iCDF)
            }
            let prior = SILKFrameEncoder()
            let coefficients = Self.prediction(previousMid, previous: .init(repeating: 0, count: 16), rate: rate, complexity: complexity, activity: 255, firstFrame: true)
            let startGain = min(63,gainIndex[0]+10), limit = maxBits/2
            var redundancy = coder
            for gain in startGain...63 {
                redundancy = coder
                redundancy = prior.component(previousMid, channel: 0, rate: rate, gains: .init(constant: gain, blocks: count/(5*rate)),
                                    active: true, candidate: coefficients, initialSeed: (frameSeeds[0]+3)&3,
                                    offset: previousMidOffset, penalty: 1.75, coder: redundancy).coder
                if !redundancy.failed && redundancy.tell <= limit { break }
            }
            coder = redundancy
        }
        if channels == 2 {
            indices.encode(&coder)
            if !active[1] { coder.silkSymbol(midOnly ? 1 : 0,T.stereo_only_code_mid_iCDF) }
        }
        for ch in 0..<coded {
            let target = frames[ch].signal
            let pitch = SILKPitchAnalysis.filter(Array(frames[ch].window.dropLast(3*rate)), rate: rate, complexity: complexity)
            let noise = SILKNoiseGains.analyze(frames[ch].window, rate: rate, complexity: complexity,
                                               bitrate: rates[ch], cbr: cbr, activity: activityLevels[ch],
                                               bandQuality: activityResults[ch].quality, predictionGain: pitch.gain, previousTilt: smoothedTilt[ch])
            smoothedTilt[ch] = noise.shaping.tilt.last!
            let coefficients = Self.prediction(target, previous: frames[ch].history, rate: rate, complexity: complexity,
                                               activity: activityLevels[ch], firstFrame: firstFrame || (ch == 1 && previousMidOnly),
                                               previousSpectrum: frequencies[ch], noise: noise)
            let offset = SILKPitchAnalysis.unvoicedOffset(pitch.residual, rate: rate)
            let midWithSide = ch == 0 && coded == 2 && rates[1] > 0
            let limit = midWithSide ? maxBits-maxBits/2 : maxBits
            let best = try fit(target, candidate: coefficients, channel: ch, rate: rate, active: active[ch],
                               initialOffset: offset, limit: limit, fill: cbr && !midWithSide, coder: coder)
            if ch == 0 { previousMidOffset = best.offset }
            coder = best.coder; quantizers[ch] = best.state; gainIndex[ch] = best.gains.last
            frequencies[ch] = coefficients.spectrum.frequencies
            frameSeeds[ch] = (frameSeeds[ch]+1)&3
        }
        excessBits = min(10000,max(0,excessBits+((coder.tell+7)/8)*8-frameBits))
        previousMidOnly = midOnly
        previousIndices = indices
        previousMid = frames[0].signal
        return (header,coder)
    }
}
