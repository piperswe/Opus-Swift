// Channel routing and bitrate allocation derived from src/opus_multistream_encoder.c.
// Copyright 2012 Xiph.Org Foundation and contributors. See LICENSE.

/// Input channel order and the arrangement of coupled and uncoupled Opus streams.
public struct OpusChannelLayout: Equatable, Sendable {
    public let streams: Int
    public let coupledStreams: Int
    public let mapping: [UInt8]
    fileprivate var lfe: Int?
    fileprivate var ambisonics = false
    fileprivate var surround = false

    public init(streams: Int, coupledStreams: Int, mapping: [UInt8]) throws {
        guard (1...255).contains(streams), (0...streams).contains(coupledStreams),
              streams + coupledStreams <= 255, (1...255).contains(mapping.count)
        else { throw OpusError.badArgument }
        let coded = Set((0..<streams + coupledStreams).map(UInt8.init))
        guard Set(mapping.filter { $0 != 255 }) == coded else { throw OpusError.badArgument }
        self.streams = streams
        self.coupledStreams = coupledStreams
        self.mapping = mapping
    }

    public init(channels: Int, mappingFamily: Int) throws {
        guard (1...255).contains(channels) else { throw OpusError.badArgument }
        switch (mappingFamily, channels) {
        case (0, 1...2), (1, 1...8):
            let maps: [[UInt8]] = [
                [0], [0,1], [0,2,1], [0,1,2,3], [0,4,1,2,3],
                [0,4,1,2,3,5], [0,4,1,2,3,5,6], [0,6,1,2,3,4,5,7],
            ]
            let coupled = [0,1,1,2,2,2,3,3][channels-1]
            try self.init(streams: channels-coupled, coupledStreams: coupled, mapping: maps[channels-1])
            surround = mappingFamily == 1 && channels > 2
            if channels >= 6 { lfe = streams-1 }
        case (255, _):
            try self.init(streams: channels, coupledStreams: 0, mapping: (0..<channels).map(UInt8.init))
        case (2, _):
            let root = Int(Double(channels).squareRoot())
            let acn = root * root
            guard channels <= 227, channels == acn || channels == acn+2 else { throw OpusError.badArgument }
            let coupled = (channels-acn)/2
            let map = Array((2*coupled)..<channels) + Array(0..<2*coupled)
            try self.init(streams: acn+coupled, coupledStreams: coupled, mapping: map.map(UInt8.init))
            ambisonics = true
        default:
            throw OpusError.unimplemented
        }
    }
}

/// Encodes independent mono and coupled stereo streams into a single Opus multistream packet.
public struct MultistreamEncoder: Sendable {
    public let sampleRate: Int
    public let layout: OpusChannelLayout
    public private(set) var bitrate: Int
    public private(set) var rateControl: OpusRateControl
    public var variableBitrate: Bool {
        get { encoders[0].variableBitrate }
        set { for i in encoders.indices { encoders[i].variableBitrate = newValue } }
    }
    public var constrainedVariableBitrate: Bool {
        get { encoders[0].constrainedVariableBitrate }
        set { for i in encoders.indices { encoders[i].constrainedVariableBitrate = newValue } }
    }
    public var finalRange: UInt32 { encoders.reduce(0) { $0 ^ $1.finalRange } }
    private var encoders: [OpusEncoder]
    private let sourceChannels: [Int]
    private var analysis: SurroundAnalysis?

    public init(sampleRate: Int, layout: OpusChannelLayout, bitrate: Int, application: OpusApplication = .restrictedLowDelay) throws {
        guard bitrate > 0 else { throw OpusError.badArgument }
        self.layout = layout
        self.sampleRate = sampleRate
        self.bitrate = min(300000*layout.mapping.count,max(500*layout.mapping.count,bitrate))
        rateControl = .bitsPerSecond(self.bitrate)
        analysis = layout.surround ? SurroundAnalysis(channels: layout.mapping.count) : nil
        self.sourceChannels = (0..<layout.streams+layout.coupledStreams).map { layout.mapping.firstIndex(of: UInt8($0))! }
        encoders = try (0..<layout.streams).map { try OpusEncoder(sampleRate: sampleRate, channels: $0 < layout.coupledStreams ? 2 : 1, application: application) }
    }

    public mutating func reset() {
        for i in encoders.indices { encoders[i].reset() }
        if layout.surround { analysis = SurroundAnalysis(channels: layout.mapping.count) }
    }

    public mutating func setBitrate(_ value: Int) throws {
        guard value > 0 else { throw OpusError.badArgument }
        bitrate = min(300000*layout.mapping.count,max(500*layout.mapping.count,value))
        rateControl = .bitsPerSecond(bitrate)
    }

    public mutating func setRateControl(_ value: OpusRateControl) throws {
        if case .bitsPerSecond(let bps) = value { try setBitrate(bps); return }
        rateControl = value
        bitrate = effectiveRate(frameSize: sampleRate/50)
    }

    private func effectiveRate(frameSize: Int) -> Int {
        let coded = layout.streams+layout.coupledStreams, lfe = layout.lfe == nil ? 0 : 1
        switch rateControl {
        case .bitsPerSecond(let bps): return bps
        case .automatic:
            if layout.ambisonics { return coded*(sampleRate+60*sampleRate/frameSize)+15000*layout.streams }
            return (coded-lfe)*(40*max(50,sampleRate/frameSize)+sampleRate+10000)+8000*lfe
        case .maximum: return layout.ambisonics ? 320000*coded : (coded-lfe)*300000+lfe*128000
        }
    }

    private func rates(frameSize: Int) -> [Int] {
        let streams = layout.streams, coupled = layout.coupledStreams, bitrate = effectiveRate(frameSize: frameSize)
        if layout.ambisonics { return Array(repeating: bitrate/streams, count: streams) }
        let lfe = layout.lfe == nil ? 0 : 1
        let uncoupled = streams-coupled-lfe
        let normal = 2*coupled+uncoupled
        let frequency = max(50, sampleRate/frameSize)
        let channelOffset = 40*frequency
        let lfeOffset = min(bitrate/20, 3000) + 15*frequency
        let extra = bitrate-channelOffset*normal-lfeOffset*lfe
        let streamOffset = min(20000, max(0, extra/normal/2))
        let channelRate = 256*(extra-streamOffset*(coupled+uncoupled))/(256*uncoupled+512*coupled+32*lfe)
        return (0..<streams).map { stream in
            if stream < coupled { return 2*channelOffset + max(0, streamOffset+2*channelRate) }
            if stream == layout.lfe { return max(0, lfeOffset+(channelRate >> 3)) }
            return channelOffset + max(0, streamOffset+channelRate)
        }
    }

    public mutating func encode(_ pcm: UnsafeBufferPointer<Float>, into output: UnsafeMutableBufferPointer<UInt8>) throws -> Int {
        let packet = try encode(Array(pcm),maximumBytes: output.count)
        _ = output.update(from: packet)
        return packet.count
    }

    public mutating func encode(_ pcm: UnsafeBufferPointer<Int16>, into output: UnsafeMutableBufferPointer<UInt8>) throws -> Int {
        let packet = try encode(Array(pcm),maximumBytes: output.count)
        _ = output.update(from: packet)
        return packet.count
    }

    public mutating func encode(_ pcm: [Int16], maximumBytes: Int = .max) throws -> [UInt8] {
        try encode(pcm.map { Float($0)/32768 }, maximumBytes: maximumBytes, precision: 16)
    }

    public mutating func encode(_ pcm: [Float], maximumBytes: Int = .max) throws -> [UInt8] {
        try encode(pcm,maximumBytes: maximumBytes,precision: 24)
    }

    mutating func encode(_ pcm: [Float], maximumBytes: Int, precision: Int, analysisPCM: [Float]? = nil) throws -> [UInt8] {
        let channels = layout.mapping.count, frameSize = pcm.count/channels
        let longHeader = frameSize == sampleRate/10
        let smallest = 2*layout.streams-1 + (longHeader ? layout.streams : 0)
        guard [sampleRate/400,sampleRate/200,sampleRate/100,sampleRate/50,sampleRate/25,3*sampleRate/50,4*sampleRate/50,sampleRate/10,6*sampleRate/50].contains(frameSize),
              pcm.count == frameSize*channels, pcm.allSatisfy(\.isFinite) else { throw OpusError.badArgument }
        guard maximumBytes >= smallest else { throw OpusError.bufferTooSmall }
        let frameLimit = (1276*max(1,frameSize/(sampleRate/50))+16)*layout.streams
        let bitrate = effectiveRate(frameSize: frameSize)
        let availableRate = variableBitrate || rateControl == .maximum ? frameLimit : max(smallest,bitrate*frameSize/(8*sampleRate))
        let capacity = min(maximumBytes,availableRate)
        let rates = rates(frameSize: frameSize)
        var next = encoders, result = [UInt8](), coded = 0
        var updatedAnalysis = analysis
        let masks = updatedAnalysis?.measure(pcm,rate: sampleRate)
        for stream in next.indices {
            let width = next[stream].channels
            let remaining = next.count-stream-1
            var available = capacity-result.count-max(0,2*remaining-1)
            if longHeader { available -= remaining }
            if remaining > 0 { available -= available > 253 ? 2 : 1 }
            let target = remaining == 0 && !variableBitrate ? available*(8*sampleRate/frameSize) : rates[stream]
            try next[stream].setBitrate(max(500,target))
            if let masks {
                // Upstream uses the configured bitrate, including the AUTO and MAX sentinels.
                let requested: Int
                switch rateControl {
                case .automatic: requested = -1000
                case .maximum: requested = -1
                case .bitsPerSecond(let value): requested = value
                }
                let equivalent = requested-60*max(0,sampleRate/frameSize-50)*channels
                let bandwidth: OpusBandwidth = equivalent > 10000*channels ? .full : (equivalent > 7000*channels ? .superwide : (equivalent > 5000*channels ? .wide : .narrow))
                next[stream].requestedBandwidth = bandwidth
                next[stream].isLFE = stream == layout.lfe
                if width == 2 {
                    next[stream].forcedMode = .celt
                    try next[stream].setForcedChannels(2)
                }
                next[stream].surroundEnergy = (coded..<coded+width).flatMap { masks[sourceChannels[$0]] }
            } else if layout.ambisonics {
                next[stream].forcedMode = .celt
            }
            var input = [Float](), analysisInput = [Float]()
            if analysisPCM != nil { analysisInput.reserveCapacity(frameSize*width) }
            input.reserveCapacity(frameSize*width)
            for frame in 0..<frameSize {
                for ch in coded..<coded+width {
                    let sample = frame*channels+sourceChannels[ch]
                    input.append(pcm[sample])
                    if let analysisPCM { analysisInput.append(analysisPCM[sample]) }
                }
            }
            var repacketizer = Repacketizer()
            try repacketizer.append(next[stream].encode(input, maximumBytes: available,precision: min(precision,next[stream].lsbDepth),
                                                      analysisPCM: analysisPCM == nil ? nil : analysisInput))
            result += try repacketizer.packet(paddedTo: remaining == 0 && !variableBitrate ? available : nil, selfDelimited: remaining > 0)
            next[stream].surroundEnergy = nil
            coded += width
        }
        encoders = next
        analysis = updatedAnalysis
        return result
    }
}

// Embed all subencoder states inline so that a C memcpy is an independent snapshot.
extension MultistreamEncoder {
    @_spi(CCompatibility) public static func encoderOffset(_ index: Int) -> Int {
        8 + 255 + index*OpusEncoder.storageWords
    }

    @_spi(CCompatibility) public func save(to words: UnsafeMutablePointer<UInt32>) {
        words[0] = UInt32(sampleRate)
        words[1] = UInt32(layout.mapping.count)
        words[2] = UInt32(layout.streams)
        words[3] = UInt32(layout.coupledStreams)
        words[4] = UInt32(bitrate)
        words[5] = UInt32(layout.lfe.map { $0+1 } ?? 0)
        words[6] = layout.ambisonics ? 1 : (layout.surround ? 2 : 0)
        switch rateControl {
        case .bitsPerSecond: words[7] = 0
        case .automatic: words[7] = 1
        case .maximum: words[7] = 2
        }
        for i in layout.mapping.indices { words[8+i] = UInt32(layout.mapping[i]) }
        for i in encoders.indices { encoders[i].save(to: words+Self.encoderOffset(i)) }
        if let analysis {
            let samples = analysis.overlap.flatMap { $0 } + analysis.emphasis
            (words+Self.encoderOffset(encoders.count)).update(from: samples.map(CELTGeometry.signalWord),count: samples.count)
        }
    }

    @_spi(CCompatibility) public init(restoring words: UnsafePointer<UInt32>) throws {
        let mapping = UnsafeBufferPointer(start: words+8, count: Int(words[1])).map(UInt8.init)
        var layout = try OpusChannelLayout(streams: Int(words[2]), coupledStreams: Int(words[3]), mapping: mapping)
        layout.lfe = words[5] == 0 ? nil : Int(words[5])-1
        layout.ambisonics = words[6] == 1
        layout.surround = words[6] == 2
        try self.init(sampleRate: Int(words[0]), layout: layout, bitrate: Int(words[4]))
        if layout.surround {
            let base = words+Self.encoderOffset(layout.streams), channels = layout.mapping.count
            for ch in 0..<channels {
                analysis!.overlap[ch] = (0..<120).map { CELTGeometry.storedSignal(base[ch*120+$0]) }
                analysis!.emphasis[ch] = CELTGeometry.storedSignal(base[120*channels+ch])
            }
        }
        if words[7] != 0 { try setRateControl(words[7] == 1 ? .automatic : .maximum) }
        for i in encoders.indices { encoders[i] = try OpusEncoder(restoring: words+Self.encoderOffset(i)) }
    }
}

extension MultistreamEncoder {
    /// Apply encoder controls to each independently coded stream.
    /// The update takes effect after every subencoder accepts its settings.
    public mutating func configureStreams(_ configure: (inout OpusEncoder) throws -> Void) throws {
        var updates = encoders
        for index in updates.indices {
            try configure(&updates[index])
            guard updates[index].channels == encoders[index].channels,
                  updates[index].sampleRate == sampleRate else { throw OpusError.badArgument }
        }
        encoders = updates
    }
}
