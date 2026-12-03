// Multistream channel layout and self-delimited packet processing from
// src/opus_multistream_decoder.c. See LICENSE.
public struct MultistreamDecoder: Sendable {
    public let sampleRate: Int
    public let coupledStreams: Int
    public let mapping: [UInt8]
    public var channels: Int { mapping.count }
    public var streams: Int { decoders.count }
    public var finalRange: UInt32 { decoders.reduce(0) { $0 ^ $1.finalRange } }
    private var decoders: [OpusDecoder]

    /// Mapping entries select a decoded channel. Entry 255 produces silence.
    public init(sampleRate: Int, streams: Int, coupledStreams: Int, mapping: [UInt8]) throws {
        guard (1...255).contains(mapping.count), (1...255).contains(streams),
              (0...streams).contains(coupledStreams), streams+coupledStreams <= 255,
              mapping.allSatisfy({ $0 == 255 || Int($0) < streams+coupledStreams }) else {
            throw OpusError.badArgument
        }
        self.sampleRate = sampleRate
        self.coupledStreams = coupledStreams
        self.mapping = mapping
        decoders = try (0..<streams).map { try OpusDecoder(sampleRate: sampleRate,channels: $0 < coupledStreams ? 2 : 1) }
    }

    public var gainQ8: Int16 {
        get { decoders[0].gainQ8 }
        set { for i in decoders.indices { decoders[i].gainQ8 = newValue } }
    }
    public var pitch: Int { decoders[0].pitch }
    public var bandwidth: OpusBandwidth? { decoders[0].bandwidth }
    public var lastPacketDuration: Int { decoders[0].lastPacketDuration }
    public var complexity: Int { decoders[0].complexity }
    public mutating func setComplexity(_ value: Int) throws {
        for i in decoders.indices { try decoders[i].setComplexity(value) }
    }

    /// Returns a value copy of one coded stream, independent of subsequent decoding.
    public func decoder(at stream: Int) throws -> OpusDecoder {
        guard decoders.indices.contains(stream) else { throw OpusError.badArgument }
        return decoders[stream]
    }

    public mutating func reset() {
        for i in decoders.indices { decoders[i].reset() }
    }

    private mutating func decode<Sample: Numeric>(_ bytes: [UInt8]?, recoverySamples: Int? = nil, capacity: Int = .max,
        using operation: (inout OpusDecoder, OpusPacket?) throws -> [Sample]) throws -> [Sample] {
        if let recoverySamples, recoverySamples <= 0 { throw OpusError.badArgument }
        var remaining = (bytes ?? [])[...], packets = [OpusPacket?](), frameCount = 0
        for s in decoders.indices {
            if bytes == nil {
                packets.append(nil)
                continue
            }
            let packet = try OpusPacket(remaining,selfDelimited: s+1 < streams)
            let count = packet.frames.count * packet.header.samplesPerFrame(at: Int32(sampleRate))
            guard s == 0 || count == frameCount else { throw OpusError.invalidPacket }
            frameCount = count
            packets.append(packet)
            remaining = remaining.dropFirst(packet.byteCount)
        }
        if let recoverySamples {
            guard frameCount <= recoverySamples else { throw OpusError.bufferTooSmall }
            try checkDuration(recoverySamples)
            frameCount = recoverySamples
        }
        guard channels*frameCount <= capacity else { throw OpusError.bufferTooSmall }
        var next = decoders, output = [Sample](repeating: 0,count: channels*frameCount)
        var firstChannel = 0
        for s in packets.indices {
            let width = next[s].channels
            let samples = try operation(&next[s],packets[s])
            for (channel, map) in mapping.enumerated() where (firstChannel..<firstChannel+width).contains(Int(map)) {
                let index = Int(map)-firstChannel
                for i in 0..<frameCount { output[i*channels+channel] = samples[i*width+index] }
            }
            firstChannel += width
        }
        decoders = next
        return output
    }

    public mutating func decodeFloat(_ bytes: [UInt8]) throws -> [Float] {
        try decode(bytes) { try $0.decodeFloat($1!) }
    }
    public mutating func decode(_ bytes: [UInt8], into output: UnsafeMutableBufferPointer<Float>) throws -> Int {
        let pcm = try decode(bytes,capacity: output.count) { try $0.decodeFloat($1!) }
        _ = output.update(from: pcm)
        return pcm.count/channels
    }

    public mutating func decodeInt16(_ bytes: [UInt8]) throws -> [Int16] {
        try decode(bytes) { try $0.decodeInt16($1!) }
    }
    public mutating func decode(_ bytes: [UInt8], into output: UnsafeMutableBufferPointer<Int16>) throws -> Int {
        let pcm = try decode(bytes,capacity: output.count) { try $0.decodeInt16($1!) }
        _ = output.update(from: pcm)
        return pcm.count/channels
    }
    private func checkDuration(_ samples: Int) throws {
        guard samples <= sampleRate*120/1000, samples.isMultiple(of: sampleRate/400) else {
            throw OpusError.badArgument
        }
    }

    public mutating func recoverFloat(samples: Int, from packet: [UInt8]? = nil) throws -> [Float] {
        return try decode(packet,recoverySamples: samples) { decoder, parsed in
            try decoder.recoverFloat(samples: samples,from: parsed)
        }
    }

    public mutating func recoverInt16(samples: Int, from packet: [UInt8]? = nil) throws -> [Int16] {
        return try decode(packet,recoverySamples: samples) { decoder, parsed in
            let pcm = try decoder.recoverFloat(samples: samples,from: parsed)
            return pcm.map { Int16(clamping: Int((max(-1,min(1,$0))*32768).rounded(.toNearestOrEven))) }
        }
    }

}

/// Demixes coded Ambisonics channels using signed, little-endian Q15 matrix entries in column order.
public struct ProjectionDecoder: Sendable {
    public let channels: Int
    public var finalRange: UInt32 { decoder.finalRange }
    @_spi(CCompatibility) public private(set) var decoder: MultistreamDecoder
    private let matrix: [Int16]

    public init(sampleRate: Int, channels: Int, streams: Int, coupledStreams: Int, demixingMatrix: [UInt8]) throws {
        guard (1...255).contains(channels), (1...255).contains(streams), (0...streams).contains(coupledStreams),
              channels <= streams+coupledStreams, demixingMatrix.count <= 65004,
              demixingMatrix.count == 2*channels*(streams+coupledStreams) else { throw OpusError.badArgument }
        self.channels = channels
        decoder = try MultistreamDecoder(sampleRate: sampleRate, streams: streams, coupledStreams: coupledStreams,
                                         mapping: (0..<channels).map(UInt8.init))
        matrix = stride(from: 0,to: demixingMatrix.count,by: 2).map {
            Int16(bitPattern: UInt16(demixingMatrix[$0]) | UInt16(demixingMatrix[$0+1]) << 8)
        }
    }

    public mutating func reset() { decoder.reset() }

    @_spi(CCompatibility) public init(decoder: MultistreamDecoder, matrix: [Int16]) {
        self.channels = decoder.channels; self.decoder = decoder; self.matrix = matrix
    }

    public mutating func decodeFloat(_ bytes: [UInt8]) throws -> [Float] {
        try mix(decoder.decodeFloat(bytes))
    }
    public mutating func decode(_ bytes: [UInt8], into output: UnsafeMutableBufferPointer<Float>) throws -> Int {
        var next = decoder
        let pcm = try next.decodeFloat(bytes)
        guard pcm.count <= output.count else { throw OpusError.bufferTooSmall }
        _ = output.update(from: mix(pcm))
        decoder = next
        return pcm.count/channels
    }

    public mutating func recoverFloat(samples: Int, from bytes: [UInt8]? = nil) throws -> [Float] {
        try mix(decoder.recoverFloat(samples: samples,from: bytes))
    }

    private func mix(_ pcm: [Float]) -> [Float] {
        ProjectionMatrix.multiply(pcm, coefficients: matrix, stride: channels,
                                  inputs: channels, outputs: channels)
    }

    public mutating func decodeInt16(_ bytes: [UInt8]) throws -> [Int16] {
        try mix(decoder.decodeInt16(bytes))
    }
    public mutating func decode(_ bytes: [UInt8], into output: UnsafeMutableBufferPointer<Int16>) throws -> Int {
        var next = decoder
        let pcm = try next.decodeInt16(bytes)
        guard pcm.count <= output.count else { throw OpusError.bufferTooSmall }
        _ = output.update(from: mix(pcm))
        decoder = next
        return pcm.count/channels
    }

    public mutating func recoverInt16(samples: Int, from bytes: [UInt8]? = nil) throws -> [Int16] {
        try mix(decoder.recoverInt16(samples: samples,from: bytes))
    }

    private func mix(_ pcm: [Int16]) -> [Int16] {
        ProjectionMatrix.multiply(pcm, coefficients: matrix, stride: channels,
                                  inputs: channels, outputs: channels)
    }
}

extension MultistreamDecoder {
    private static let headerWords = 4+255
    @_spi(CCompatibility) public static func decoderOffset(index: Int, coupled: Int) -> Int {
        headerWords + min(index,coupled)*(1+OpusDecoder.storageWords(channels: 2)) +
            max(0,index-coupled)*(1+OpusDecoder.storageWords(channels: 1))
    }

    @_spi(CCompatibility) public func save(to words: UnsafeMutablePointer<UInt32>, initializing: Bool = false) {
        words[0] = UInt32(sampleRate); words[1] = UInt32(channels)
        words[2] = UInt32(streams); words[3] = UInt32(coupledStreams)
        for i in mapping.indices { words[4+i] = UInt32(mapping[i]) }
        for i in decoders.indices {
            let offset = Self.decoderOffset(index: i,coupled: coupledStreams)
            if initializing { words[offset] = 0 }
            decoders[i].save(to: words+offset+1)
        }
    }

    @_spi(CCompatibility) public init(restoring words: UnsafePointer<UInt32>) throws {
        self.sampleRate = Int(words[0])
        self.mapping = UnsafeBufferPointer(start: words+4,count: Int(words[1])).map(UInt8.init)
        self.coupledStreams = Int(words[3])
        let count = Int(words[2]), coupled = coupledStreams
        self.decoders = try (0..<count).map {
            try OpusDecoder(restoring: words+Self.decoderOffset(index: $0,coupled: coupled)+1)
        }
    }
}
