// Floating-point analysis with the 1.5.2 SILK codebooks and entropy representation.
import Foundation

struct SILKFrameEncoder: Sendable {
    typealias T = SILKTables
    var memory = Array(repeating: [Float](repeating: 0,count: 16),count: 2)
    var analysisBuffers = [SILKAnalysisBuffer(), SILKAnalysisBuffer()]
    var frameSeeds = [0,0]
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
        let coefficients: [Float]
    }

    private static func prediction(_ input: [Float], previous: [Float], rate: Int,
                                   complexity: Int, activity: Int, firstFrame: Bool) -> Prediction {
        let order = rate == 16 ? 16 : 10, subframeLength = rate*5
        let blocks = input.count/subframeLength
        let signal = previous.suffix(order)+input
        let start = signal.startIndex
        var analysis = [Float]()
        for k in 0..<blocks {
            let offset = start+k*subframeLength
            analysis += signal[offset..<(offset+order+subframeLength)]
        }
        let (a, _) = SILKLinearPrediction.burg(analysis, order: order, blocks: blocks,
                                             minimumInverseGain: firstFrame ? 0.01 : 0.0001)
        let frequencies = SILKLinearPrediction.spectralFrequencies(a.map { Int(($0*65536).rounded(.toNearestOrEven)) })
        var mu = 3146 + ((-268435*activity) >> 16)
        if blocks == 2 { mu += mu >> 1 }
        let survivors = [2,3,2,4,6,6,8,8,16,16,16][complexity]
        let spectrum = SILKSpectralQuantizer.quantize(frequencies, mu: mu, survivors: survivors,
                                                      signalType: activity >= 13 ? 1 : 0)
        return Prediction(spectrum: spectrum, coefficients: SILKLinearPrediction.coefficients(spectrum.frequencies).map { Float($0)/4096 })
    }

    private static let levels = (0..<64).map { index -> Float in
        let log = 2090+((1907825*index) >> 16), fract = log&127
        let base = 1 << (log >> 7)
        let scaled = base+(base >> 7)*(fract+((fract*(128-fract) * -174) >> 16))
        return Float(min(Int(Int32.max),scaled))/65536
    }

    private func component(_ input: [Float], channel: Int, rate: Int, gain: Int, active: Bool,
                           candidate: Prediction, initialSeed: Int, offset: Int, penalty: Float = 0, coder: inout RangeEncoder) -> [Float] {
        let index = candidate.spectrum.first, a = candidate.coefficients, order = a.count, subframes = input.count/(5*rate)
        let type = active ? 1 : 0
        coder.silkSymbol(offset,active ? T.type_offset_VAD_iCDF : T.type_offset_no_VAD_iCDF)
        coder.silkSymbol(gain/8,T.gain_iCDF,offset: 8*type)
        coder.silkSymbol(gain%8,T.uniform8_iCDF)
        for _ in 1..<subframes { coder.silkSymbol(4,T.delta_gain_iCDF) }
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
        if subframes == 4 { coder.silkSymbol(4,T.NLSF_interpolation_factor_iCDF) }
        coder.silkSymbol(initialSeed,T.uniform4_iCDF)
        let step = Self.levels[gain], offsetQ10 = offset == 0 ? 100 : 240
        var seed = Int32(initialSeed), history = memory[channel], pulses = [Int]()
        for x in input {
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

    mutating func encode(_ pcm: [Float], sampleRate: Int, channels: Int, internalRate: Int, complexity: Int, capacity: Int, budget: Int, bitrate: Int, toMono: Bool, fec: Bool) throws -> (UInt8,RangeEncoder) {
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
            previousMid.removeAll()
            self.internalRate = rate
        }
        if channels == 2 && inputChannels != 2 {
            resamplers[1] = resamplers[0]
            analysisBuffers[1] = SILKAnalysisBuffer()
            activity[1] = SILKVoiceActivity()
            memory[1] = .init(repeating: 0, count: 16)
            gainIndex[1] = 10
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
        }
        let frames = (0..<coded).map { analysisBuffers[$0].frame(samples[$0], rate: rate) }
        let activityLevels = samples.indices.map { ch in
            ch < coded ? activity[ch].analyze(samples[ch],rate: rate).activity : 0
        }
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
            let gain = min(63,gainIndex[0]+10)
            _ = prior.component(previousMid,channel: 0,rate: rate,gain: gain,active: true,candidate: coefficients,initialSeed: (frameSeeds[0]+3)&3,offset: previousMidOffset,penalty: 1.75,coder: &coder)
        }
        if channels == 2 {
            indices.encode(&coder)
            if !active[1] { coder.silkSymbol(midOnly ? 1 : 0,T.stereo_only_code_mid_iCDF) }
        }
        for ch in 0..<coded {
            let target = frames[ch].signal
            let coefficients = Self.prediction(target, previous: frames[ch].history, rate: rate, complexity: complexity,
                                               activity: activityLevels[ch], firstFrame: firstFrame || (ch == 1 && previousMidOnly))
            let residual = SILKPitchAnalysis.filter(frames[ch].pitchWindow, rate: rate, complexity: complexity).residual
            let offset = SILKPitchAnalysis.unvoicedOffset(residual, rate: rate)
            if ch == 0 { previousMidOffset = offset }
            let remaining = budget*8-3-coder.tell
            let limit = ch == 0 && coded == 2 ? coder.tell + remaining*rates[0]/max(1, rates[0]+rates[1]) : coder.tell+remaining
            var low = max(0,gainIndex[ch]-16), high = 63
            var best: (RangeEncoder,[Float],Int)?
            while low <= high {
                let gain = (low+high)/2
                var trial = coder
                let history = component(target,channel: ch,rate: rate,gain: gain,active: active[ch],candidate: coefficients,initialSeed: frameSeeds[ch],offset: offset,coder: &trial)
                if !trial.failed && trial.tell <= limit {
                    best = (trial,history,gain); high = gain-1
                } else { low = gain+1 }
            }
            if best == nil {
                // At low bitrates trade small residuals for fewer coded pulses.
                // Keep the dither noise floor low by limiting the absolute gain.
                let peak = target.reduce(Float.zero) { max($0,abs($1)) }
                let sparseGain = max(gainIndex[ch]-16,Self.levels.firstIndex { $0 >= peak*0.2 } ?? 63)
                for penalty: Float in [0.5,1,2,4,8,16] {
                    var trial = coder
                    let history = component(target,channel: ch,rate: rate,gain: sparseGain,active: active[ch],
                                            candidate: coefficients,initialSeed: frameSeeds[ch],offset: offset,penalty: penalty,coder: &trial)
                    if !trial.failed && trial.tell <= limit {
                        best = (trial,history,sparseGain)
                        break
                    }
                }
            }
            guard let best else { throw OpusError.bufferTooSmall }
            coder = best.0; memory[ch] = best.1; gainIndex[ch] = best.2
            frameSeeds[ch] = (frameSeeds[ch]+1)&3
        }
        previousMidOnly = midOnly
        previousIndices = indices
        previousMid = frames[0].signal
        return (header,coder)
    }
}
