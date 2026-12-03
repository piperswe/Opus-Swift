#if CustomModes
import Foundation

/// Both peers must agree on the sample rate and maximum transform size.
public struct OpusCustomMode: Sendable {
    let geometry: CELTGeometry
    public var sampleRate: Int { geometry.rate }
    public var maximumFrameSize: Int { geometry.shortSize << geometry.maxLM }
    public var lookahead: Int { geometry.window.count }
    public init(sampleRate: Int, frameSize: Int) throws {
        geometry = try .custom(rate: sampleRate,frameSize: frameSize)
    }
    func level(_ samples: Int) throws -> Int {
        guard let lm = (0...geometry.maxLM).first(where: { geometry.shortSize << $0 == samples }) else {
            throw OpusError.badArgument
        }
        return lm
    }
    var standard: Bool { sampleRate == 48000 && geometry.shortSize == 120 }
}

public struct OpusCustomEncoder: Sendable {
    public let mode: OpusCustomMode
    public let channels: Int
    private var encoder: OpusEncoder
    public var finalRange: UInt32 { encoder.finalRange }
    public var lookahead: Int { mode.lookahead }

    public init(mode: OpusCustomMode, channels: Int) throws {
        self.mode = mode; self.channels = channels
        encoder = try OpusEncoder(custom: mode.geometry,channels: channels)
    }
    /// A nil target uses the packet capacity supplied to encode.
    public private(set) var bitrate: Int?
    public mutating func setBitrate(_ value: Int?) throws {
        if let value, value <= 500 { throw OpusError.badArgument }
        bitrate = value.map { min($0,260000*channels) }
    }
    public var variableBitrate: Bool {
        get { encoder.variableBitrate }
        set { encoder.variableBitrate = newValue }
    }
    public var constrainedVariableBitrate: Bool {
        get { encoder.constrainedVariableBitrate }
        set { encoder.constrainedVariableBitrate = newValue }
    }
    public var phaseInversionDisabled: Bool {
        get { encoder.phaseInversionDisabled }
        set { encoder.phaseInversionDisabled = newValue }
    }
    public var lsbDepth: Int { encoder.lsbDepth }
    public mutating func setLSBDepth(_ bits: Int) throws { try encoder.setLSBDepth(bits) }
    public var expectedLossPercent: Int { encoder.expectedLossPercent }
    public mutating func setExpectedLossPercent(_ percent: Int) throws { try encoder.setExpectedLossPercent(percent) }
    public var complexity: Int { encoder.complexity }
    public mutating func setComplexity(_ complexity: Int) throws { try encoder.setComplexity(complexity) }
    public mutating func reset() {
        encoder.resetCustomState()
    }
    public mutating func encode(_ pcm: [Float], bytes: Int) throws -> [UInt8] {
        guard pcm.count.isMultiple(of: channels), pcm.allSatisfy(\.isFinite),bytes >= 2 else { throw OpusError.badArgument }
        let lm = try mode.level(pcm.count/channels)
        var next = encoder
        let payload = try next.encodeFrame(pcm,lm: lm,end: mode.geometry.effective,capacity: min(1275,bytes-1),signalling: true,customBitrate: bitrate)
        encoder = next
        let header = UInt8((mode.standard ? 224 : 0)+8*lm+4*(channels-1))
        return [header]+payload
    }
    public mutating func encode(_ pcm: [Int16], bytes: Int) throws -> [UInt8] {
        try encode(pcm.map { Float($0)/32768 },bytes: bytes)
    }
    /// Writes a custom packet and returns its length in bytes.
    public mutating func encode(_ pcm: UnsafeBufferPointer<Float>, into output: UnsafeMutableBufferPointer<UInt8>) throws -> Int {
        let packet = try encode(Array(pcm), bytes: output.count)
        _ = output.update(from: packet)
        return packet.count
    }

    public mutating func encode(_ pcm: UnsafeBufferPointer<Int16>, into output: UnsafeMutableBufferPointer<UInt8>) throws -> Int {
        let packet = try encode(Array(pcm), bytes: output.count)
        _ = output.update(from: packet)
        return packet.count
    }

    @_spi(CCompatibility) public var storageWords: Int { CELTPrefilter.storageWords+22+4*mode.geometry.bands+2*mode.geometry.window.count }
    @_spi(CCompatibility) public func save(to words: UnsafeMutablePointer<UInt32>) {
        let data = encoder.customState()
        words[0] = UInt32(bitrate ?? 0)
        (words+1).update(from: data,count: data.count)
    }
    @_spi(CCompatibility) public mutating func restore(from words: UnsafePointer<UInt32>) {
        bitrate = words[0] == 0 ? nil : Int(words[0])
        encoder.restoreCustom(.init(start: words+1,count: storageWords-1))
    }
}

public struct OpusCustomDecoder: Sendable {
    public let mode: OpusCustomMode
    public let channels: Int
    private var decoder: CELTFrameDecoder
    public var lookahead: Int { mode.lookahead }
    public var finalRange: UInt32 { decoder.finalRange }
    public var pitch: Int { decoder.pitch }
    public private(set) var complexity = 0
    public mutating func setComplexity(_ value: Int) throws {
        guard (0...10).contains(value) else { throw OpusError.badArgument }
        complexity = value
    }
    public var phaseInversionDisabled: Bool {
        get { decoder.phaseInversionDisabled }
        set { decoder.phaseInversionDisabled = newValue }
    }
    public init(mode: OpusCustomMode, channels: Int) throws {
        guard (1...2).contains(channels) else { throw OpusError.badArgument }
        self.mode = mode; self.channels = channels
        decoder = CELTFrameDecoder(geometry: mode.geometry)
        decoder.phaseInversionDisabled = channels == 1
    }
    public mutating func reset() {
        let disabled = phaseInversionDisabled
        decoder = CELTFrameDecoder(geometry: mode.geometry)
        phaseInversionDisabled = disabled
    }
    public mutating func decodeFloat(_ packet: [UInt8]?, frameSize: Int) throws -> [Float] {
        let g = mode.geometry
        guard let packet else {
            return try decoder.conceal(lm: mode.level(frameSize),bands: 0..<g.effective,channels: channels,downsample: 1)
        }
        guard let header = packet.first,packet.count <= 1276 else { throw OpusError.invalidPacket }
        if mode.standard && header < 128 { throw OpusError.invalidPacket }
        let lm = Int(header >> 3 & 3)
        let reduced = mode.standard ? [4,2,1,0][Int(header >> 5)-4] : Int(header >> 5)
        let end = max(1,g.effective-2*reduced)
        guard lm <= g.maxLM else { throw OpusError.invalidPacket }
        guard frameSize >= g.shortSize << lm else { throw OpusError.bufferTooSmall }
        if packet.count <= 2 { return decoder.conceal(lm: lm,bands: 0..<end,channels: channels,downsample: 1) }
        var next = decoder
        let pcm = try next.decode(packet.dropFirst(),header: PacketHeader(toc: header),channels: channels,
                                  downsample: 1,duration: lm,customEnd: end)
        decoder = next
        return pcm
    }
    public mutating func decodeInt16(_ packet: [UInt8]?, frameSize: Int) throws -> [Int16] {
        try decodeFloat(packet,frameSize: frameSize).map { Int16(max(-32768,min(32767,$0*32768)).rounded(.toNearestOrEven)) }
    }
    /// Returns frames per channel. For a lost packet, size the buffer for the desired duration.
    public mutating func decode(_ packet: [UInt8]?, into output: UnsafeMutableBufferPointer<Float>) throws -> Int {
        let pcm = try decodeFloat(packet, frameSize: output.count / channels)
        _ = output.update(from: pcm)
        return pcm.count / channels
    }

    public mutating func decode(_ packet: [UInt8]?, into output: UnsafeMutableBufferPointer<Int16>) throws -> Int {
        let pcm = try decodeInt16(packet, frameSize: output.count / channels)
        _ = output.update(from: pcm)
        return pcm.count / channels
    }

    @_spi(CCompatibility) public var storageWords: Int {
        1+CELTFrameDecoder.stateWordCount+8*(mode.geometry.bands-21)+(mode.geometry.window.count-120)
    }
    @_spi(CCompatibility) public func save(to words: UnsafeMutablePointer<UInt32>) {
        var data = [UInt32(complexity)]; decoder.writeState(into: &data)
        words.update(from: data,count: data.count)
    }
    @_spi(CCompatibility) public mutating func restore(from words: UnsafePointer<UInt32>) {
        complexity = Int(words[0])
        var cursor = 1; decoder.readState(from: .init(start: words,count: storageWords),cursor: &cursor)
    }
}
#endif
