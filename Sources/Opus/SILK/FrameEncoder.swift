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
    var pendingFEC: [SILKEncodedFrame?] = [nil,nil]
    var fecEnabled = false, fecBits = 0
    var switchAllowed = false, timeSinceSwitchAllowed = 0
    var quietFrames = [0,0]
    var suppressPacket = false
    var previousMidOnly = false
    var previousMidOffset = 0
    var excessBits = 0
    var gainIndex = [10,10]
    var hasEncodedFrame = false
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

    private static func record(_ candidate: Prediction, gains: [Int], active: Bool, offset: Int,
                               seed: Int, pulses: [Int]) -> SILKEncodedFrame {
        let voice = candidate.voice
        return SILKEncodedFrame(type: voice != nil ? 2 : (active ? 1 : 0),offset: offset,
                                index: candidate.spectrum.first,interpolation: candidate.interpolation,
                                lag: voice?.pitch.lagIndex ?? 0,contour: voice?.pitch.contour ?? 0,
                                periodicity: voice?.ltp.periodicity ?? 0,scale: voice?.scaleIndex ?? 0,seed: seed,
                                gains: gains,residuals: candidate.spectrum.residuals,ltpIndices: voice?.ltp.indices ?? [],pulses: pulses)
    }

    private static func write(_ candidate: Prediction, gains: SILKNoiseGains.Quantized, active: Bool, rate: Int,
                              offset: Int, seed: Int, pulses: [Int], coder: inout RangeEncoder) {
        record(candidate,gains: gains.symbols,active: active,offset: offset,seed: seed,pulses: pulses).write(rate: rate,coder: &coder)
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
                if trial.coder.failed { throw OpusError.bufferTooSmall }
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

    mutating func encode(_ pcm: [Float], sampleRate: Int, channels: Int, internalRate: Int, complexity: Int, capacity: Int, maxBits: Int, bitrate: Int, cbr: Bool, toMono: Bool, fec: Bool, loss: Int, prefill: Bool = false, activityDecision: Bool? = nil, dtx: Bool = false) throws -> (UInt8,RangeEncoder) {
        let rate = min(internalRate,sampleRate/1000), count = pcm.count/channels*rate*1000/sampleRate
        let duration = pcm.count/channels*1000/sampleRate
        let header = UInt8((rate == 16 ? 64 : (rate == 12 ? 32 : 0))+(duration == 20 ? 8 : 0)+(channels-1)*4)
        let firstFrame = self.internalRate != rate || !hasEncodedFrame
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
            hasEncodedFrame = false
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
            quietFrames[1] = 0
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
        // LBRR flags precede the current VAD flags in the encoder's control flow.
        // Reserve both fields before measuring the previous packet's redundancy.
        var coder = RangeEncoder(capacity: capacity)
        let fecFrames = (0..<channels).map { ch -> SILKEncodedFrame? in
            guard let frame = pendingFEC[ch], frame.pulses.count == count, frame.gains.count == duration/5 else { return nil }
            return frame
        }
        let hasFEC = fecFrames.map { $0 != nil }
        if !prefill {
            coder.encode(0,1,total: UInt32(1 << (2*channels)))
            let start = coder.tell
            for ch in 0..<channels {
                guard let previous = fecFrames[ch] else { continue }
                if ch == 0 && channels == 2 {
                    previousIndices.encode(&coder)
                    if !hasFEC[1] { coder.silkSymbol(previousMidOnly ? 1 : 0,T.stereo_only_code_mid_iCDF) }
                }
                previous.write(rate: rate,coder: &coder)
            }
            let used = coder.tell-start
            fecBits = used < 10 ? 0 : (fecBits < 10 ? used : (fecBits+used)/2)
        }
        pendingFEC = [nil,nil]
        var indices = SILKStereoAnalysis.Indices(), midOnly = false
        let frameBits = bitrate*duration/1000
        let targetRate = min(max(5000, (frameBits-fecBits)*(1000/duration)-2*excessBits), max(5000,bitrate))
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
        let activityLevels = samples.indices.map { ch -> Int in
            guard ch < coded else { return 0 }
            let level = activityResults[ch].activity
            return activityDecision == false ? min(12,level) : level
        }
        suppressPacket = dtx
        for ch in 0..<coded {
            quietFrames[ch] = activityLevels[ch] < 13 ? quietFrames[ch]+1 : 0
            if quietFrames[ch] > 30 { quietFrames[ch] = 10 }
            if quietFrames[ch] <= 10 { suppressPacket = false }
        }
        previousActivity = activityLevels[0]
        previousLowBandQuality = activityResults[0].quality[0]
        if prefill {
            for ch in 0..<coded { frameSeeds[ch] = (frameSeeds[ch]+1)&3 }
            previousMidOnly = midOnly
            return (header,RangeEncoder(capacity: 0))
        }
        var active = activityLevels.map { $0 >= 13 }
        if midOnly { active[1] = false }
        var flags: UInt32 = 0
        for ch in 0..<channels { flags = (flags << 2) | (active[ch] ? 2 : 0) | (hasFEC[ch] ? 1 : 0) }
        coder.patchInitialBits(flags,count: 2*channels)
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
                    let effectiveLoss = hasFEC[ch] ? 2+loss*loss/100 : loss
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
            if fec && activityLevels[ch] > 77 {
                let mainGains = SILKNoiseGains.quantize(coefficients.gainsQ16,previous: gainIndex[ch],conditional: false)
                var symbols = mainGains.symbols
                let increase = fecEnabled ? max(3,7-((loss*13107) >> 16)) : 7
                symbols[0] = min(63,symbols[0]+increase)
                var last = mainGains.last
                let steps = symbols.enumerated().map { k,index in
                    Float(SILKNoiseGains.decode(index,absolute: k == 0,last: &last))/65536
                }
                var copy = quantizers[ch]
                let result = copy.quantize(target,gains: steps,coefficients: coefficients.coefficients,shaping: coefficients.shaping,
                                           initialSeed: frameSeeds[ch],offset: offset,extraLambda: 0,voice: voice,interpolated: coefficients.interpolation != 4)
                pendingFEC[ch] = Self.record(coefficients,gains: symbols,active: true,offset: offset,seed: result.seed,pulses: result.pulses)
            }
            let midWithSide = ch == 0 && coded == 2 && rates[1] > 0
            let limit = midWithSide ? maxBits-maxBits/2 : maxBits
            let best = try fit(target, candidate: coefficients, channel: ch, rate: rate, active: active[ch],
                               initialOffset: offset, limit: limit, fill: cbr && !midWithSide, coder: coder)
            if ch == 0 { previousMidOffset = best.offset }
            coder = best.coder; quantizers[ch] = best.state; gainIndex[ch] = best.gains.last
            frequencies[ch] = coefficients.spectrum.frequencies
            frameSeeds[ch] = (frameSeeds[ch]+1)&3
        }
        guard coder.tell <= maxBits else { throw OpusError.bufferTooSmall }
        excessBits = min(10000,max(0,excessBits+(suppressPacket ? 0 : ((coder.tell+7)/8)*8)-frameBits))
        let switchThreshold = 13 + ((3188 * timeSinceSwitchAllowed) >> 16)
        switchAllowed = previousActivity < switchThreshold
        timeSinceSwitchAllowed = switchAllowed ? 0 : timeSinceSwitchAllowed + duration
        fecEnabled = fec
        previousMidOnly = midOnly
        previousIndices = indices
        hasEncodedFrame = true
        return (header,coder)
    }
}
