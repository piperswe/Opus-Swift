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
    struct Redundancy {
        var frames: [SILKEncodedFrame?] = [nil,nil]
        var indices = SILKStereoAnalysis.Indices()
        var midOnly = false

        static let storageWords = 6+2*SILKEncodedFrame.storageWords
        var words: [UInt32] {
            let header = [midOnly ? 1 : 0,indices.joint]+indices.coarse+indices.fine
            var result = header.map { UInt32($0) }
            for frame in frames { result += frame?.words ?? Array(repeating: 0,count: SILKEncodedFrame.storageWords) }
            return result
        }

        init() {}
        init(_ words: UnsafePointer<UInt32>) {
            midOnly = words[0] != 0
            indices = .init(joint: Int(words[1]), coarse: [Int(words[2]),Int(words[3])], fine: [Int(words[4]),Int(words[5])])
            for ch in frames.indices { frames[ch] = SILKEncodedFrame(restoring: words+6+ch*SILKEncodedFrame.storageWords) }
        }
    }

    var pendingFEC: [Redundancy] = []
    var fecEnabled = false, fecBits = 0
    var switchAllowed = false, timeSinceSwitchAllowed = 0
    var bandwidthFilters = [SILKBandwidthTransition(),SILKBandwidthTransition()]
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
    static let minimumHighpass = SILKVoiceActivity.logQ7(60) << 8
    var highpassTarget = minimumHighpass, previousLowBandQuality = 0
    var previousActivity = 0

    mutating func resetChannelsForPrefill(preservingBandwidth: Bool) {
        var next = Self()
        if preservingBandwidth { next.bandwidthFilters = [bandwidthFilters[0],bandwidthFilters[0]] }
        next.inputChannels = inputChannels
        next.stereo = stereo
        next.previousMidOnly = previousMidOnly
        next.excessBits = excessBits
        next.fecBits = fecBits
        next.switchAllowed = switchAllowed
        next.timeSinceSwitchAllowed = timeSinceSwitchAllowed
        self = next
    }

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
                                   complexity: Int, activity: Int, firstFrame: Bool, previousSpectrum: [Int], noise: SILKNoiseGains.Result,
                                   voice: SILKNoiseQuantizer.Voice? = nil, window: [Float] = []) -> Prediction {
        let order = rate == 16 ? 16 : 10, subframeLength = rate*5
        let blocks = input.count/subframeLength
        let previousSpectrum = complexity >= 4 && !firstFrame ? previousSpectrum : []
        #if FixedPoint
        let gainsQ16 = noise.fixedGainsQ16
        let analysis = SILKLinearPrediction.predictionInput(window.map(Int.init), rate: rate, order: order, gainsQ16: gainsQ16, voice: voice)
        let ltpGainQ7 = Int((voice?.ltp.gainDB ?? 0)*128)
        let limit = SILKLinearPrediction.linearGain(2048+((ltpGainQ7*21845) >> 16))
        let quality = Int(noise.codingQuality*16384)
        let denominator = (10000*(65536+3*quality)) >> 16
        let minimumGain = firstFrame ? 10737418 : SILKLinearPrediction.divide(limit, by: denominator, q: 14)
        let (frequencies, factor) = SILKLinearPrediction.fixedSpectrum(analysis.samples, order: order, blocks: blocks,
                                                                        minimumGainQ30: minimumGain, previous: previousSpectrum)
        #else
        var analysis = [Float]()
        if let voice {
            analysis = SILKLongTermPrediction.filtered(window, rate: rate, order: order, lags: voice.pitch.lags,
                                                       gains: noise.gains, coefficients: voice.ltp.coefficients)
        } else {
            let signal = previous.suffix(order)+input
            for k in 0..<blocks {
                let offset = signal.startIndex+k*subframeLength
                let inverseGain = 1/noise.gains[k]
                analysis += signal[offset..<(offset+order+subframeLength)].map { $0*inverseGain }
            }
        }
        let gainLimit = voice.map { Float(pow(2.0,Double($0.ltp.gainDB/3)))/10000 } ?? 0.0001
        let minimumGain: Float = firstFrame ? 0.01 : gainLimit/(0.25+0.75*noise.codingQuality)
        let (frequencies, factor) = SILKLinearPrediction.analyzeSpectrum(analysis, order: order, blocks: blocks,
                                                                        minimumGain: minimumGain, previous: previousSpectrum)
        #endif
        var mu = 3146 + ((-268434*activity) >> 16)
        if blocks == 2 { mu += mu >> 1 }
        let survivors = [2,3,2,4,6,6,8,8,16,16,16][complexity]
        let spectrum = SILKSpectralQuantizer.quantize(frequencies, mu: mu, survivors: survivors,
                                                      signalType: voice != nil ? 2 : (activity >= 13 ? 1 : 0), previous: previousSpectrum, factor: factor)
        let second = SILKLinearPrediction.coefficients(spectrum.frequencies).map { Float($0)/4096 }
        let mixed = factor == 4 ? [] : SILKLinearPrediction.interpolate(from: previousSpectrum, to: spectrum.frequencies, factor: factor)
        let first = factor == 4 ? second : SILKLinearPrediction.coefficients(mixed).map { Float($0)/4096 }
        let coefficients = [first,second]
        #if FixedPoint
        let gains = SILKLinearPrediction.fixedGains(analysis.samples, localGains: analysis.localGains,
                                                     coefficientsQ12: coefficients.map { $0.map { Int($0*4096) } }, gainsQ16: gainsQ16,
                                                     subframe: subframeLength, snrQ7: Int(noise.snr*128), predictionGainQ7: voice == nil ? nil : ltpGainQ7)
        #else
        let gains = SILKNoiseGains.residualGains(analysis, coefficients: coefficients, subframe: subframeLength, noise: noise, predictionGainDB: voice?.ltp.gainDB)
        #endif
        let shaping = noise.shaping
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
                              offset: Int, seed: Int, pulses: [Int], coding: SILKEncodedFrame.Coding, coder: inout RangeEncoder) {
        record(candidate,gains: gains.symbols,active: active,offset: offset,seed: seed,pulses: pulses).write(rate: rate,coding: coding,coder: &coder)
    }

    private func component(_ input: [Float], channel: Int, rate: Int, gains: SILKNoiseGains.Quantized, active: Bool,
                           candidate: Prediction, initialSeed: Int, offset: Int, penalty: Float = 0, coding: SILKEncodedFrame.Coding, coder: RangeEncoder) -> Attempt {
        var state = quantizers[channel], output = coder
        let result = state.quantize(input, gains: gains.steps, coefficients: candidate.coefficients, shaping: candidate.shaping,
                                    initialSeed: initialSeed, offset: offset, extraLambda: penalty, voice: candidate.voice, interpolated: candidate.interpolation != 4)
        Self.write(candidate, gains: gains, active: active, rate: rate, offset: offset, seed: result.seed, pulses: result.pulses, coding: coding, coder: &output)
        return Attempt(coder: output, state: state, gains: gains, seed: result.seed, offset: offset, pulses: result.pulses)
    }

    private func fit(_ input: [Float], candidate: Prediction, channel: Int, rate: Int, active: Bool, initialOffset: Int,
                     limit: Int, fill: Bool, coding: SILKEncodedFrame.Coding, coder: RangeEncoder) throws -> Attempt {
        let blocks = input.count/(5*rate), previous = gainIndex[channel], raw = candidate.gainsQ16
        var q = SILKNoiseGains.quantize(raw, previous: previous, conditional: coding.usesDelta)
        var lower: (trial: Attempt, mult: Int)?, upper: (trial: Attempt, mult: Int)?
        var multiplier = 256, offset = initialOffset
        let offsets = candidate.voice == nil ? [100,240] : [32,100]
        var lambda = candidate.shaping.lambda(for: offsets[offset])
        var bestSum = [Int](repeating: Int.max, count: blocks), bestMult = [Int](repeating: 256, count: blocks)
        var locked = [Bool](repeating: false, count: blocks)
        for iteration in 0...6 {
            var trial: Attempt
            if let lower, lower.trial.gains.symbols == q.symbols { trial = lower.trial }
            else if let upper, upper.trial.gains.symbols == q.symbols { trial = upper.trial }
            else {
                let current = candidate.shaping.lambda(for: offsets[offset])
                trial = component(input, channel: channel, rate: rate, gains: q, active: active, candidate: candidate,
                                  initialSeed: frameSeeds[channel], offset: offset, penalty: lambda-current, coding: coding, coder: coder)
            }
            let bits = trial.coder.tell
            if iteration == 6 {
                if let lower, bits > limit || lower.trial.gains.symbols == trial.gains.symbols { return lower.trial }
                if bits > limit {
                    trial.gains = .init(constant: previous, blocks: blocks, conditional: coding.usesDelta)
                    trial.coder = coder
                    Self.write(candidate, gains: trial.gains, active: active, rate: rate, offset: trial.offset,
                               seed: trial.seed, pulses: .init(repeating: 0, count: input.count), coding: coding, coder: &trial.coder)
                }
                return trial
            }
            if bits > limit {
                if lower == nil && iteration >= 2 {
                    #if FixedPoint
                    let q10 = Int(lambda*1024)
                    lambda = Float(q10+(q10 >> 1))/1024
                    #else
                    lambda = max(1.5,lambda*1.5)
                    offset = 0
                    #endif
                    upper = nil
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
            q = SILKNoiseGains.quantize(scaled, previous: previous, conditional: coding.usesDelta)
        }
        throw OpusError.internalError
    }

    mutating func encode(_ pcm: [Float], sampleRate: Int, channels: Int, internalRate: Int, complexity: Int, capacity: Int, maxBits: Int, bitrate: Int, cbr: Bool, toMono: Bool, fec: Bool, loss: Int, reducedDependency: Bool, prefill: Bool = false, activityDecision: Bool? = nil, dtx: Bool = false) throws -> (UInt8,RangeEncoder) {
        if reducedDependency { hasEncodedFrame = false }
        let duration = pcm.count/channels*1000/sampleRate
        let blockCount = max(1,duration/20), blockSize = pcm.count/blockCount
        var packet = Packet(coder: RangeEncoder(capacity: capacity), count: blockCount)
        var header: UInt8 = 0
        // enc_API clears LBRR flags on the first frame after a prediction reset.
        let old = hasEncodedFrame && pendingFEC.count == blockCount && inputChannels == channels
            && self.internalRate == internalRate ? pendingFEC : []
        pendingFEC = []
        for block in 0..<blockCount {
            let start = block*blockSize
            header = try encodeBlock(Array(pcm[start..<start+blockSize]),sampleRate: sampleRate,channels: channels,
                                     internalRate: internalRate,complexity: complexity,maxBits: maxBits,bitrate: bitrate,
                                     cbr: cbr,toMono: toMono,fec: fec,loss: loss,prefill: prefill,activityDecision: activityDecision,
                                     block: block,old: old,packet: &packet)
        }
        suppressPacket = dtx && packet.inactive
        if !prefill {
            let bytes = suppressPacket ? 0 : (packet.coder.tell+7)/8
            excessBits = min(10000,max(0,excessBits+8*bytes-bitrate*duration/1000))
            let threshold = 13 + ((3188*timeSinceSwitchAllowed) >> 16)
            switchAllowed = previousActivity < threshold
            timeSinceSwitchAllowed = switchAllowed ? 0 : timeSinceSwitchAllowed+duration
        }
        fecEnabled = fec
        if !pendingFEC.contains(where: { block in block.frames.contains { $0 != nil } }) { pendingFEC.removeAll() }
        return (header+UInt8(8*(blockCount-1)),packet.coder)
    }

    static func sample(_ pcm: Float) -> Int {
        Int(Int16(clamping: Int((32768*min(1,max(-1,pcm))).rounded(.toNearestOrEven))))
    }

    static func downmix(_ pcm: [Float]) -> [Float] {
        stride(from: 0,to: pcm.count,by: 2).map { i in
            let mono = (sample(pcm[i])+sample(pcm[i+1])+1) >> 1
            return Float(mono)/32768
        }
    }

    private struct Packet {
        var coder: RangeEncoder
        let count: Int
        var flags = [0,0], fecMasks = [0,0]
        var lastLag: [Int?] = [nil,nil]
        var fecGain = [0,0]
        var inactive = true
    }

    private mutating func encodeBlock(_ pcm: [Float], sampleRate: Int, channels: Int, internalRate: Int,
                                      complexity: Int, maxBits: Int, bitrate: Int, cbr: Bool, toMono: Bool,
                                      fec: Bool, loss: Int, prefill: Bool, activityDecision: Bool?,
                                      block: Int, old: [Redundancy], packet: inout Packet) throws -> UInt8 {
        let rate = min(internalRate,sampleRate/1000), count = pcm.count/channels*rate*1000/sampleRate
        let duration = pcm.count/channels*1000/sampleRate
        let header = UInt8((rate == 16 ? 64 : (rate == 12 ? 32 : 0))+(duration == 20 ? 8 : 0)+(channels-1)*4)
        let firstFrame = self.internalRate != rate || !hasEncodedFrame
        if self.internalRate != rate {
            for ch in 0..<channels {
                bandwidthFilters[ch].memory = [0,0]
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
        let mergeResamplers = channels == 1 && inputChannels == 2
        inputChannels = channels
        var samples = [[Int]]()
        for ch in 0..<channels {
            let channelInput = stride(from: ch,to: pcm.count,by: channels).map { index in
                Self.sample(pcm[index])
            }
            let converted = resamplers[ch].process(channelInput,from: sampleRate/1000,to: rate,encoding: true)
            if mergeResamplers {
                let side = resamplers[1].process(channelInput,from: sampleRate/1000,to: rate,encoding: true)
                samples.append(zip(converted,side).map { ($0+$1) >> 1 })
            } else { samples.append(converted) }
        }
        // LBRR flags precede the current VAD flags in the encoder's control flow.
        // Reserve both fields before measuring the previous packet's redundancy.
        var coder = packet.coder
        if block == 0 && !prefill {
            coder.encode(0,1,total: UInt32(1 << ((packet.count+1)*channels)))
            let start = coder.tell
            let previous = old.prefix(packet.count)
            for ch in 0..<channels {
                var mask = 0
                for (i,redundancy) in previous.enumerated() {
                    if let frame = redundancy.frames[ch], frame.pulses.count == count && frame.gains.count == duration/5 { mask |= 1 << i }
                }
                packet.fecMasks[ch] = mask
                if packet.count > 1 && mask != 0 {
                    coder.silkSymbol(mask-1,packet.count == 2 ? T.LBRR_flags_2_iCDF : T.LBRR_flags_3_iCDF)
                }
            }
            for (i,redundancy) in previous.enumerated() {
                for ch in 0..<channels where packet.fecMasks[ch] & (1 << i) != 0 {
                    if ch == 0 && channels == 2 {
                        redundancy.indices.encode(&coder)
                        if packet.fecMasks[1] & (1 << i) == 0 { coder.silkSymbol(redundancy.midOnly ? 1 : 0,T.stereo_only_code_mid_iCDF) }
                    }
                    let frame = redundancy.frames[ch]!
                    let conditional = i > 0 && packet.fecMasks[ch] & (1 << (i-1)) != 0
                    frame.write(rate: rate,coding: conditional ? .conditional(previousLag: packet.lastLag[ch]) : .independent,coder: &coder)
                    packet.lastLag[ch] = frame.type == 2 ? frame.lag : nil
                }
            }
            let used = coder.tell-start
            fecBits = used < 10 ? 0 : (fecBits < 10 ? used : (fecBits+used)/2)
        } else if block > 0 {
            // Only the first block in a packet spent bits on its predecessor.
            fecBits = 0
        }
        var redundancy = Redundancy()
        var indices = SILKStereoAnalysis.Indices(), midOnly = false
        let packetBits = bitrate*(duration*packet.count)/1000
        let frameBits = (packetBits-fecBits)/packet.count
        let balance = block == 0 ? 0 : coder.tell-fecBits-frameBits*block
        let targetRate = min(max(5000,frameBits*(1000/duration)-2*excessBits-2*balance),max(5000,bitrate))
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
            bandwidthFilters[1].memory = [0,0]
            quantizers[1] = SILKNoiseQuantizer()
            gainIndex[1] = 10
            smoothedTilt[1] = 0
            pitchHistory[1] = PitchHistory()
            frequencies[1] = []
        }
        updateHighpassTarget(rate: rate)
        let frames = (0..<coded).map { analysisBuffers[$0].frame(bandwidthFilters[$0].filter(samples[$0]), rate: rate) }
        let activityResults = (0..<coded).map { activity[$0].analyze(samples[$0], rate: rate) }
        let activityLevels = samples.indices.map { ch -> Int in
            guard ch < coded else { return 0 }
            let level = activityResults[ch].activity
            return activityDecision == false ? min(12,level) : level
        }
        for ch in 0..<coded {
            quietFrames[ch] = activityLevels[ch] < 13 ? quietFrames[ch]+1 : 0
            if quietFrames[ch] > 30 { quietFrames[ch] = 10 }
            if quietFrames[ch] <= 10 { packet.inactive = false }
        }
        previousActivity = activityLevels[0]
        previousLowBandQuality = activityResults[0].quality[0]
        if prefill {
            for ch in 0..<coded { frameSeeds[ch] = (frameSeeds[ch]+1)&3 }
            previousMidOnly = midOnly
            return header
        }
        var active = activityLevels.map { $0 >= 13 }
        if midOnly { active[1] = false }
        for ch in 0..<channels { packet.flags[ch] = (packet.flags[ch] << 1) | (active[ch] ? 1 : 0) }
        if channels == 2 {
            indices.encode(&coder)
            if !active[1] { coder.silkSymbol(midOnly ? 1 : 0,T.stereo_only_code_mid_iCDF) }
        }
        for ch in 0..<coded {
            let coding: SILKEncodedFrame.Coding
            if block == 0 { coding = .independent }
            else if ch == 1 && previousMidOnly { coding = .independentWithoutScale }
            else { coding = .conditional(previousLag: packet.lastLag[ch]) }
            let target = frames[ch].signal
            let pitchWindow = frames[ch].window.dropLast(3*rate)
            #if FixedPoint
            let fixedPitch = SILKFixedPitchAnalysis.filter(pitchWindow.map(Int.init), rate: rate, complexity: complexity)
            #else
            let pitch = SILKPitchAnalysis.filter(Array(pitchWindow), rate: rate, complexity: complexity)
            #endif
            let reset = firstFrame || (ch == 1 && previousMidOnly)
            let blocks = target.count/(5*rate)
            var voice: SILKNoiseQuantizer.Voice?
            let tilt = activityResults[ch].tilt
            if active[ch] && !reset {
                let order = min(rate == 16 ? 16 : 10,[6,8,6,8,10,10,12,12,16,16,16][complexity])
                let firstQ16 = [52429,49807,52429,49807,48497,48497,47186,47186,45875,45875,45875][complexity]
                let level = [0,1,0,1,1,1,1,1,2,2,2][complexity]
                #if FixedPoint
                var thresholdQ13 = 4915-32*order+((-209714*activityLevels[ch]) >> 16)
                if pitchHistory[ch].correlation > 0 { thresholdQ13 -= 1228 }
                thresholdQ13 += (-1637*tilt) >> 16
                let search = SILKFixedPitchSearch.search(fixedPitch.residual, rate: rate, blocks: blocks, complexity: level,
                                                         previousLag: pitchHistory[ch].lag, previousCorrelationQ15: Int(pitchHistory[ch].correlation*32768),
                                                         firstThresholdQ16: firstQ16, finalThresholdQ13: thresholdQ13)
                #else
                var threshold = 0.6-Float(order)*0.004-0.1*Float(activityLevels[ch])/256
                if pitchHistory[ch].correlation > 0 { threshold -= 0.15 }
                threshold -= 0.1*Float(tilt)/32768
                let search = SILKPitchSearch.search(pitch.residual, rate: rate, blocks: blocks, complexity: level,
                                                    previousLag: pitchHistory[ch].lag, previousCorrelation: pitchHistory[ch].correlation,
                                                    firstThreshold: Float(firstQ16)/65536, finalThreshold: threshold)
                #endif
                if search.correlation > 0 {
                    #if FixedPoint
                    let ltp = SILKLongTermPrediction.analyzeFixed(fixedPitch.residual, rate: rate, lags: search.lags, previousLogGain: pitchHistory[ch].logGain)
                    #else
                    let ltp = SILKLongTermPrediction.analyze(pitch.residual, rate: rate, lags: search.lags, previousLogGain: pitchHistory[ch].logGain)
                    #endif
                    let snr = SILKNoiseGains.targetSNR(rate: rate, bitrate: rates[ch], blocks: blocks)
                    let packetLoss = loss*packet.count
                    let effectiveLoss = packet.fecMasks[ch] != 0 ? 2+packetLoss*packetLoss/100 : packetLoss
                    #if FixedPoint
                    let scale = SILKLongTermPrediction.scaleIndex(gainQ7: Int(ltp.gainDB*128), loss: effectiveLoss, snrQ7: snr)
                    #else
                    let strength = Int(ltp.gainDB)*effectiveLoss
                    let scale = (strength > SILKLinearPrediction.linearGain(2900-snr) ? 1 : 0)
                              + (strength > SILKLinearPrediction.linearGain(3900-snr) ? 1 : 0)
                    #endif
                    voice = .init(pitch: search, ltp: ltp, scaleIndex: coding.encodesScale ? scale : 0)
                }
            }
            #if FixedPoint
            let noise = SILKFixedNoiseShape.analyze(frames[ch].window.map(Int.init), rate: rate, complexity: complexity,
                                                    bitrate: rates[ch], cbr: cbr, activity: activityLevels[ch], bandQuality: activityResults[ch].quality,
                                                    predictionGainQ16: fixedPitch.gainQ16, previousTilt: smoothedTilt[ch],
                                                    pitch: voice?.pitch, previousHarmonic: pitchHistory[ch].harmonic)
            let finalHarmonic = noise.finalHarmonic
            smoothedTilt[ch] = noise.finalTilt
            #else
            let noise = SILKNoiseGains.analyze(frames[ch].window, rate: rate, complexity: complexity,
                                               bitrate: rates[ch], cbr: cbr, activity: activityLevels[ch],
                                               bandQuality: activityResults[ch].quality, predictionGain: pitch.gain, previousTilt: smoothedTilt[ch],
                                               pitch: voice?.pitch, previousHarmonic: pitchHistory[ch].harmonic)
            smoothedTilt[ch] = noise.shaping.tilt.last!
            let finalHarmonic = noise.shaping.harmonic.last!
            #endif
            pitchHistory[ch] = PitchHistory(lag: voice?.pitch.lags.last ?? 0, logGain: voice?.ltp.sumLogGain ?? 0,
                                            correlation: voice?.pitch.correlation ?? 0, harmonic: finalHarmonic)
            let coefficients = Self.prediction(target, previous: frames[ch].history, rate: rate, complexity: complexity,
                                               activity: activityLevels[ch], firstFrame: reset, previousSpectrum: frequencies[ch], noise: noise,
                                               voice: voice, window: frames[ch].window)
            let offset: Int
            if let voice {
                #if FixedPoint
                offset = Int(voice.ltp.gainDB*128)+(tilt >> 8) > 128 ? 0 : 1
                #else
                offset = voice.ltp.gainDB+Float(tilt)/32768 > 1 ? 0 : 1
                #endif
            } else {
                #if FixedPoint
                offset = SILKFixedPitchAnalysis.unvoicedOffset(fixedPitch.residual, rate: rate)
                #else
                offset = SILKPitchAnalysis.unvoicedOffset(pitch.residual, rate: rate)
                #endif
            }
            if fec && activityLevels[ch] > 77 {
                let mainGains = SILKNoiseGains.quantize(coefficients.gainsQ16,previous: gainIndex[ch],conditional: coding.usesDelta)
                var symbols = mainGains.symbols
                if block == 0 || pendingFEC.last?.frames[ch] == nil {
                    let increase = fecEnabled ? max(3,7-((loss*13107) >> 16)) : 7
                    symbols[0] = min(63,symbols[0]+increase)
                    packet.fecGain[ch] = mainGains.last
                }
                let steps = symbols.enumerated().map { k,index in
                    Float(SILKNoiseGains.decode(index,absolute: k == 0 && !coding.usesDelta,last: &packet.fecGain[ch]))/65536
                }
                var copy = quantizers[ch]
                let result = copy.quantize(target,gains: steps,coefficients: coefficients.coefficients,shaping: coefficients.shaping,
                                           initialSeed: frameSeeds[ch],offset: offset,extraLambda: 0,voice: voice,interpolated: coefficients.interpolation != 4)
                redundancy.frames[ch] = Self.record(coefficients,gains: symbols,active: true,offset: offset,seed: result.seed,pulses: result.pulses)
            }
            let midWithSide = ch == 0 && coded == 2 && rates[1] > 0
            var limit = maxBits
            if packet.count == 2 && block == 0 { limit = maxBits*3/5 }
            if packet.count == 3 { limit = block == 0 ? maxBits*2/5 : (block == 1 ? maxBits*3/4 : maxBits) }
            if midWithSide { limit -= maxBits/(packet.count*2) }
            let best = try fit(target, candidate: coefficients, channel: ch, rate: rate, active: active[ch],
                               initialOffset: offset, limit: limit, fill: cbr && block == packet.count-1 && !midWithSide, coding: coding, coder: coder)
            packet.lastLag[ch] = voice?.pitch.lagIndex
            if ch == 0 { previousMidOffset = best.offset }
            coder = best.coder; quantizers[ch] = best.state; gainIndex[ch] = best.gains.last
            frequencies[ch] = coefficients.spectrum.frequencies
            frameSeeds[ch] = (frameSeeds[ch]+1)&3
        }
        if block == packet.count-1 {
            var flags = 0
            for ch in 0..<channels {
                flags = (flags << (packet.count+1)) | (packet.flags[ch] << 1) | (packet.fecMasks[ch] != 0 ? 1 : 0)
            }
            coder.patchInitialBits(UInt32(flags),count: (packet.count+1)*channels)
        }
        packet.coder = coder
        previousMidOnly = midOnly
        redundancy.midOnly = midOnly; redundancy.indices = indices
        pendingFEC.append(redundancy)
        hasEncodedFrame = true
        return header
    }
}
