// Floating-point CELT analysis and quantization derived from celt/celt_encoder.c,
// quant_bands.c and bands.c. See LICENSE.
import Foundation

public enum OpusApplication: Int32, Sendable {
    case voice = 2048
    case audio = 2049
    case restrictedLowDelay = 2051
}

public enum OpusSignal: Int32, Sendable { case automatic = -1000, voice = 3001, music = 3002 }
public enum OpusFEC: Int32, Sendable { case off = 0, on = 1, speechOnly = 2 }
public enum OpusFrameDuration: Int32, Sendable {
    case argument = 5000, ms2_5, ms5, ms10, ms20, ms40, ms60, ms80, ms100, ms120
    public func samples(at rate: Int) -> Int? {
        guard self != .argument else { return nil }
        return [1,2,4,8,16,24,32,40,48][Int(rawValue-5001)]*rate/400
    }
}
public enum OpusRateControl: Equatable, Sendable { case automatic, maximum, bitsPerSecond(Int) }

/// Stateful encoder for interleaved mono or stereo PCM.
public struct OpusEncoder: Sendable {
    public let sampleRate: Int
    public let channels: Int
    public private(set) var application: OpusApplication
    private var geometry = CELTGeometry.standard
    private var speech = SILKFrameEncoder()
    private var tonality: TonalityAnalysis?
    private var stereoWidth = StereoWidth()
    private var celtFade = CELTInputFade()
    private var automaticBandwidth: OpusBandwidth?
    private var highpassFrequency = SILKFrameEncoder.minimumHighpass
    private var highpass = EncoderInputFilter()
    private var inputHistory: [Float]
    private var delayCount: Int { application == .restrictedLowDelay ? 0 : channels*sampleRate/250 }
    public private(set) var bitrate: Int
    public private(set) var finalRange: UInt32 = 0
    public private(set) var expectedLossPercent = 0
    public var fec: OpusFEC = .off
    public var inBandFEC: Bool {
        get { fec != .off }
        set { fec = newValue ? .on : .off }
    }
    public var signal: OpusSignal = .automatic
    public var maximumBandwidth: OpusBandwidth = .full
    public var requestedBandwidth: OpusBandwidth?
    public private(set) var bandwidth: OpusBandwidth = .full
    public private(set) var forcedChannels: Int?
    public var forcedMode: OpusMode?
    public private(set) var complexity: Int = 9
    public private(set) var rateControl: OpusRateControl
    public var frameDuration = OpusFrameDuration.argument
    public var discontinuousTransmission = false
    public var predictionDisabled = false
    private var celtPredictionDisabled = false
    public var phaseInversionDisabled = false
    public private(set) var lsbDepth = 24
    var surroundEnergy: [Float]?
    var isLFE = false
    private var inputPrecision: Int?
    private var quietDuration = 0
    private var peakSignalEnergy: Float = 0
    private var useSpeechDTX = false
    private var pendingSpeechSwitch = false
    private var speechCanSwitch = false
    public var inDTX: Bool {
        if useSpeechDTX, previousMode == .silk || previousMode == .hybrid {
            return speech.quietFrames[0] >= 10 && (speech.inputChannels == 1 || speech.previousMidOnly || speech.quietFrames[1] >= 10)
        }
        return discontinuousTransmission && quietDuration >= 400
    }
    public mutating func setLSBDepth(_ bits: Int) throws {
        guard (8...24).contains(bits) else { throw OpusError.badArgument }
        lsbDepth = bits
    }
    private var lastCodedHeader: PacketHeader?
    private var downmixPending = false
    private var preparedForCELT = false
    private var previousMode: OpusMode? { preparedForCELT ? .celt : lastCodedHeader?.mode }
    private var lastFrameSize = 0

    public mutating func setApplication(_ value: OpusApplication) throws {
        guard value != application else { return }
        guard lastFrameSize == 0 else { throw OpusError.badArgument }
        application = value
    }

    public mutating func setForcedChannels(_ value: Int?) throws {
        if let value, !(1...channels).contains(value) { throw OpusError.badArgument }
        forcedChannels = value
    }

    public mutating func setComplexity(_ value: Int) throws {
        guard (0...10).contains(value) else { throw OpusError.badArgument }
        complexity = value
    }

    public mutating func setRateControl(_ control: OpusRateControl) throws {
        if case .bitsPerSecond(let value) = control { try setBitrate(value); return }
        rateControl = control
        bitrate = effectiveBitrate(frames: lastFrameSize, bytes: 1276)
    }

    private func effectiveBitrate(frames: Int, bytes: Int) -> Int {
        let n = frames == 0 ? sampleRate/400 : frames
        switch rateControl {
        case .automatic: return 60*sampleRate/n+sampleRate*channels
        case .maximum: return min(bytes, 1276)*8*sampleRate/n
        case .bitsPerSecond(let value): return value
        }
    }
    public var variableBitrate = false
    public var constrainedVariableBitrate = false
    private var vbr = CELTVariableBitrate()
    private var frameAnalysis: TonalityAnalysis.Result?
    private var spectralInfo: TonalityAnalysis.Spectrum? { frameAnalysis?.spectrum }
    public mutating func setExpectedLossPercent(_ percent: Int) throws {
        guard (0...100).contains(percent) else { throw OpusError.badArgument }
        expectedLossPercent = percent
    }
    #if DRED
    public private(set) var redundancyDuration = 0
    private var redundancy: RedundancyEncoder?

    /// Maximum redundancy duration in 10 ms units. Zero disables redundancy.
    public mutating func setRedundancyDuration(_ duration: Int) throws {
        guard (0...104).contains(duration) else { throw OpusError.badArgument }
        if duration > 0 && redundancy == nil { redundancy = try RedundancyEncoder.initial.get() }
        redundancyDuration = duration
    }
    private var celtUsesRedundancyBudget: Bool { !variableBitrate && redundancyDuration > 0 }
    #else
    private var celtUsesRedundancyBudget: Bool { false }
    #endif
    private var celtVariableBitrate: Bool { variableBitrate || celtUsesRedundancyBudget }
    public var lookahead: Int { sampleRate/400 + delayCount/channels }
    private var prefilter = CELTPrefilter()
    private var overlapPeak: Float = 0
    private var celtRange: UInt32 = 0
    private var allocationHistory = EncoderAllocation()
    private var consecutiveTransients = 0
    private var delayedIntra: Float = 1
    private var energyError = [Float](repeating: 0,count: 42)
    private var energies = [Float](repeating: 0,count: 42)
    private var overlap = Array(repeating: [CELTSignal](repeating: 0,count: 120),count: 2)
    private var emphasis = CELTEmphasis()

    public init(sampleRate: Int, channels: Int, bitrate: Int = 64000, application: OpusApplication = .restrictedLowDelay) throws {
        guard [8000,12000,16000,24000,48000].contains(sampleRate), (1...2).contains(channels),
              bitrate > 0 else { throw OpusError.badArgument }
        self.sampleRate = sampleRate; self.channels = channels; self.bitrate = min(300000*channels,max(500,bitrate)); rateControl = .bitsPerSecond(self.bitrate)
        self.application = application
        inputHistory = .init(repeating: 0,count: channels*sampleRate/100)
    }

    public mutating func setBitrate(_ bitsPerSecond: Int) throws {
        guard bitsPerSecond > 0 else { throw OpusError.badArgument }
        bitrate = min(300000*channels,max(500,bitsPerSecond))
        rateControl = .bitsPerSecond(bitrate)
    }

    private mutating func resetCELT() {
        energies = .init(repeating: 0,count: 2*geometry.bands)
        overlap = .init(repeating: .init(repeating: 0,count: geometry.window.count),count: 2)
        energyError = .init(repeating: 0,count: energies.count); delayedIntra = 1; allocationHistory = EncoderAllocation()
        emphasis = CELTEmphasis()
        prefilter = CELTPrefilter()
        celtRange = 0; overlapPeak = 0
        consecutiveTransients = 0
        vbr = CELTVariableBitrate(); frameAnalysis = nil
    }

    public mutating func reset() {
        resetCELT()
        preparedForCELT = false
        downmixPending = false
        lastFrameSize = 0; lastCodedHeader = nil; quietDuration = 0; bandwidth = .full
        speech = SILKFrameEncoder()
        peakSignalEnergy = 0; useSpeechDTX = false; pendingSpeechSwitch = false; speechCanSwitch = false
        tonality = nil
        stereoWidth = StereoWidth()
        celtFade = CELTInputFade()
        automaticBandwidth = nil
        highpassFrequency = SILKFrameEncoder.minimumHighpass
        highpass = EncoderInputFilter()
        inputHistory = .init(repeating: 0,count: inputHistory.count)
        finalRange = 0
        #if DRED
        redundancy = redundancyDuration > 0 ? try? RedundancyEncoder.initial.get() : nil
        #endif
    }

    public mutating func encode(_ pcm: [Int16], maximumBytes: Int = 1276) throws -> [UInt8] {
        try encode(pcm.map { Float($0)/32768 }, maximumBytes: maximumBytes, precision: min(16,lsbDepth))
    }

    public mutating func encode(_ pcm: [Float], maximumBytes: Int = 1276) throws -> [UInt8] {
        try encode(pcm, maximumBytes: maximumBytes, precision: lsbDepth)
    }

    mutating func encode(_ pcm: [Float], maximumBytes: Int, precision: Int, analysisPCM: [Float]? = nil) throws -> [UInt8] {
        if let n = frameDuration.samples(at: sampleRate) {
            guard pcm.count >= n*channels && pcm.count.isMultiple(of: channels) else { throw OpusError.badArgument }
            let window = min(pcm.count,95*(sampleRate/50)*channels)
            guard pcm.prefix(window).allSatisfy(\.isFinite) else { throw OpusError.badArgument }
            return try encodePacket(Array(pcm.prefix(n*channels)), maximumBytes: maximumBytes, precision: precision,
                                    lookahead: analysisPCM ?? (pcm.count > n*channels ? Array(pcm.prefix(window)) : nil))
        }
        return try encodePacket(pcm, maximumBytes: maximumBytes, precision: precision, lookahead: analysisPCM)
    }

    // A tight output budget can represent the requested duration using empty frames.
    private func lossPacket(frames: Int, capacity: Int, cbrBytes: Int) throws -> [UInt8] {
        var frequency = sampleRate/frames, code = 0, blocks = 0
        var mode = lastCodedHeader?.mode ?? .hybrid
        let channels = lastCodedHeader?.channels ?? self.channels
        var band = lastCodedHeader?.bandwidth ?? .full
        if frequency > 100 { mode = .celt }
        if frequency == 25 && mode != .silk { frequency = 50; code = 1 }
        if frequency <= 16 {
            if capacity == 1 || (mode == .silk && frequency != 10) {
                mode = .silk
                code = frequency <= 12 ? 1 : 0
                frequency = frequency == 12 ? 25 : 16
            } else {
                blocks = 50/frequency; frequency = 50; code = 3
            }
        }
        var level = 0
        while frequency < 400 { frequency *= 2; level += 1 }
        let base: Int
        switch mode {
        case .silk:
            band = OpusBandwidth(rawValue: min(band.rawValue,OpusBandwidth.wide.rawValue))!
            base = Int(band.rawValue-OpusBandwidth.narrow.rawValue)*32+(level-2)*8
        case .hybrid:
            base = 96+(band == .full ? 16 : 0)+(level-2)*8
        case .celt:
            base = 128+32*max(0,Int(band.rawValue-OpusBandwidth.medium.rawValue))+8*level
        }
        var data = [UInt8(base+(channels-1)*4+code)]
        if code == 3 { data.append(UInt8(blocks)) }
        return variableBitrate ? data : try OpusPacket.pad(data,to: max(data.count,cbrBytes))
    }

    private mutating func encodePacket(_ input: [Float], maximumBytes: Int, precision: Int, lookahead: [Float]? = nil) throws -> [UInt8] {
        let count = input.count/channels
        let valid = [1,2,4,8,16,24,32,40,48].contains(count/(sampleRate/400))
        guard maximumBytes > 0, valid, count.isMultiple(of: sampleRate/400), input.count == count*channels,
              input.allSatisfy(\.isFinite) else { throw OpusError.badArgument }
        #if FixedPoint
        let pcm = input.map { Float(SILKFrameEncoder.sample($0))/32768 }
        let precision = min(16,precision)
        #else
        let pcm = input
        #endif
        if count == sampleRate/10 && maximumBytes == 1 { throw OpusError.bufferTooSmall }
        let frequency = sampleRate/count, frequency12 = 12*sampleRate/count
        let rate = effectiveBitrate(frames: count,bytes: maximumBytes)
        let cbrBytes = min(1276,maximumBytes,(12*rate/8+frequency12/2)/frequency12)
        var effective = variableBitrate ? rate : cbrBytes*frequency12*8/12
        let budget = variableBitrate ? min(1276,maximumBytes) : max(1,cbrBytes)
        #if DRED
        let plan = redundancyDuration == 0 ? nil : RedundancyEncoder.budget(rate: effective,percent: expectedLossPercent,fec: inBandFEC,
            frames: count,sampleRate: sampleRate,chunks: min(26,(redundancyDuration+5)/4))
        let reservedRate = plan?.bitrate ?? 0
        effective -= reservedRate
        #else
        let reservedRate = 0
        #endif
        if budget < 3 || effective < 24*frequency || (frequency < 50 && (budget*frequency < 300 || effective < 2400)) {
            let packet = try lossPacket(frames: count,capacity: maximumBytes,cbrBytes: cbrBytes)
            finalRange = 0
            return packet
        }
        var next = self
        next.bitrate = rate; next.lastFrameSize = count; next.inputPrecision = precision
        let nominal = max(1,(rate*count+4*sampleRate)/(8*sampleRate))
        let size = min(1276,maximumBytes,nominal)
        let width = channels == 2 && forcedChannels != 1 ? next.stereoWidth.measure(pcm, frameRate: frequency) : 0
        #if FixedPoint
        let analysisComplexity = 10
        #else
        let analysisComplexity = 7
        #endif
        var info: TonalityAnalysis.Result?
        var silent = false
        let read = next.tonality?.read ?? 0, subframe = next.tonality?.subframe ?? 0
        if complexity >= analysisComplexity && sampleRate >= 16000 {
            #if FixedPoint
            silent = pcm.allSatisfy { $0 == 0 }
            #else
            silent = pcm.allSatisfy { abs($0) <= 1/Float(1 << precision) }
            #endif
            if next.tonality == nil { next.tonality = TonalityAnalysis() }
            info = next.tonality!.analyze(lookahead ?? input, channels: channels, sampleRate: sampleRate, lsb: precision, frameSize: count)
            if !silent, let info, info.activity > 0.1 {
                next.peakSignalEnergy = max(0.999*peakSignalEnergy,Self.energy(pcm))
            }
        } else { next.tonality = nil }
        next.useSpeechDTX = discontinuousTransmission && !silent && info == nil
        let music = info.map { observation in
            previousMode.map { $0 == .celt ? observation.maximum : observation.minimum } ?? observation.music
        }
        var config = next.configurePacket(width: width, music: music, detected: info?.bandwidth, count: count, maximum: budget, rate: effective)
        config.reservedRate = reservedRate
        #if DRED
        config.plan = plan
        #endif
        var unit = min(count,sampleRate/50)
        if config.speech && config.bandwidth <= OpusBandwidth.wide.rawValue {
            switch 1000*count/sampleRate {
            case 40,60: unit = count
            case 80,120: unit = count/2
            default: break
            }
        }
        let blocks = count/unit
        let lm = [sampleRate/400,sampleRate/200,sampleRate/100,sampleRate/50].firstIndex(of: min(unit,sampleRate/50))!
        let packet: [UInt8]
        if blocks == 1 {
            packet = try next.encodeAnalyzed(pcm,configuration: config,info: info,silent: silent,lm: lm,
                                             actualRate: effective,size: size,maximum: budget,first: true,last: true,firstActive: true)
        } else {
            let limit = variableBitrate || rateControl == .maximum ? maximumBytes : cbrBytes
            let headerBytes = blocks == 2 ? 3 : 2+2*(blocks-1)
            let totalSpace = blocks+limit-headerBytes
            let reservedBytes = 3*reservedRate/(24*sampleRate/count)
            let baseSize = min(3*effective/(24*sampleRate/unit),(totalSpace-reservedBytes)/blocks)
            var consumed = 0
            var merged = Repacketizer(), allSuppressed = true
            next.tonality?.read = read
            next.tonality?.subframe = subframe
            let pending = next.downmixPending
            next.downmixPending = false
            for i in 0..<blocks {
                let start = i*unit*channels, input = Array(pcm[start..<start+unit*channels])
                let observation = next.tonality?.info(length: unit,sampleRate: sampleRate)
                let perFrame = max(1,min(1276,totalSpace-consumed,baseSize+(allSuppressed ? reservedBytes : 0)))
                let encoded = try next.encodeAnalyzed(input,configuration: config,info: observation,silent: silent,lm: lm,
                                                      actualRate: effective,size: perFrame,maximum: perFrame,first: i == 0,last: i == blocks-1,firstActive: allSuppressed)
                consumed += encoded.count
                allSuppressed = allSuppressed && encoded.count == 1
                try merged.append(encoded)
            }
            next.downmixPending = pending
            packet = try merged.packet(paddedTo: variableBitrate || allSuppressed ? nil : limit)
        }
        guard packet.count <= maximumBytes else { throw OpusError.bufferTooSmall }
        self = next
        return packet
    }

    private static func energy(_ pcm: [Float]) -> Float {
        pcm.reduce(Float.zero) { $0+$1*$1 }/Float(pcm.count)
    }

    private mutating func encodeAnalyzed(_ pcm: [Float], configuration: PacketConfiguration, info: TonalityAnalysis.Result?,
                                         silent: Bool, lm: Int, actualRate: Int, size: Int, maximum: Int,
                                         first: Bool, last: Bool, firstActive: Bool) throws -> [UInt8] {
        let count = pcm.count/channels
        let activity = silent ? false : info.map { $0.activity >= 0.1 || peakSignalEnergy < 316.23*Self.energy(pcm) }
        frameAnalysis = info
        quietDuration = discontinuousTransmission && activity == false ? quietDuration+count*2000/sampleRate : 0
        let suppress = quietDuration > 400 && quietDuration <= 1200
        if quietDuration > 1200 { quietDuration = 400 }
        let packet = try encodeAudio(pcm, configuration: configuration, activity: activity, lm: lm, actualRate: actualRate,
                                     size: size, maximum: maximum, first: first, last: last)
        lastCodedHeader = PacketHeader(toc: packet[0])
        if suppress { finalRange = 0; return [packet[0]&0xfc] }
        guard packet.count > 1 else { return packet }
        #if DRED
        if firstActive, redundancy != nil, let plan = configuration.plan {
            var chunks = min(26,(redundancyDuration+5)/4)
            if variableBitrate { chunks = min(chunks,plan.targetChunks) }
            let available = min(1000,maximum-packet.count-3)
            let space = available-(available+3)/255-2
            let payload = redundancy!.payload(chunks: chunks,capacity: space,q0: plan.q0,delta: plan.delta)
            if !payload.isEmpty {
                var rp = Repacketizer()
                try rp.append(packet)
                return try rp.packet(paddedTo: variableBitrate ? nil : size,
                                     adding: [PacketExtension(id: 126,frame: 0,data: payload[...])])
            }
        }
        #endif
        return variableBitrate || packet.count == size ? packet : try OpusPacket.pad(packet,to: size)
    }

    public mutating func encode(_ pcm: UnsafeBufferPointer<Float>, into packet: UnsafeMutableBufferPointer<UInt8>) throws -> Int {
        let bytes = try encode(Array(pcm),maximumBytes: packet.count)
        _ = packet.update(from: bytes)
        return bytes.count
    }

    public mutating func encode(_ pcm: UnsafeBufferPointer<Int16>, into packet: UnsafeMutableBufferPointer<UInt8>) throws -> Int {
        let bytes = try encode(Array(pcm),maximumBytes: packet.count)
        _ = packet.update(from: bytes)
        return bytes.count
    }

    private mutating func filterInput(_ input: [Float], speechMode: Bool) -> [Float] {
        let target = speechMode ? speech.highpassTarget : SILKFrameEncoder.minimumHighpass
        highpassFrequency += ((target-highpassFrequency)*983) >> 16
        let cutoff = application == .voice ? SILKLinearPrediction.linearGain(highpassFrequency >> 8) : nil
        return highpass.apply(input,rate: sampleRate,channels: channels,voiceCutoff: cutoff)
    }

    private struct PacketConfiguration {
        let channels: Int, bandwidth: Int32, equivalentRate: Int
        let speech: Bool, toCELT: Bool, fromCELT: Bool, fec: Bool
        var reservedRate = 0
        #if DRED
        var plan: RedundancyEncoder.Budget?
        #endif
    }

    private mutating func configurePacket(width: Float, music: Float?, detected: Int?, count: Int,
                                          maximum: Int, rate: Int) -> PacketConfiguration {
        let frequency = sampleRate/count
        let control = EncoderRate(frameRate: frequency, bitrate: rate, vbr: variableBitrate,
                                  complexity: complexity, loss: expectedLossPercent)
        let voiceEstimate: Int
        switch signal {
        case .voice: voiceEstimate = 127
        case .music: voiceEstimate = 0
        case .automatic:
            if let music {
                let estimate = (Int((100*(1-music)).rounded())*327) >> 8
                voiceEstimate = application == .audio ? min(115, estimate) : estimate
            } else { voiceEstimate = application == .voice ? 115 : 48 }
        }
        var codedChannels = forcedChannels ?? control.channels(channels, voice: voiceEstimate, previous: lastCodedHeader?.channels ?? channels)
        let inputBand: OpusBandwidth
        switch sampleRate {
        case 8000: inputBand = .narrow
        case 12000: inputBand = .medium
        case 16000: inputBand = .wide
        case 24000: inputBand = .superwide
        default: inputBand = .full
        }
        let equivalent = control.equivalent(channels: codedChannels)
        #if FixedPoint
        let widthQ15 = Int(width*32768)
        let voiceThreshold = (((32767-widthQ15)*64000) >> 15)+((widthQ15*44000) >> 15)
        let musicThreshold = (((32767-widthQ15)*10000) >> 15)+((widthQ15*10000) >> 15)
        #else
        let voiceThreshold = Int((1-width)*64000+width*44000)
        let musicThreshold = 10000
        #endif
        var modeThreshold = musicThreshold + ((voiceEstimate*voiceEstimate*(voiceThreshold-musicThreshold)) >> 14)
        if application == .voice { modeThreshold += 8000 }
        if let previousMode { modeThreshold += previousMode == .celt ? -4000 : 4000 }
        var preferSpeech = equivalent < modeThreshold
        if inBandFEC && expectedLossPercent > (128-voiceEstimate) >> 4 && (fec != .speechOnly || voiceEstimate > 25) {
            preferSpeech = true
        }
        if useSpeechDTX && voiceEstimate > 100 { preferSpeech = true }
        let selectedMode = forcedMode
        if selectedMode == nil && maximum < (frequency > 50 ? 9000 : 6000)*count/(sampleRate*8) { preferSpeech = false }
        let requestedSpeech = !isLFE && frequency <= 100 && application != .restrictedLowDelay && (selectedMode.map { $0 != .celt } ?? preferSpeech)
        let switchingToCELT = !requestedSpeech && frequency <= 100 && previousMode.map { $0 != .celt } == true
        let switchingFromCELT = requestedSpeech && previousMode == .celt
        let voice = requestedSpeech || switchingToCELT
        downmixPending = codedChannels == 1 && lastCodedHeader?.channels == 2 && !downmixPending && voice && previousMode != .celt
        if downmixPending { codedChannels = 2 }
        let equivalentRate = control.equivalent(channels: codedChannels, mode: voice ? .silk : .celt)
        var base = bandwidth
        if !voice || lastCodedHeader == nil || speech.switchAllowed {
            base = control.bandwidth(equivalent: equivalentRate,voice: voiceEstimate,previous: automaticBandwidth)
            automaticBandwidth = base
            if voice && lastCodedHeader != nil && (speech.internalRate != 16 || speech.bandwidthFilters[0].direction != 0) {
                base = OpusBandwidth(rawValue: min(base.rawValue,OpusBandwidth.wide.rawValue))!
            }
        }
        var selected = min(inputBand.rawValue,requestedBandwidth?.rawValue ?? min(base.rawValue,maximumBandwidth.rawValue))
        if let detected, requestedBandwidth == nil {
            let detectedLevel = detected <= 12 ? 0 : (detected <= 14 ? 1 : (detected <= 16 ? 2 : (detected <= 18 ? 3 : 4)))
            let rate = equivalentRate
            let minimum: Int
            if !voice && rate <= 18000*codedChannels { minimum = 0 }
            else if !voice && rate <= 24000*codedChannels { minimum = 1 }
            else if rate <= 30000*codedChannels { minimum = 2 }
            else if rate <= 44000*codedChannels { minimum = 3 }
            else { minimum = 4 }
            selected = min(selected, OpusBandwidth.narrow.rawValue+Int32(max(minimum, detectedLevel)))
        }
        if voice && frequency*maximum*8 < 15000 { selected = min(selected, OpusBandwidth.wide.rawValue) }
        var useFEC = false
        if voice && inBandFEC && expectedLossPercent > 0 {
            let rates = [12000,14000,16000,20000,22000]
            let initial = selected
            while true {
                let index = Int(selected-OpusBandwidth.narrow.rawValue)
                let threshold = rates[index]+(speech.fecEnabled ? -1000 : 1000)
                let adjusted = (threshold*(125-min(25,expectedLossPercent))*655) >> 16
                if equivalentRate > adjusted { useFEC = true; break }
                if expectedLossPercent <= 5 || index == 0 { selected = initial; break }
                selected -= 1
            }
        }
        if !voice && selected == OpusBandwidth.medium.rawValue { selected = OpusBandwidth.wide.rawValue }
        if isLFE { selected = OpusBandwidth.narrow.rawValue }
        bandwidth = OpusBandwidth(rawValue: selected)!
        return PacketConfiguration(channels: codedChannels, bandwidth: selected, equivalentRate: equivalentRate,
                                   speech: voice, toCELT: switchingToCELT, fromCELT: switchingFromCELT, fec: useFEC)
    }

    private mutating func encodeAudio(_ samples: [Float], configuration: PacketConfiguration, activity: Bool?,
                                      lm: Int, actualRate: Int, size: Int, maximum: Int, first: Bool, last: Bool) throws -> [UInt8] {
        let frequency = sampleRate/(samples.count/channels)
        let voice = configuration.speech, selected = configuration.bandwidth, useFEC = configuration.fec
        let codedChannels = configuration.channels, equivalentRate = configuration.equivalentRate
        let switchingToCELT = last && configuration.toCELT, switchingFromCELT = first && configuration.fromCELT
        let control = EncoderRate(frameRate: frequency, bitrate: actualRate, vbr: variableBitrate,
                                  complexity: complexity, loss: expectedLossPercent)
        if switchingFromCELT { speech = SILKFrameEncoder() }
        let bandwidthChange = pendingSpeechSwitch && voice
        pendingSpeechSwitch = false
        let speechInput = filterInput(samples,speechMode: voice)
        #if DRED
        if redundancyDuration > 0 {
            let delay = delayCount/channels
            try redundancy?.process(speechInput,rate: sampleRate,channels: channels,delay: delay,active: activity)
        } else {
            redundancy?.clearAvailableHistory()
        }
        #endif
        let history = inputHistory
        let aligned = history.suffix(delayCount)+speechInput
        let input = Array(aligned.prefix(samples.count))
        inputHistory = Array((history+speechInput).suffix(history.count))
        let precedingMode = previousMode
        preparedForCELT = switchingToCELT
        let bandwidth = selected == OpusBandwidth.medium.rawValue ? 1 : max(0,Int(selected-OpusBandwidth.medium.rawValue))
        let end = [13,17,19,21][bandwidth], capacity = size-1
        if voice {
            let hybrid = bandwidth >= 2
            let desiredSpeechRate = selected == OpusBandwidth.narrow.rawValue ? 8 : (selected == OpusBandwidth.medium.rawValue ? 12 : 16)
            let space = variableBitrate ? maximum : size
            let maxRate = frequency*space*8*(frequency > 50 ? 2 : 3)/3
            let upper = min(sampleRate/1000, hybrid || maxRate >= 8000 ? 16 : (maxRate >= 7000 ? 12 : 8))
            // CELT-to-SILK prefill resets each internal frame of a long packet.
            // A SILK bandwidth change retains the previous low-pass filter state.
            let originalRate = configuration.fromCELT && !bandwidthChange ? 0 : speech.internalRate
            let allowed = speech.switchAllowed
            if bandwidthChange || (configuration.fromCELT && !first) {
                speech.resetChannelsForPrefill(preservingBandwidth: bandwidthChange)
            }
            var ready = 0, speechRate = 0
            for ch in 0..<codedChannels {
                let prior = ch == 0 || ch < speech.inputChannels || bandwidthChange ? originalRate : 0
                if ch == 1 && speech.inputChannels == 1 && !bandwidthChange { speech.bandwidthFilters[ch] = SILKBandwidthTransition() }
                let decision = speech.bandwidthFilters[ch].configure(current: prior,desired: min(desiredSpeechRate,upper),
                    minimum: hybrid ? 16 : 8,maximum: upper,allowed: allowed,commit: speechCanSwitch)
                if ch == 0 { speechRate = decision.rate }
                if decision.ready { ready += 1 }
            }
            let speechPCM = channels == codedChannels ? speechInput : SILKFrameEncoder.downmix(speechInput)
            var extra = switchingToCELT || switchingFromCELT || bandwidthChange ? control.redundancyBytes(capacity: space, channels: codedChannels) : 0
            let available = max(0,space-1-extra)
            let desired = max(0,min(space-extra,actualRate*(samples.count/channels)/(8*sampleRate))-1)*8*frequency
            let band: OpusBandwidth = bandwidth == 3 ? .full : .superwide
            var speechBits = hybrid ? EncoderRate.hybridSpeechRate(total: desired, channels: codedChannels, bandwidth: band,
                                                                  vbr: variableBitrate, fec: useFEC) : desired
            if let surroundEnergy, variableBitrate {
                let end = selected == OpusBandwidth.narrow.rawValue ? 13 : (selected == OpusBandwidth.medium.rawValue ? 15 : 17)
                var sum: Float = 0
                for ch in 0..<channels {
                    for i in 0..<end {
                        let mask = max(-2,min(0.5,surroundEnergy[21*ch+i]))
                        sum += mask > 0 ? mask*0.5 : mask
                    }
                }
                let depth = sum/Float(end)*Float(channels)+0.2
                let offset = max(Int(Float(desiredSpeechRate*1000)*depth),-2*speechBits/3)
                speechBits += hybrid ? 3*offset/5 : offset
            }
            var maxBits = available*8 - (extra == 0 ? 0 : (hybrid ? 21 : 1))
            if hybrid || (!variableBitrate && configuration.reservedRate > 0) {
                if variableBitrate {
                    maxBits = EncoderRate.hybridSpeechRate(total: maxBits*frequency, channels: codedChannels, bandwidth: band,
                                                          vbr: true, fec: useFEC)/frequency
                } else {
                    let other = max(0,maxBits-speechBits/frequency)
                    maxBits -= other*3/4
                }
            }
            for _ in 0..<ready { maxBits -= maxBits*5/(1000*(samples.count/channels)/sampleRate+5) }
            if configuration.fromCELT || bandwidthChange {
                let ramp = sampleRate/400
                let start = history.count/channels - delayCount/channels - ramp
                var warmup = history
                for frame in 0..<(start+ramp) {
                    let window = frame < start ? 0 : CELTModeTables.window[(frame-start)*(48000/sampleRate)]
                    for ch in 0..<channels { warmup[frame*channels+ch] *= window*window }
                }
                if codedChannels != channels {
                    warmup = SILKFrameEncoder.downmix(warmup)
                }
                _ = try speech.encode(warmup,sampleRate: sampleRate,channels: codedChannels,internalRate: speechRate,
                                      complexity: 0,capacity: 0,maxBits: 0,bitrate: speechBits,cbr: false,
                                      toMono: downmixPending,fec: useFEC,loss: expectedLossPercent,reducedDependency: predictionDisabled,prefill: true,activityDecision: activity)
            }
            let coded = try speech.encode(speechPCM,sampleRate: sampleRate,channels: codedChannels,internalRate: speechRate,
                                          complexity: complexity,capacity: space-1,maxBits: maxBits,bitrate: speechBits,
                                          cbr: !variableBitrate && !hybrid && configuration.reservedRate == 0,toMono: downmixPending,fec: useFEC,loss: expectedLossPercent,
                                          reducedDependency: predictionDisabled,activityDecision: activity,dtx: useSpeechDTX)
            let header = hybrid ? UInt8(96+(bandwidth == 3 ? 16 : 0)+(lm == 3 ? 8 : 0)+(codedChannels-1)*4) : coded.0
            // SILK may change rate on the following packet even when this packet
            // has no room for a redundant CELT frame.
            speechCanSwitch = ready > 0 && last
            if speech.suppressPacket { finalRange = 0; return [header] }
            if speechCanSwitch {
                extra = control.redundancyBytes(capacity: space,channels: codedChannels)
                pendingSpeechSwitch = extra > 0
            }
            let celtWidth = hybrid && codedChannels == 2 ? (downmixPending ? 0 : speech.stereo.smoothedWidth) : CELTInputFade.width(equivalentRate: equivalentRate)
            let pcm = celtInput(input, highBandRate: hybrid ? desired-speechBits : nil, width: celtWidth)
            let prefill = hybrid && precedingMode != nil && precedingMode != .hybrid ? prefillSamples(history) : nil
            return try finishSpeechPacket(header: header, coder: coded.1, pcm: pcm, channels: codedChannels,
                                          lm: lm, end: hybrid ? end : (speechRate == 8 ? 13 : 17), size: space, reservedBytes: configuration.reservedRate/(8*frequency), redundancy: extra, celtFirst: !speechCanSwitch && (switchingFromCELT || bandwidthChange), bandwidthChange: bandwidthChange, highBandRate: max(0,actualRate-speechBits), prefill: prefill)
        }
        let header = UInt8(128 + 32*bandwidth + 8*lm + (codedChannels-1)*4)
        let pcm = celtInput(input, highBandRate: nil, width: CELTInputFade.width(equivalentRate: equivalentRate))
        let changed = precedingMode != nil && precedingMode != .celt
        let rate = celtVariableBitrate ? actualRate : nil
        if changed { try prefillCELT(prefillSamples(history),start: 0,end: end,channels: codedChannels,bitrate: rate) }
        let limit = rate == nil ? capacity : maximum-1
        let celtCapacity = min(limit,max(6,limit-3*(configuration.reservedRate/(8*frequency))/4))
        return try [header]+encodeFrame(pcm,lm: lm,end: end,capacity: celtCapacity,
                                        codedChannels: codedChannels,hybridRate: rate,forceIntra: changed)
    }

    private func prefillSamples(_ history: [Float]) -> [Float] {
        Array(history.dropLast(delayCount).suffix(sampleRate/400*channels))
    }

    private mutating func prefillCELT(_ samples: [Float], start: Int, end: Int, channels: Int, bitrate: Int?) throws {
        resetCELT()
        _ = try encodeFrame(samples,lm: 0,end: end,capacity: 2,firstBand: start,codedChannels: channels,hybridRate: bitrate)
    }

    private mutating func celtInput(_ input: [Float], highBandRate: Int?, width: Int) -> [Float] {
        celtFade.apply(input, channels: channels, sampleRate: sampleRate, highBandRate: surroundEnergy == nil ? highBandRate : nil, width: surroundEnergy == nil ? width : 16384)
    }

    private mutating func finishSpeechPacket(header: UInt8, coder original: RangeEncoder, pcm: [Float], channels: Int,
                                             lm: Int, end: Int, size: Int, reservedBytes: Int, redundancy: Int, celtFirst: Bool, bandwidthChange: Bool, highBandRate: Int, prefill: [Float]?) throws -> [UInt8] {
        let hybrid = header >= 96, capacity = size-1
        if original.tell > capacity*8 {
            finalRange = 0
            return [header,0]
        }
        var coder = original, extra = 0
        if coder.tell + (hybrid ? 37 : 17) <= capacity*8 {
            if hybrid { coder.encodeBit(redundancy > 0, logProbability: 12) }
            if redundancy > 0 {
                coder.encodeBit(celtFirst, logProbability: 1)
                let available = capacity - (coder.tell+(hybrid ? 18 : 7))/8
                extra = max(2, min(available, redundancy))
                if hybrid { coder.encodeUInt(UInt32(extra-2), total: 256) }
            }
        }
        if extra == 0 { pendingSpeechSwitch = false }
        let length = sampleRate/200*self.channels
        var redundant = [UInt8](), redundantRange: UInt32 = 0
        if extra > 0 && celtFirst {
            redundant = try encodeFrame(Array(pcm.prefix(length)), lm: 1, end: end, capacity: extra, codedChannels: channels, forceIntra: bandwidthChange, reusePrediction: !hybrid, constantRate: true)
            redundantRange = finalRange
            resetCELT()
        }
        var packet = [header]
        if hybrid {
            let rate = celtVariableBitrate ? highBandRate : nil
            if let prefill { try prefillCELT(prefill,start: 17,end: end,channels: channels,bitrate: rate) }
            let limit = capacity-extra
            let celtCapacity = min(limit,max((coder.tell+7)/8+5,limit-3*reservedBytes/4))
            if celtCapacity < capacity { coder.shrink(to: celtCapacity) }
            packet += try encodeFrame(pcm, lm: lm, end: end, capacity: celtCapacity, firstBand: 17, shared: coder, codedChannels: channels, hybridRate: rate,forceIntra: prefill != nil,useSpeechInfo: prefill == nil && !(extra > 0 && celtFirst))
        } else {
            let used = max(extra == 0 ? 2 : 1, (coder.tell+7)/8)
            coder.shrink(to: used)
            finalRange = coder.range
            coder.finish()
            guard !coder.failed else { throw OpusError.internalError }
            packet += coder.buffer
            if extra == 0 {
                while packet.count > 3 && packet.last == 0 { packet.removeLast() }
            }
        }
        let mainRange = finalRange
        if extra > 0 && !celtFirst {
            resetCELT()
            let start = pcm.count-length
            let prefill = Array(pcm[(start-length/2)..<start])
            _ = try encodeFrame(prefill, lm: 0, end: end, capacity: 2, codedChannels: channels, forceIntra: true, constantRate: true)
            redundant = try encodeFrame(Array(pcm.suffix(length)), lm: 1, end: end, capacity: extra, codedChannels: channels, forceIntra: true, constantRate: true)
            redundantRange = finalRange
        }
        packet += redundant
        finalRange = mainRange ^ redundantRange
        return packet
    }

    mutating func encodeFrame(_ pcm: [Float], lm: Int, end: Int, capacity maximumCapacity: Int,
                                      firstBand: Int = 0, shared: RangeEncoder? = nil, codedChannels: Int? = nil, hybridRate: Int? = nil, forceIntra: Bool = false, reusePrediction: Bool = false, constantRate: Bool = false, useSpeechInfo: Bool = false, signalling: Bool = false, customBitrate: Int? = nil) throws -> [UInt8] {
        let frameRate = 400 >> lm
        // The CELT bitrate control caps the requested rate per input channel.
        let celtRate = hybridRate.flatMap { $0 > 500 ? min($0,260000*channels) : nil }
        var vbrRate = celtRate.map { ($0*8+frameRate/2)/frameRate }
        var frameCapacity = maximumCapacity
        if let customBitrate {
            let samples = pcm.count/channels
            if variableBitrate {
                let denominator = geometry.rate >> 3
                let rate = (customBitrate*samples+denominator/2)/denominator-64
                if rate > 0 { vbrRate = rate }
            } else {
                let bytes = (customBitrate*samples+4*geometry.rate)/(8*geometry.rate)-1
                frameCapacity = min(maximumCapacity,max(2,bytes))
            }
        }
        let constrained = firstBand == 0 && constrainedVariableBitrate && !celtUsesRedundancyBudget
        let capacity: Int
        if let vbrRate, constrained {
            capacity = min(frameCapacity,max(2,(2*vbrRate-vbr.reservoir) >> 6))
        } else { capacity = frameCapacity }
        // The leading redundancy on entry to SILK uses the preceding CELT prediction setting.
        let disablePrediction = forceIntra || (reusePrediction ? celtPredictionDisabled : predictionDisabled)
        celtPredictionDisabled = disablePrediction
        let m = 1 << lm, n = geometry.shortSize*m, up = geometry.rate/sampleRate, c = codedChannels ?? channels
        let edges = geometry.edges, bands = firstBand..<end
        #if FixedPoint
        let threshold: Float = 0
        #else
        let threshold = 1/Float(1 << (inputPrecision ?? lsbDepth))
        #endif
        // The release measures the coded channel count for silence, but filters every input channel.
        let peakSamples = pcm.prefix(c*n/up)
        let peak = peakSamples.reduce(overlapPeak) { max($0,abs($1)) }
        let silent = shared == nil && peak <= threshold
        overlapPeak = peakSamples.suffix(c*geometry.window.count/up).reduce(Float.zero) { max($0,abs($1)) }
        var spectrum = [[Float]](), target = energies
        var amplitudes = [CELTBandAmplitude](repeating: 0,count: energies.count)
        var time = [[CELTSignal]]()
        for ch in 0..<channels {
            var input = overlap[ch]
            for i in 0..<n {
                var x = i.isMultiple(of: up) ? pcm[(i/up)*channels+ch]*32768 : 0
                #if !FixedPoint
                if peak > 65536 { x = min(65536,max(-65536,x)) }
                #endif
                input.append(emphasis.analysis(x,geometry: geometry,channel: ch))
            }
            time.append(input)
        }
        let previousPitch = prefilter.previous
        let pitch = prefilter.apply(&time,geometry: geometry,
            enabled: (capacity > 12*c || (isLFE && capacity > 3)) && firstBand == 0 && !silent && !disablePrediction && complexity >= 5,
            capacity: capacity,loss: expectedLossPercent,pitchRatio: spectralInfo?.pitchRatio ?? 1)
        for ch in 0..<channels { overlap[ch] = Array(time[ch].suffix(geometry.window.count)) }
        // Custom packets already used one byte of the two-byte minimum for their header.
        guard capacity >= (signalling ? 1 : 2) else { finalRange = 0; return [] }
        var budget = capacity*8
        var coder = shared ?? RangeEncoder(capacity: capacity)
        let initialTell = coder.tellFractional
        let filled = shared == nil ? 0 : (coder.tell+4) >> 3
        var availableBytes = capacity-filled
        var effectiveBytes = vbrRate.map { $0 >> 6 } ?? availableBytes
        let voiced = useSpeechInfo && speech.pitchHistory[0].correlation > 0
        let allowWeak = firstBand > 0 && effectiveBytes < 15 && !voiced
        if shared == nil { coder.encodeBit(silent,logProbability: 15) }
        if silent {
            if vbrRate != nil {
                availableBytes = min(2,availableBytes)
                effectiveBytes = availableBytes
                coder.shrink(to: filled+availableBytes)
                budget = coder.buffer.count*8
            }
            // Run the normal analysis to advance the prediction and allocation histories.
            coder.accountForSilentFrame()
        }
        if firstBand == 0 && coder.tell+16 <= budget {
            coder.encodeBit(pitch != nil,logProbability: 1)
            if let pitch {
                let value = pitch.period+1
                let octave = Int.bitWidth-value.leadingZeroBitCount-5
                coder.encodeUInt(UInt32(octave),total: 6)
                coder.encodeBits(UInt32(value-(16 << octave)),count: 4+octave)
                coder.encodeBits(UInt32(pitch.gainIndex),count: 3)
                coder.encodeSymbol(pitch.tap,icdf: [2,1,0],bits: 2)
            }
        }
        var analysis = complexity > 0 && !isLFE ? CELTTransientAnalysis.measure(time, weak: allowWeak) : (false,0,0,false)
        let canSignalTransient = lm > 0 && coder.tell+3 <= budget
        var transient = canSignalTransient && analysis.0
        var blocks = transient ? m : 1
        #if FixedPoint
        typealias Bin = Int
        func transform(_ signal: [CELTSignal], level: Int) -> [Bin] { geometry.forwardFixed(signal,level: level) }
        #else
        typealias Bin = Float
        func transform(_ signal: [CELTSignal], level: Int) -> [Bin] { geometry.forward(signal,level: level) }
        #endif
        func transformChannel(_ signal: [CELTSignal], shortBlocks: Bool) -> [Bin] {
            var freq: [Bin]
            if shortBlocks {
                freq = .init(repeating: 0,count: n)
                let span = geometry.shortSize
                for block in 0..<m {
                    let start = block*span
                    let bins = transform(Array(signal[start..<start+span+geometry.window.count]),level: 0)
                    for k in bins.indices { freq[k*m+block] = bins[k] }
                }
            } else { freq = transform(signal,level: lm) }
            return freq
        }
        func frequencyBins(_ ch: Int, shortBlocks: Bool) -> [Bin] {
            var freq = transformChannel(time[ch],shortBlocks: shortBlocks)
            if channels == 2 && c == 1 {
                let right = transformChannel(time[1],shortBlocks: shortBlocks)
                for i in freq.indices {
                    #if FixedPoint
                    freq[i] = (freq[i] >> 1) + (right[i] >> 1)
                    #else
                    freq[i] = 0.5*freq[i] + 0.5*right[i]
                    #endif
                }
            }
            for i in freq.indices { freq[i] = i < n/up ? freq[i]*Bin(up) : 0 }
            return freq
        }
        func measureSpectrum() {
            spectrum.removeAll(keepingCapacity: true)
            for ch in 0..<c {
                #if FixedPoint
                let bins = frequencyBins(ch,shortBlocks: transient)
                var freq = [Float](repeating: 0,count: n), lowAmplitude = 0
                #else
                var freq = frequencyBins(ch,shortBlocks: transient)
                #endif
                for i in 0..<end {
                    let range = edges[i]*m..<edges[i+1]*m
                    #if FixedPoint
                    var energy = CELTFixedMath.bandAmplitude(bins[range],logWidth: geometry.logWidths[i],lm: lm)
                    if i == 0 { lowAmplitude = energy }
                    if isLFE && i >= 2 { energy = max(1,min(energy,CELTFixedMath.q15(3,lowAmplitude))) }
                    amplitudes[ch*geometry.bands+i] = energy
                    target[ch*geometry.bands+i] = CELTFixedMath.bandLogAmplitude(energy,band: i)
                    freq.replaceSubrange(range,with: CELTFixedMath.normalizedBand(bins[range],amplitude: energy))
                    #else
                    var energy = (freq[range].reduce(Float(1e-27)) { $0+$1*$1 }).squareRoot()
                    if isLFE && i >= 2 { energy = max(1e-15,min(energy,1e-4*amplitudes[0])) }
                    amplitudes[ch*geometry.bands+i] = energy
                    target[ch*geometry.bands+i] = CELTMath.log2(energy)-CELTFrameDecoder.means[i]
                    let gain = 1/(1e-27+energy)
                    for k in range { freq[k] *= gain }
                    #endif
                }
                spectrum.append(freq)
            }
        }
        measureSpectrum()
        let temporal = isLFE ? 0 : vbr.measure(target,bands: bands,stride: geometry.bands,channels: c,transient: transient,lm: lm)
        var longEnergy = target
        if transient && complexity >= 8 {
            for ch in 0..<c {
                let long = frequencyBins(ch,shortBlocks: false)
                for i in 0..<end {
                    #if FixedPoint
                    let range = edges[i]*m..<edges[i+1]*m
                    let energy = CELTFixedMath.bandAmplitude(long[range],logWidth: geometry.logWidths[i],lm: lm)
                    longEnergy[ch*geometry.bands+i] = CELTFixedMath.bandLogAmplitude(energy,band: i)+0.5*Float(lm)
                    #else
                    let range = edges[i]*m..<edges[i+1]*m
                    let power = long[range].reduce(Float(1e-27)) { $0+$1*$1 }
                    longEnergy[ch*geometry.bands+i] = CELTMath.log2(power.squareRoot())
                        - CELTFrameDecoder.means[i]+0.5*Float(lm)
                    #endif
                }
            }
        }
        if canSignalTransient && !transient && complexity >= 5 && !isLFE && firstBand == 0
            && CELTTransientAnalysis.spectralOnset(current: target,previous: energies,bands: bands,stride: geometry.bands,channels: c) {
            transient = true; blocks = m; analysis.1 = 0.2
            measureSpectrum()
            for ch in 0..<c {
                for band in bands { longEnergy[ch*geometry.bands+band] += 0.5*Float(lm) }
            }
        }
        if canSignalTransient { coder.encodeBit(transient,logProbability: 3) }
        let surround = firstBand == 0 && !isLFE ? surroundEnergy.map { CELTSurroundMask(energy: $0,channels: c,previousBands: allocationHistory.previousCoded) } : nil
        var spectral = CELTSpectralAnalysis(logEnergy: target,longEnergy: longEnergy,previous: energies,
            geometry: geometry,channels: c,bands: bands,lm: lm,capacity: effectiveBytes,depth: inputPrecision ?? lsbDepth,
            transient: transient,vbr: celtVariableBitrate && !constantRate,constrained: constrained,leakage: spectralInfo?.leakage ?? [],surround: surround,isLFE: isLFE)
        if isLFE { spectral.offsets[0] = min(8,effectiveBytes/3) }
        #if FixedPoint
        var distortion = 0
        #else
        var distortion: Float = 0
        #endif
        for ch in 0..<c {
            for i in bands {
                let k = ch*geometry.bands+i
                #if FixedPoint
                if abs(target[k]-energies[k]) < 2 { target[k] -= Float(Int(energyError[k]*1024) >> 2)/1024 }
                let difference = (Int(target[k]*1024) >> 3)-(Int(energies[k]*1024) >> 3)
                #else
                if abs(target[k]-energies[k]) < 2 { target[k] -= 0.25*energyError[k] }
                let difference = target[k]-energies[k]
                #endif
                distortion += difference*difference
            }
        }
        let twoPass = !disablePrediction && complexity >= 4 && coder.tell+3 <= budget
        let force = coder.tell+3 <= budget && (disablePrediction || (!twoPass && delayedIntra > Float(2*c*bands.count) && availableBytes > c*bands.count))
        func trial(intra: Bool) -> CoarseEnergy {
            CoarseEnergy(coder: coder,old: energies,target: target,bands: bands,bandCount: geometry.bands,
                         channels: c,lm: lm,budget: budget,capacity: availableBytes,intra: intra,isLFE: isLFE)
        }
        var isIntra = force
        var coarse = trial(intra: force)
        if twoPass {
            let intra = trial(intra: true)
            let bias = Int(Float(budget)*delayedIntra*Float(expectedLossPercent)/Float(c*512))
            if intra.penalty < coarse.penalty || (intra.penalty == coarse.penalty && coarse.coder.tellFractional+bias > intra.coder.tellFractional) {
                coarse = intra; isIntra = true
            }
        }
        #if FixedPoint
        let coef = [29440,26112,21248,16384][lm]
        let carried = CELTFixedMath.q15(CELTFixedMath.q15(coef,coef),Int(delayedIntra))
        delayedIntra = Float(min(200,distortion >> 14)+(isIntra ? 0 : carried))
        #else
        let coefficient: Float = [29440,26112,21248,16384][lm]/32768
        delayedIntra = min(200,distortion)+(isIntra ? 0 : coefficient*coefficient*delayedIntra)
        #endif
        coder = coarse.coder; energies = coarse.energies
        var error = coarse.error
        var p = transient ? 2 : 4
        let reserve = lm > 0 && coder.tell+p+1 <= budget
        var current = 0, changed = 0
        var resolutions = [Int](repeating: 0,count: end)
        var selection = 0, wanted = [Int](repeating: transient ? 1 : 0,count: end)
        if allowWeak {
            if analysis.3 { wanted = .init(repeating: 1,count: end) }
            else { wanted = .init(repeating: 0,count: end); selection = transient ? 1 : 0 }
        } else if !isLFE && firstBand == 0 && complexity >= 2 && effectiveBytes >= 15*c {
            let active = min(geometry.effective,end)
            let path = spectral.resolution(spectrum[c == 1 ? 0 : analysis.2],geometry: geometry,end: active,lm: lm,
                                           transient: transient,estimate: analysis.1,capacity: effectiveBytes)
            selection = path.select
            wanted = path.bands + Array(repeating: path.bands[active-1],count: end-active)
        }
        for i in bands {
            if coder.tell+p <= budget-(reserve ? 1 : 0) {
                coder.encodeBit(wanted[i] != current,logProbability: p)
                current = wanted[i]; changed |= current
            }
            resolutions[i] = current
            p = transient ? 4 : 5
        }
        let base = lm*8+(transient ? 4 : 0), table = CELTModeTables.tfSelect
        if reserve && table[base+changed] != table[base+2+changed] { coder.encodeBit(selection == 1,logProbability: 1) }
        else { selection = 0 }
        for i in bands { resolutions[i] = table[base+2*selection+resolutions[i]] }
        if coder.tell+4 <= budget {
            if isLFE { allocationHistory.spread = .normal; prefilter.tapDecision = 0 }
            else { allocationHistory.chooseSpread(spectrum,complexity: complexity,capacity: capacity,geometry: geometry,bands: bands,lm: lm,transient: transient,weights: spectral.spreadWeight,prefilter: &prefilter,updatePitch: pitch != nil && !transient) }
            coder.encodeSymbol(allocationHistory.spread.rawValue,icdf: [25,23,2,0],bits: 5)
        }
        var caps = [Int](repeating: 0,count: end)
        var boosts = caps, logp = 6, available = budget*8
        for i in bands {
            caps[i] = ((geometry.caps[geometry.bands*(2*lm+c-1)+i]+64)*c*(edges[i+1]-edges[i])*m) >> 2
            let width = c*(edges[i+1]-edges[i])*m, quantum = min(8*width,max(48,width))
            var probability = logp, steps = 0
            while coder.tellFractional+8*probability < available && boosts[i] < caps[i] {
                let increase = steps < spectral.offsets[i]
                coder.encodeBit(increase,logProbability: probability)
                if !increase { break }
                steps += 1; boosts[i] += quantum; available -= quantum; probability = 1
            }
            if steps > 0 { logp = max(2,logp-1) }
        }
        let equivalentRate = min(frameCapacity*8*frameRate,customBitrate ?? celtRate ?? Int.max)-(40*c+20)*(frameRate-50)
        if c == 2 { allocationHistory.chooseIntensity(equivalentRate: equivalentRate,bands: bands) }
        let dual = allocationHistory.dualStereo(spectrum,geometry: geometry,lm: lm)
        var trim = 5
        if coder.tellFractional+48 <= available {
            trim = isLFE ? 5 : allocationHistory.trim(spectrum,logEnergy: target,bands: bands,geometry: geometry,equivalentRate: equivalentRate,lm: lm,tfEstimate: analysis.1,toneSlope: spectralInfo?.slope,surround: surround?.trim ?? 0)
            coder.encodeSymbol(trim,icdf: [126,124,119,109,87,41,19,9,4,2,0],bits: 7)
        }
        if let vbrRate {
            let tell = coder.tellFractional, boost = budget*8-available
            var minimum = (tell+boost+63)/64+2
            var target: Int
            if firstBand == 0 {
                let current = prefilter.previous
                let jump = Float(current.period) > 1.26*Float(previousPitch.period) || Float(current.period) < 0.79*Float(previousPitch.period)
                let pitched = max(previousPitch.gain,current.gain) > 0.4 && (spectralInfo?.tone ?? 1) > 0.3
                target = vbr.target(rate: vbrRate,equivalent: equivalentRate,lm: lm,channels: c,geometry: geometry,
                                    allocation: allocationHistory,constrained: constrained,boost: spectral.totalBoost,
                                    depth: spectral.maximumDepth,transient: analysis.1,temporal: temporal,pitchChanged: jump && pitched,analysis: spectralInfo,surround: surround?.depth,isLFE: isLFE)
            } else {
                let quantOffset = useSpeechInfo ? (voiced ? [32,100] : [100,240])[speech.previousMidOffset] : 0
                target = max(0,vbrRate-(9*c+4)*8)
                if constrained { target += (-vbr.drift) >> (geometry.maxLM-lm) }
                if quantOffset < 100 { target += 96 >> (3-lm) }
                if quantOffset > 100 { target -= 144 >> (3-lm) }
                #if FixedPoint
                let estimate = Int((analysis.1*16384).rounded())
                target += ((estimate-4096)*400) >> 14
                if estimate > 11469 { target = max(target,400) }
                #else
                target += Int((analysis.1-0.25)*400)
                if analysis.1 > 0.7 { target = max(target,400) }
                #endif
                minimum = max(minimum,(initialTell+37*8+boost+63)/64)
            }
            let bytes = vbr.bytes(target: target+tell,rate: vbrRate,minimum: minimum,maximum: min(capacity,1275 >> (3-lm)),
                                  lmDiff: geometry.maxLM-lm,constrained: constrained,silent: silent)
            coder.shrink(to: bytes)
            budget = bytes*8
        }
        let bitsAvailable = budget*8-coder.tellFractional-1
        let anti = transient && lm >= 2 && bitsAvailable >= 8*(lm+2) ? 8 : 0
        var signalBandwidth = end-1
        if let detected = frameAnalysis?.bandwidth {
            let minimum: Int
            if equivalentRate < 32000*c { minimum = 13 }
            else if equivalentRate < 48000*c { minimum = 16 }
            else if equivalentRate < 60000*c { minimum = 18 }
            else if equivalentRate < 80000*c { minimum = 19 }
            else { minimum = 20 }
            signalBandwidth = max(detected,minimum)
        }
        let allocation = CELTAllocation(bands: bands,channels: c,lm: lm,boosts: boosts,caps: caps,
                                         trim: trim,budget: bitsAvailable-anti,decoder: &coder,geometry: geometry,
                                         encoder: allocationHistory,dualStereo: dual,signalBandwidth: isLFE ? 1 : signalBandwidth)
        allocationHistory.intensity = allocation.intensity
        allocationHistory.update(coded: allocation.coded)
        for i in bands where allocation.fine[i] > 0 {
            let bits = allocation.fine[i], levels = 1 << bits
            for ch in 0..<c {
                let k = ch*geometry.bands+i, q = max(0,min(levels-1,Int(floor((error[k]+0.5)*Float(levels)))))
                coder.encodeBits(UInt32(q),count: bits)
                let adjustment = (Float(q)+0.5)/Float(levels)-0.5
                energies[k] += adjustment; error[k] -= adjustment
            }
        }
        var encoder = BandEncoder(coder: coder), balance = allocation.balance
        encoder.geometry = geometry; encoder.spread = allocationHistory.spread
        encoder.stereoSearch = c == 2 && complexity >= 8 && !allocation.dual
        encoder.seed = celtRange
        var folding = encoder.stereoSearch ? BandFolding(channels: 1,samples: n,bands: end) : nil
        encoder.disableInversion = phaseInversionDisabled
        for i in bands {
            let tell = encoder.coder.tellFractional
            if i != firstBand { balance -= tell }
            encoder.avoidSplitNoise = transient && i == firstBand
            encoder.band = i; encoder.remaining = budget*8-anti-tell-1
            let extra = i < allocation.coded ? balance/min(3,allocation.coded-i) : 0
            let bits = i < allocation.coded ? max(0,min(16383,encoder.remaining+1,allocation.pulses[i]+extra)) : 0
            let range = edges[i]*m..<edges[i+1]*m
            encoder.resolution = resolutions[i]
            let left = Array(spectrum[0][range])
            if c == 1 { encoder.monoBand(left,bits: bits,lm: lm,blocks: blocks) }
            else {
                let right = Array(spectrum[1][range])
                if allocation.dual && i < allocation.intensity {
                    encoder.monoBand(left,bits: bits/2,lm: lm,blocks: blocks)
                    encoder.monoBand(right,bits: bits/2,lm: lm,blocks: blocks)
                } else {
                    let source = folding?.source(band: i,first: firstBand,edges: edges,m: m,blocks: blocks,
                                                 spread: encoder.spread,resolution: resolutions[i],dual: false,bits: bits)
                    let low = source?.index.flatMap { index in folding.map { Array($0.normalized[0][index..<index+range.count]) } }
                    if let result = encoder.stereo(left,right,bits: bits,lm: lm,blocks: blocks,intensity: i >= allocation.intensity,
                                                   amplitudes: (amplitudes[i],amplitudes[geometry.bands+i]),low: low,fill: source?.fill[0] ?? 0) {
                        folding?.write(result.samples,at: range.lowerBound,band: i,channel: 0,mask: result.mask)
                    }
                }
            }
            balance += allocation.pulses[i]+tell
        }
        coder = encoder.coder
        if anti > 0 { coder.encodeBits(consecutiveTransients < 2 ? 1 : 0,count: 1) }
        consecutiveTransients = transient || !canSignalTransient ? min(2,consecutiveTransients+1) : 0
        var left = budget-coder.tell
        for priority in 0...1 {
            for i in bands where left >= c && allocation.fine[i] < 8 && allocation.priority[i] == priority {
                for ch in 0..<c {
                    let k = ch*geometry.bands+i, bit = error[k] < 0 ? 0 : 1
                    coder.encodeBits(UInt32(bit),count: 1)
                    let adjust = (Float(bit)-0.5)/Float(2 << allocation.fine[i])
                    energies[k] += adjust; error[k] -= adjust
                    left -= 1
                }
            }
        }
        energyError = Array(repeating: 0,count: energies.count)
        #if FixedPoint
        // The release bounds a Q10 residual with QCONST16(0.5, 15).
        let errorLimit: Float = 16
        #else
        let errorLimit: Float = 0.5
        #endif
        for ch in 0..<c {
            for band in bands {
                let k = ch*geometry.bands+band
                energyError[k] = max(-errorLimit,min(errorLimit,error[k]))
            }
        }
        if silent {
            for ch in 0..<c {
                for band in 0..<geometry.bands {
                    energies[ch*geometry.bands+band] = bands.contains(band) ? -28 : 0
                }
            }
        }
        if channels == 2 && c == 1 {
            for band in 0..<geometry.bands { energies[geometry.bands+band] = energies[band] }
        }
        finalRange = coder.range; celtRange = finalRange
        coder.finish()
        guard !coder.failed else { throw OpusError.internalError }
        return coder.buffer
    }
}

extension OpusEncoder {
    private var allocationWords: [UInt32] {
        [allocationHistory.intensity,allocationHistory.previousCoded,allocationHistory.tonalAverage,allocationHistory.spread.rawValue].map(UInt32.init)
    }
    private mutating func restoreAllocation(_ words: UnsafePointer<UInt32>) {
        allocationHistory.intensity = Int(words[0]); allocationHistory.previousCoded = Int(words[1])
        allocationHistory.tonalAverage = Int(words[2]); allocationHistory.spread = CELTSpread(rawValue: Int(words[3])) ?? .normal
    }

    @_spi(CCompatibility) public static var storageWords: Int {
        let analysisWords = 24+3*SILKFrameEncoder.Redundancy.storageWords+2*(SILKAnalysisBuffer.capacity+2+17+1+SILKNoiseQuantizer.storageWords+4)+7
        #if DRED
        return analysisWords+SILKStereoAnalysis.storageWords+1+TonalityAnalysis.storageWords+1+(2*(SILKResampler.encoderStorageWords+SILKVoiceActivity.storageWords)+13)+CELTPrefilter.storageWords+27+84+240+2+2+960+1+1+RedundancyEncoder.storageWords
        #else
        return analysisWords+SILKStereoAnalysis.storageWords+1+TonalityAnalysis.storageWords+1+(2*(SILKResampler.encoderStorageWords+SILKVoiceActivity.storageWords)+13)+CELTPrefilter.storageWords+27+84+240+2+2+960+1
        #endif
    }

    @_spi(CCompatibility) public func save(to words: UnsafeMutablePointer<UInt32>) {
        var data = [UInt32(sampleRate),UInt32(channels),UInt32(bitrate),finalRange,UInt32(expectedLossPercent),UInt32(application.rawValue)]
        data += [inBandFEC ? 1 : 0,variableBitrate ? 1 : 0,constrainedVariableBitrate ? 1 : 0,vbr.average.bitPattern]
        let mode: UInt32
        switch forcedMode { case .silk: mode = 1; case .hybrid: mode = 2; case .celt: mode = 3; case nil: mode = 0 }
        let rate: Int32
        switch rateControl { case .automatic: rate = -1000; case .maximum: rate = -1; case .bitsPerSecond(let n): rate = Int32(n) }
        data += [UInt32(fec.rawValue),UInt32(bitPattern: signal.rawValue),UInt32(maximumBandwidth.rawValue),
                 UInt32(requestedBandwidth?.rawValue ?? 0),UInt32(bandwidth.rawValue),UInt32(forcedChannels ?? 0),
                 mode | UInt32(complexity << 8),UInt32(lastFrameSize),UInt32(bitPattern: rate)]
        let flags = (discontinuousTransmission ? 1 : 0) | (predictionDisabled ? 2 : 0) | (phaseInversionDisabled ? 4 : 0) | (preparedForCELT ? 8 : 0) | (downmixPending ? 16 : 0)
        data += [UInt32(flags | (celtPredictionDisabled ? 64 : 0) | (isLFE ? 128 : 0) | (lsbDepth << 8) | (Int(frameDuration.rawValue-5000) << 16)),UInt32(quietDuration)]
        data += allocationWords
        data += [delayedIntra.bitPattern, UInt32(consecutiveTransients)]
        for a in [energyError,energies] { data += a.map(\.bitPattern) }
        for channel in overlap { data += channel.map(CELTGeometry.signalWord) }
        data += emphasis.words
        data += prefilter.archive()
        data += [UInt32(speech.internalRate),UInt32(speech.inputChannels),UInt32(lastCodedHeader.map { Int($0.toc)+1 } ?? 0)]
        for sampler in speech.resamplers { data += sampler.encoderState() }
        for detector in speech.activity { data += detector.state() }
        data += stereoWidth.words
        data.append(UInt32(automaticBandwidth?.rawValue ?? 0))
        data += [UInt32(highpassFrequency),UInt32(speech.highpassTarget),UInt32(speech.previousLowBandQuality)]
        data += highpass.words
        data += [celtFade.previousGain.bitPattern, UInt32(celtFade.previousWidth)]
        data += speech.stereo.words
        data.append(UInt32(speech.previousActivity))
        for quantizer in speech.quantizers { data += quantizer.archive }
        for buffer in speech.analysisBuffers {
            data += buffer.samples.map(\.bitPattern)
            data.append(UInt32(buffer.lastDuration))
        }
        for frequencies in speech.frequencies {
            data.append(UInt32(frequencies.count))
            data += frequencies.map(UInt32.init)
            data += repeatElement(0, count: 16-frequencies.count)
        }
        data += speech.smoothedTilt.map(\.bitPattern)
        for pitch in speech.pitchHistory {
            data += [UInt32(pitch.lag),UInt32(pitch.logGain),pitch.correlation.bitPattern,pitch.harmonic.bitPattern]
        }
        data += speech.frameSeeds.map(UInt32.init)
        data.append(UInt32(speech.excessBits))
        data.append(UInt32(speech.previousMidOffset << 1) | (speech.previousMidOnly ? 1 : 0))
        data += speech.gainIndex.map(UInt32.init)
        data += inputHistory.map(\.bitPattern)
        data += repeatElement(0,count: 960-inputHistory.count)
        data.append(speech.hasEncodedFrame ? 1 : 0)
        #if DRED
        // A disabled encoder can still hold recurrent state from earlier packets.
        data.append(redundancyDuration == 0 && redundancy != nil ? UInt32.max : UInt32(redundancyDuration))
        if var redundancy {
            var archive = SpeechStateArchive()
            redundancy.archive(&archive); data += archive.output
        }
        #endif
        data += [peakSignalEnergy.bitPattern, useSpeechDTX ? 1 : 0, UInt32(speech.quietFrames[0]), UInt32(speech.quietFrames[1])]
        data.append(pendingSpeechSwitch ? 1 : (speechCanSwitch ? 2 : 0))
        for filter in speech.bandwidthFilters {
            data += ([filter.position,filter.direction]+filter.memory).map { UInt32(bitPattern: Int32($0)) }
        }
        data += [celtRange,overlapPeak.bitPattern]
        data += [speech.fecEnabled ? 1 : 0,UInt32(speech.fecBits),speech.switchAllowed ? 1 : 0,UInt32(speech.timeSinceSwitchAllowed)]
        data.append(UInt32(speech.pendingFEC.count))
        for pending in speech.pendingFEC { data += pending.words }
        data += [UInt32(bitPattern: Int32(vbr.reservoir)),UInt32(bitPattern: Int32(vbr.drift)),UInt32(vbr.frames),allocationHistory.stereoSaving.bitPattern]
        data.append(tonality == nil ? 0 : 1)
        if let tonality { data += tonality.save() }
        words.update(from: data,count: data.count)
    }

    @_spi(CCompatibility) public init(restoring words: UnsafePointer<UInt32>) throws {
        guard let application = OpusApplication(rawValue: Int32(truncatingIfNeeded: words[5])) else { throw OpusError.badArgument }
        try self.init(sampleRate: Int(words[0]),channels: Int(words[1]),bitrate: Int(words[2]),application: application)
        finalRange = words[3]
        expectedLossPercent = Int(words[4])
        inBandFEC = words[6] != 0; variableBitrate = words[7] != 0
        constrainedVariableBitrate = words[8] != 0; vbr.average = Float(bitPattern: words[9])
        fec = OpusFEC(rawValue: Int32(words[10])) ?? .off
        signal = OpusSignal(rawValue: Int32(bitPattern: words[11])) ?? .automatic
        maximumBandwidth = OpusBandwidth(rawValue: Int32(words[12])) ?? .full
        requestedBandwidth = OpusBandwidth(rawValue: Int32(words[13]))
        bandwidth = OpusBandwidth(rawValue: Int32(words[14])) ?? .full
        forcedChannels = words[15] == 0 ? nil : Int(words[15])
        forcedMode = [nil,OpusMode.silk,.hybrid,.celt][Int(words[16]&3)]
        complexity = Int(words[16] >> 8); lastFrameSize = Int(words[17])
        let rate = Int32(bitPattern: words[18])
        rateControl = rate == -1000 ? .automatic : (rate == -1 ? .maximum : .bitsPerSecond(Int(rate)))
        bitrate = effectiveBitrate(frames: lastFrameSize, bytes: 1276)
        discontinuousTransmission = words[19]&1 != 0; predictionDisabled = words[19]&2 != 0
        isLFE = words[19]&128 != 0; phaseInversionDisabled = words[19]&4 != 0; lsbDepth = Int((words[19] >> 8)&255)
        frameDuration = OpusFrameDuration(rawValue: Int32(words[19] >> 16)+5000) ?? .argument
        celtPredictionDisabled = words[19]&64 != 0
        preparedForCELT = words[19]&8 != 0
        downmixPending = words[19]&16 != 0
        quietDuration = Int(words[20]); restoreAllocation(words+21)
        delayedIntra = Float(bitPattern: words[25])
        consecutiveTransients = Int(words[26])
        var cursor = 27
        func floats(_ count: Int) -> [Float] {
            defer { cursor += count }
            return UnsafeBufferPointer(start: words+cursor,count: count).map(Float.init(bitPattern:))
        }
        energyError = floats(42); energies = floats(42)
        overlap = (0..<2).map { _ in
            defer { cursor += 120 }
            return UnsafeBufferPointer(start: words+cursor,count: 120).map(CELTGeometry.storedSignal)
        }
        emphasis = CELTEmphasis(restoring: words+cursor); cursor += 2
        prefilter = CELTPrefilter(words+cursor); cursor += CELTPrefilter.storageWords
        speech.internalRate = Int(words[cursor]); speech.inputChannels = Int(words[cursor+1])
        lastCodedHeader = words[cursor+2] == 0 ? nil : PacketHeader(toc: UInt8(words[cursor+2]-1))
        cursor += 3
        for channel in speech.resamplers.indices {
            speech.resamplers[channel].restoreEncoderState(words+cursor)
            cursor += SILKResampler.encoderStorageWords
        }
        for channel in speech.activity.indices {
            speech.activity[channel].restore(words+cursor)
            cursor += SILKVoiceActivity.storageWords
        }
        stereoWidth = StereoWidth(restoring: words+cursor)
        cursor += 5
        automaticBandwidth = OpusBandwidth(rawValue: Int32(words[cursor]))
        cursor += 1
        highpassFrequency = Int(words[cursor]); speech.highpassTarget = Int(words[cursor+1])
        speech.previousLowBandQuality = Int(words[cursor+2]); cursor += 3
        highpass = EncoderInputFilter(restoring: words+cursor); cursor += 4
        celtFade = CELTInputFade(previousGain: Float(bitPattern: words[cursor]), previousWidth: Int(words[cursor+1]))
        cursor += 2
        speech.stereo = SILKStereoAnalysis(restoring: words+cursor)
        cursor += SILKStereoAnalysis.storageWords
        speech.previousActivity = Int(words[cursor])
        cursor += 1
        for ch in speech.quantizers.indices {
            speech.quantizers[ch] = SILKNoiseQuantizer(restoring: words+cursor)
            cursor += SILKNoiseQuantizer.storageWords
        }
        for ch in speech.analysisBuffers.indices {
            speech.analysisBuffers[ch].samples = floats(SILKAnalysisBuffer.capacity)
            speech.analysisBuffers[ch].lastDuration = Int(words[cursor])
            cursor += 1
        }
        for ch in speech.frequencies.indices {
            let count = Int(words[cursor])
            speech.frequencies[ch] = (0..<count).map { Int(words[cursor+1+$0]) }
            cursor += 17
        }
        speech.smoothedTilt = floats(2)
        for i in speech.pitchHistory.indices {
            speech.pitchHistory[i] = .init(lag: Int(words[cursor]), logGain: Int(words[cursor+1]),
                                           correlation: Float(bitPattern: words[cursor+2]), harmonic: Float(bitPattern: words[cursor+3]))
            cursor += 4
        }
        speech.frameSeeds = [Int(words[cursor]),Int(words[cursor+1])]
        speech.excessBits = Int(words[cursor+2])
        speech.previousMidOnly = words[cursor+3]&1 != 0
        speech.previousMidOffset = Int(words[cursor+3] >> 1)
        cursor += 4
        speech.gainIndex = [Int(words[cursor]),Int(words[cursor+1])]; cursor += 2
        inputHistory = Array(floats(960).prefix(inputHistory.count))
        speech.hasEncodedFrame = words[cursor] != 0; cursor += 1
        #if DRED
        let duration = words[cursor]
        redundancyDuration = duration == UInt32.max ? 0 : Int(duration)
        guard (0...104).contains(redundancyDuration) else { throw OpusError.badArgument }
        if duration != 0 {
            if redundancy == nil { redundancy = try RedundancyEncoder.initial.get() }
            var ar = SpeechStateArchive(reading: .init(start: words+cursor+1,count: RedundancyEncoder.storageWords))
            redundancy!.archive(&ar)
            cursor += RedundancyEncoder.storageWords
        } else {
            redundancy = nil
        }
        cursor += 1
        #endif
        peakSignalEnergy = Float(bitPattern: words[cursor]); useSpeechDTX = words[cursor+1] != 0
        speech.quietFrames = [Int(words[cursor+2]), Int(words[cursor+3])]; cursor += 4
        pendingSpeechSwitch = words[cursor] == 1; speechCanSwitch = words[cursor] != 0; cursor += 1
        for ch in 0..<2 {
            let v = (0..<4).map { Int(Int32(bitPattern: words[cursor+$0])) }
            speech.bandwidthFilters[ch] = SILKBandwidthTransition(position: v[0],direction: v[1],memory: [v[2],v[3]])
            cursor += 4
        }
        celtRange = words[cursor]; overlapPeak = Float(bitPattern: words[cursor+1]); cursor += 2
        speech.fecEnabled = words[cursor] != 0; speech.fecBits = Int(words[cursor+1])
        speech.switchAllowed = words[cursor+2] != 0; speech.timeSinceSwitchAllowed = Int(words[cursor+3]); cursor += 4
        let pendingCount = Int(words[cursor]); cursor += 1
        for _ in 0..<pendingCount {
            speech.pendingFEC.append(.init(words+cursor))
            cursor += SILKFrameEncoder.Redundancy.storageWords
        }
        vbr.reservoir = Int(Int32(bitPattern: words[cursor])); vbr.drift = Int(Int32(bitPattern: words[cursor+1]))
        vbr.frames = Int(words[cursor+2]); allocationHistory.stereoSaving = Float(bitPattern: words[cursor+3]); cursor += 4
        if words[cursor] != 0 { tonality = TonalityAnalysis(restoring: words+cursor+1) }
    }
}

#if CustomModes
extension OpusEncoder {
    init(custom geometry: CELTGeometry, channels: Int) throws {
        guard (1...2).contains(channels) else { throw OpusError.badArgument }
        self.geometry = geometry
        complexity = 5
        constrainedVariableBitrate = true
        sampleRate = geometry.rate; self.channels = channels; bitrate = 64000
        application = .restrictedLowDelay; rateControl = .bitsPerSecond(bitrate); inputHistory = []
        energyError = .init(repeating: 0,count: 2*geometry.bands)
        energies = .init(repeating: 0,count: 2*geometry.bands)
        overlap = .init(repeating: .init(repeating: 0,count: geometry.window.count),count: 2)
    }

    mutating func resetCustomState() {
        resetCELT()
        finalRange = 0
    }

    func customState() -> [UInt32] {
        var words = [finalRange, delayedIntra.bitPattern, UInt32(consecutiveTransients)]
        words += allocationWords
        for values in [energyError, energies] {
            words += values.map(\.bitPattern)
        }
        for channel in overlap { words += channel.map(CELTGeometry.signalWord) }
        words += emphasis.words
        words.append(overlapPeak.bitPattern)
        words += prefilter.archive()
        words += [vbr.average.bitPattern,UInt32(truncatingIfNeeded: vbr.reservoir),UInt32(truncatingIfNeeded: vbr.drift),
                  UInt32(vbr.frames),allocationHistory.stereoSaving.bitPattern,UInt32(complexity),UInt32(lsbDepth),
                  UInt32(expectedLossPercent),phaseInversionDisabled ? 1 : 0,variableBitrate ? 1 : 0,
                  constrainedVariableBitrate ? 1 : 0]
        return words
    }

    mutating func restoreCustom(_ words: UnsafeBufferPointer<UInt32>) {
        finalRange = words[0]; celtRange = finalRange
        delayedIntra = Float(bitPattern: words[1])
        consecutiveTransients = Int(words[2])
        restoreAllocation(words.baseAddress!+3)
        var offset = 7
        func read(_ n: Int) -> [Float] {
            defer { offset += n }
            return words[offset..<offset+n].map(Float.init(bitPattern:))
        }
        energyError = read(2*geometry.bands)
        energies = read(2*geometry.bands)
        let overlapCount = geometry.window.count
        overlap = (0..<2).map { _ in
            defer { offset += overlapCount }
            return words[offset..<offset+overlapCount].map(CELTGeometry.storedSignal)
        }
        emphasis = CELTEmphasis(restoring: words.baseAddress!+offset); offset += 2
        overlapPeak = Float(bitPattern: words[offset])
        prefilter = CELTPrefilter(words.baseAddress!+offset+1)
        offset += 1+CELTPrefilter.storageWords
        vbr.average = Float(bitPattern: words[offset])
        vbr.reservoir = Int(Int32(bitPattern: words[offset+1]))
        vbr.drift = Int(Int32(bitPattern: words[offset+2]))
        vbr.frames = Int(words[offset+3])
        allocationHistory.stereoSaving = Float(bitPattern: words[offset+4])
        complexity = Int(words[offset+5]); lsbDepth = Int(words[offset+6]); expectedLossPercent = Int(words[offset+7])
        phaseInversionDisabled = words[offset+8] != 0
        variableBitrate = words[offset+9] != 0; constrainedVariableBitrate = words[offset+10] != 0
    }
}
#endif
