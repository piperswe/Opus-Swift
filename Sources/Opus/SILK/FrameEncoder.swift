// Floating-point analysis with the 1.5.2 SILK codebooks and entropy representation.
import Foundation

struct SILKFrameEncoder: Sendable {
    typealias T = SILKTables
    var quantizers = [SILKNoiseQuantizer(), SILKNoiseQuantizer()]
    var analysisBuffers = [SILKAnalysisBuffer(), SILKAnalysisBuffer()]
    var smoothedTilt: [Float] = [0,0]
    struct PitchHistory {
        var lag = 100, logGain = 0
        var correlation: Float = 0, harmonic: Float = 0
    }
    var pitchHistory = [PitchHistory(),PitchHistory()]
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
    static let minimumHighpass = SILKVoiceActivity.logQ7(60) << 8
    var highpassTarget = minimumHighpass, previousLowBandQuality = 0
    var previousActivity = 0

    private mutating func updateHighpassTarget(rate: Int) {
        let pitch = pitchHistory[0]
        guard pitch.correlation > 0 && pitch.lag > 0 else { return }
        let frequency = ((rate*1000) << 16)/pitch.lag
        var log = SILKVoiceActivity.logQ7(frequency)-2048
        let minimum = Self.minimumHighpass >> 8
        let quality = (-4*previousLowBandQuality*previousLowBandQuality) >> 16
        log += (quality*(log-minimum)) >> 16
        let delta = log-(highpassTarget >> 8)
        let change = max(-51,min(51,delta < 0 ? 3*delta : delta))
        highpassTarget += (previousActivity*change*6554) >> 16
        highpassTarget = max(Self.minimumHighpass,min(SILKVoiceActivity.logQ7(100) << 8,highpassTarget))
    }
    var internalRate = 0
    var inputChannels = 0

    private struct Prediction {
        let voice: SILKNoiseQuantizer.Voice?
        let spectrum: SILKSpectralQuantizer.Result
        let coefficients: [[Float]]
        let interpolation: Int
        let gainsQ16: [Int]
        let shaping: SILKNoiseGains.Shaping
    }

    private static func prediction(_ input: [Float], previous: [Float], rate: Int,
                                   complexity: Int, activity: Int, firstFrame: Bool, previousSpectrum: [Int] = [], noise: SILKNoiseGains.Result? = nil,
                                   voice: SILKNoiseQuantizer.Voice? = nil, window: [Float] = []) -> Prediction {
        let order = rate == 16 ? 16 : 10, subframeLength = rate*5
        let blocks = input.count/subframeLength
        var analysis = [Float]()
        if let voice, let noise {
            analysis = SILKLongTermPrediction.filtered(window, rate: rate, order: order, lags: voice.pitch.lags,
                                                       gains: noise.gains, coefficients: voice.ltp.coefficients)
        } else {
            let signal = previous.suffix(order)+input
            for k in 0..<blocks {
                let offset = signal.startIndex+k*subframeLength
                let inverseGain = 1/(noise?.gains[k] ?? 1)
                analysis += signal[offset..<(offset+order+subframeLength)].map { $0*inverseGain }
            }
        }
        let gainLimit = voice.map { Float(pow(2.0,Double($0.ltp.gainDB/3)))/10000 } ?? 0.0001
        let minimumGain: Float = firstFrame ? 0.01 : gainLimit/(0.25+0.75*(noise?.codingQuality ?? 1))
        let previousSpectrum = complexity >= 4 && !firstFrame ? previousSpectrum : []
        let (frequencies, factor) = SILKLinearPrediction.analyzeSpectrum(analysis, order: order, blocks: blocks,
                                                                        minimumGain: minimumGain, previous: previousSpectrum)
        var mu = 3146 + ((-268434*activity) >> 16)
        if blocks == 2 { mu += mu >> 1 }
        let survivors = [2,3,2,4,6,6,8,8,16,16,16][complexity]
        let spectrum = SILKSpectralQuantizer.quantize(frequencies, mu: mu, survivors: survivors,
                                                      signalType: voice != nil ? 2 : (activity >= 13 ? 1 : 0), previous: previousSpectrum, factor: factor)
        let second = SILKLinearPrediction.coefficients(spectrum.frequencies).map { Float($0)/4096 }
        let mixed = factor == 4 ? [] : SILKLinearPrediction.interpolate(from: previousSpectrum, to: spectrum.frequencies, factor: factor)
        let first = factor == 4 ? second : SILKLinearPrediction.coefficients(mixed).map { Float($0)/4096 }
        let coefficients = [first,second]
        let gains = noise.map { SILKNoiseGains.residualGains(analysis, coefficients: coefficients, subframe: subframeLength, noise: $0, predictionGainDB: voice?.ltp.gainDB) } ?? []
        let shaping = noise?.shaping ?? SILKNoiseGains.Shaping(arQ13: Array(repeating: [0,0], count: blocks), warpQ16: 0,
                                                              tilt: .init(repeating: 0, count: blocks), lfAR: 0, lfMA: 0, lambda: 1, states: 1)
        return Prediction(voice: voice, spectrum: spectrum, coefficients: coefficients, interpolation: factor, gainsQ16: gains, shaping: shaping)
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
        let type = candidate.voice != nil ? 2 : (active ? 1 : 0)
        coder.silkSymbol(offset+(type == 2 ? 2 : 0),active ? T.type_offset_VAD_iCDF : T.type_offset_no_VAD_iCDF)
        let gain = gains.symbols[0]
        coder.silkSymbol(gain/8,T.gain_iCDF,offset: 8*type)
        coder.silkSymbol(gain%8,T.uniform8_iCDF)
        for delta in gains.symbols.dropFirst() { coder.silkSymbol(delta,T.delta_gain_iCDF) }
        let wide = rate == 16
        coder.silkSymbol(index,wide ? T.NLSF_CB1_iCDF_WB : T.NLSF_CB1_iCDF_NB_MB, offset: (type >> 1)*32)
        let selection = wide ? T.NLSF_CB2_SELECT_WB : T.NLSF_CB2_SELECT_NB_MB
        let tables = wide ? T.NLSF_CB2_iCDF_WB : T.NLSF_CB2_iCDF_NB_MB
        for i in 0..<order {
            let selector = selection[(index*order+i)/2] >> ((i&1)*4)
            let symbol = candidate.spectrum.residuals[i]
            coder.silkSymbol(min(8, max(0, symbol+4)), tables, offset: ((selector >> 1)&7)*9)
            if abs(symbol) >= 4 { coder.silkSymbol(abs(symbol)-4, T.NLSF_EXT_iCDF) }
        }
        if subframes == 4 { coder.silkSymbol(candidate.interpolation,T.NLSF_interpolation_factor_iCDF) }
        if let voice = candidate.voice {
            let divisor = rate/2, lag = voice.pitch.lagIndex
            coder.silkSymbol(lag/divisor,T.pitch_lag_iCDF)
            coder.silkSymbol(lag%divisor,rate == 16 ? T.uniform8_iCDF : (rate == 12 ? T.uniform6_iCDF : T.uniform4_iCDF))
            let contour = rate == 8 ? (subframes == 4 ? T.pitch_contour_NB_iCDF : T.pitch_contour_10_ms_NB_iCDF)
                                     : (subframes == 4 ? T.pitch_contour_iCDF : T.pitch_contour_10_ms_iCDF)
            coder.silkSymbol(voice.pitch.contour,contour)
            coder.silkSymbol(voice.ltp.periodicity,T.LTP_per_index_iCDF)
            let book = [T.LTP_gain_iCDF_0,T.LTP_gain_iCDF_1,T.LTP_gain_iCDF_2][voice.ltp.periodicity]
            for index in voice.ltp.indices { coder.silkSymbol(index,book) }
            coder.silkSymbol(voice.scaleIndex,T.LTPscale_iCDF)
        }
        coder.silkSymbol(seed,T.uniform4_iCDF)
        coder.silkPulses(pulses,type: type,offset: offset)
    }

    private func component(_ input: [Float], channel: Int, rate: Int, gains: SILKNoiseGains.Quantized, active: Bool,
                           candidate: Prediction, initialSeed: Int, offset: Int, penalty: Float = 0, coder: RangeEncoder) -> Attempt {
        var state = quantizers[channel], output = coder
        let result = state.quantize(input, gains: gains.steps, coefficients: candidate.coefficients, shaping: candidate.shaping,
                                    initialSeed: initialSeed, offset: offset, extraLambda: penalty, voice: candidate.voice, interpolated: candidate.interpolation != 4)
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
        let offsets = candidate.voice == nil ? [100,240] : [32,100]
        var lambda = baseLambda+0.8*Float(offsets[offset])/1024
        var bestSum = [Int](repeating: Int.max, count: blocks), bestMult = [Int](repeating: 256, count: blocks)
        var locked = [Bool](repeating: false, count: blocks)
        for iteration in 0...6 {
            var trial: Attempt
            if let lower, lower.trial.gains.symbols == q.symbols { trial = lower.trial }
            else if let upper, upper.trial.gains.symbols == q.symbols { trial = upper.trial }
            else {
                let current = baseLambda+0.8*Float(offsets[offset])/1024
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

    mutating func encode(_ pcm: [Float], sampleRate: Int, channels: Int, internalRate: Int, complexity: Int, capacity: Int, maxBits: Int, bitrate: Int, cbr: Bool, toMono: Bool, fec: Bool, loss: Int, prefill: Bool = false) throws -> (UInt8,RangeEncoder) {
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
            pitchHistory = [PitchHistory(),PitchHistory()]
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
            pitchHistory[1] = PitchHistory()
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
            pitchHistory[1] = PitchHistory()
            frequencies[1] = []
        }
        updateHighpassTarget(rate: rate)
        let frames = (0..<coded).map { analysisBuffers[$0].frame(samples[$0], rate: rate) }
        let activityResults = (0..<coded).map { activity[$0].analyze(samples[$0], rate: rate) }
        let activityLevels = samples.indices.map { $0 < coded ? activityResults[$0].activity : 0 }
        previousActivity = activityLevels[0]
        previousLowBandQuality = activityResults[0].quality[0]
        if prefill {
            for ch in 0..<coded { frameSeeds[ch] = (frameSeeds[ch]+1)&3 }
            previousMidOnly = midOnly
            return (header,RangeEncoder(capacity: 0))
        }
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
            let reset = firstFrame || (ch == 1 && previousMidOnly)
            let blocks = target.count/(5*rate)
            var voice: SILKNoiseQuantizer.Voice?
            let tilt = activityResults[ch].tilt
            if active[ch] && !reset {
                let order = min(rate == 16 ? 16 : 10,[6,8,6,8,10,10,12,12,16,16,16][complexity])
                var threshold = 0.6-Float(order)*0.004-0.1*Float(activityLevels[ch])/256
                if pitchHistory[ch].correlation > 0 { threshold -= 0.15 }
                threshold -= 0.1*Float(tilt)/32768
                let firstQ16 = [52429,49807,52429,49807,48497,48497,47186,47186,45875,45875,45875][complexity]
                let level = [0,1,0,1,1,1,1,1,2,2,2][complexity]
                let search = SILKPitchSearch.search(pitch.residual, rate: rate, blocks: blocks, complexity: level,
                                                    previousLag: pitchHistory[ch].lag, previousCorrelation: pitchHistory[ch].correlation,
                                                    firstThreshold: Float(firstQ16)/65536, finalThreshold: threshold)
                if search.correlation > 0 {
                    let ltp = SILKLongTermPrediction.analyze(pitch.residual, rate: rate, lags: search.lags, previousLogGain: pitchHistory[ch].logGain)
                    let snr = SILKNoiseGains.targetSNR(rate: rate, bitrate: rates[ch], blocks: blocks)
                    let effectiveLoss = hasFEC ? 2+loss*loss/100 : loss
                    let strength = Int(ltp.gainDB)*effectiveLoss
                    let scale = (strength > SILKLinearPrediction.linearGain(2900-snr) ? 1 : 0)
                              + (strength > SILKLinearPrediction.linearGain(3900-snr) ? 1 : 0)
                    voice = .init(pitch: search, ltp: ltp, scaleIndex: scale)
                }
            }
            let noise = SILKNoiseGains.analyze(frames[ch].window, rate: rate, complexity: complexity,
                                               bitrate: rates[ch], cbr: cbr, activity: activityLevels[ch],
                                               bandQuality: activityResults[ch].quality, predictionGain: pitch.gain, previousTilt: smoothedTilt[ch],
                                               pitch: voice?.pitch, previousHarmonic: pitchHistory[ch].harmonic)
            smoothedTilt[ch] = noise.shaping.tilt.last!
            pitchHistory[ch] = PitchHistory(lag: voice?.pitch.lags.last ?? 0, logGain: voice?.ltp.sumLogGain ?? 0,
                                            correlation: voice?.pitch.correlation ?? 0, harmonic: noise.shaping.harmonic.last!)
            let coefficients = Self.prediction(target, previous: frames[ch].history, rate: rate, complexity: complexity,
                                               activity: activityLevels[ch], firstFrame: reset, previousSpectrum: frequencies[ch], noise: noise,
                                               voice: voice, window: frames[ch].window)
            let offset = voice.map { $0.ltp.gainDB+Float(tilt)/32768 > 1 ? 0 : 1 } ?? SILKPitchAnalysis.unvoicedOffset(pitch.residual, rate: rate)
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
