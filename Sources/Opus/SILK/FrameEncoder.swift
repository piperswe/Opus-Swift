// Floating-point analysis with the 1.5.2 SILK codebooks and entropy representation.
import Foundation

struct SILKFrameEncoder: Sendable {
    typealias T = SILKTables
    var memory = Array(repeating: [Float](repeating: 0,count: 16),count: 2)
    var analysisBuffers = [SILKAnalysisBuffer(), SILKAnalysisBuffer()]
    var frameSeeds = [0,0]
    var frequencies = [[Int](),[Int]()]
    var previousMidOnly = false
    var previousMidOffset = 0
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
        return Prediction(spectrum: spectrum, coefficients: coefficients, interpolation: factor, gainsQ16: gains)
    }

    private func component(_ input: [Float], channel: Int, rate: Int, gains: SILKNoiseGains.Quantized, active: Bool,
                           candidate: Prediction, initialSeed: Int, offset: Int, penalty: Float = 0, coder: inout RangeEncoder) -> [Float] {
        let index = candidate.spectrum.first, order = candidate.coefficients[0].count, subframes = input.count/(5*rate)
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
        coder.silkSymbol(initialSeed,T.uniform4_iCDF)
        let offsetQ10 = offset == 0 ? 100 : 240
        var seed = Int32(initialSeed), history = memory[channel], pulses = [Int]()
        for (i, x) in input.enumerated() {
            let block = i/(5*rate), step = gains.steps[block], a = candidate.coefficients[block/2]
            var pred: Float = 0
            for k in a.indices { pred += a[k]*history[history.count-k-1] }
            seed = seed &* 196314165 &+ 907633515
            let sign: Float = seed < 0 ? -1 : 1
            let target = (x-pred)*sign/step-Float(offsetQ10)/1024
            let biased = max(0,abs(target)+80/1024-penalty)
            let magnitude = min(31,Int(biased.rounded()))
            let pulse = target < 0 ? -magnitude : magnitude
            seed = seed &+ Int32(pulse)
            let q = Float(pulse*1024-pulse.signum()*80+offsetQ10)/1024
            history.append(min(32767,max(-32768,pred+step*sign*q)))
            pulses.append(pulse)
        }
        coder.silkPulses(pulses,type: type,offset: offset)
        return Array(history.suffix(16))
    }

    mutating func encode(_ pcm: [Float], sampleRate: Int, channels: Int, internalRate: Int, complexity: Int, capacity: Int, budget: Int, bitrate: Int, cbr: Bool, toMono: Bool, fec: Bool) throws -> (UInt8,RangeEncoder) {
        let rate = min(internalRate,sampleRate/1000), count = pcm.count/channels*rate*1000/sampleRate
        let duration = pcm.count/channels*1000/sampleRate
        let header = UInt8((rate == 16 ? 64 : (rate == 12 ? 32 : 0))+(duration == 20 ? 8 : 0)+(channels-1)*4)
        let firstFrame = self.internalRate != rate || previousMid.isEmpty
        if self.internalRate != rate {
            for ch in 0..<channels {
                analysisBuffers[ch].changeRate(from: self.internalRate, to: rate, apiRate: sampleRate/1000,
                                               resampler: &resamplers[ch])
            }
            memory = Array(repeating: [Float](repeating: 0, count: 16), count: 2)
            gainIndex = [10,10]
            frequencies = [[],[]]
            previousMid.removeAll()
            self.internalRate = rate
        }
        if channels == 2 && inputChannels != 2 {
            resamplers[1] = resamplers[0]
            analysisBuffers[1] = SILKAnalysisBuffer()
            activity[1] = SILKVoiceActivity()
            memory[1] = .init(repeating: 0, count: 16)
            gainIndex[1] = 10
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
        var rates = [bitrate,0]
        if channels == 2 {
            let analysis = stereo.convert(samples[0], samples[1], rate: rate, bitrate: bitrate,
                                          activity: previousActivity, toMono: toMono)
            samples = [analysis.mid, analysis.side]
            indices = analysis.indices
            rates = analysis.rates
            midOnly = analysis.midOnly
        } else { samples[0] = stereo.mono(samples[0]) }
        let coded = midOnly ? 1 : channels
        if coded == 2 && previousMidOnly {
            memory[1] = .init(repeating: 0, count: 16)
            gainIndex[1] = 10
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
            let coefficients = Self.prediction(previousMid, previous: prior.memory[0], rate: rate, complexity: complexity, activity: 255, firstFrame: true)
            let startGain = min(63,gainIndex[0]+10), limit = budget*8/2
            var redundancy = coder
            for gain in startGain...63 {
                redundancy = coder
                _ = prior.component(previousMid, channel: 0, rate: rate, gains: .init(constant: gain, blocks: count/(5*rate)),
                                    active: true, candidate: coefficients, initialSeed: (frameSeeds[0]+3)&3,
                                    offset: previousMidOffset, penalty: 1.75, coder: &redundancy)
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
            let noise = SILKNoiseGains.analyze(frames[ch].window, rate: rate, complexity: complexity,
                                               bitrate: rates[ch], cbr: cbr, activity: activityLevels[ch],
                                               bandQuality: activityResults[ch].quality)
            let coefficients = Self.prediction(target, previous: frames[ch].history, rate: rate, complexity: complexity,
                                               activity: activityLevels[ch], firstFrame: firstFrame || (ch == 1 && previousMidOnly),
                                               previousSpectrum: frequencies[ch], noise: noise)
            let residual = SILKPitchAnalysis.filter(Array(frames[ch].window.dropLast(3*rate)), rate: rate, complexity: complexity).residual
            let offset = SILKPitchAnalysis.unvoicedOffset(residual, rate: rate)
            if ch == 0 { previousMidOffset = offset }
            let remaining = budget*8-3-coder.tell
            let limit = ch == 0 && coded == 2 ? coder.tell + remaining*rates[0]/max(1, rates[0]+rates[1]) : coder.tell+remaining
            let gains = coefficients.gainsQ16
            var best: (RangeEncoder,[Float],Int)?
            var multiplier = 256, lower = 64, upper = 4096
            for _ in 0..<8 {
                let q = SILKNoiseGains.quantize(gains, previous: gainIndex[ch], conditional: false, multiplierQ8: multiplier)
                var trial = coder
                let history = component(target, channel: ch, rate: rate, gains: q, active: active[ch],
                                        candidate: coefficients, initialSeed: frameSeeds[ch], offset: offset, coder: &trial)
                if !trial.failed && trial.tell <= limit {
                    best = (trial,history,q.last)
                    if !cbr || trial.tell >= limit-5 { break }
                    upper = multiplier-1
                } else { lower = multiplier+1 }
                if lower > upper { break }
                multiplier = (lower+upper)/2
            }
            if best == nil {
                // At low bitrates trade small residuals for fewer coded pulses.
                // Keep the dither noise floor low by limiting the absolute gain.
                let peak = target.reduce(Float.zero) { max($0,abs($1)) }
                let sparseGain = max(gainIndex[ch]-16,(0..<64).first { Float(SILKNoiseGains.levelQ16($0))/65536 >= peak*0.2 } ?? 63)
                for penalty: Float in [0.5,1,2,4,8,16] {
                    var trial = coder
                    let history = component(target,channel: ch,rate: rate,gains: .init(constant: sparseGain, blocks: count/(5*rate)),active: active[ch],
                                            candidate: coefficients,initialSeed: frameSeeds[ch],offset: offset,penalty: penalty,coder: &trial)
                    if !trial.failed && trial.tell <= limit {
                        best = (trial,history,sparseGain)
                        break
                    }
                }
            }
            guard let best else { throw OpusError.bufferTooSmall }
            coder = best.0; memory[ch] = best.1; gainIndex[ch] = best.2
            frequencies[ch] = coefficients.spectrum.frequencies
            frameSeeds[ch] = (frameSeeds[ch]+1)&3
        }
        previousMidOnly = midOnly
        previousIndices = indices
        previousMid = frames[0].signal
        return (header,coder)
    }
}
