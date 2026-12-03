// Ambisonics projection derived from src/opus_projection_encoder.c and
// src/mapping_matrix.c. Copyright 2017 Google Inc. See LICENSE.

/// Family 3 Ambisonics projection using first through fifth order spherical harmonics.
public struct ProjectionEncoder: Sendable {
    public let channels: Int
    public let demixingMatrix: [UInt8]
    public let demixingGainQ8: Int
    public var streams: Int { encoder.layout.streams }
    public var coupledStreams: Int { encoder.layout.coupledStreams }
    public var finalRange: UInt32 { encoder.finalRange }
    private let mixing: [Int16]
    private let stride: Int
    private var encoder: MultistreamEncoder

    public init(sampleRate: Int, channels: Int, bitrate: Int, application: OpusApplication = .restrictedLowDelay) throws {
        let dimensions = [6,11,18,27,38]
        guard let index = dimensions.firstIndex(where: { $0 == channels || $0-2 == channels }) else {
            throw OpusError.badArgument
        }
        self.channels = channels
        let dimension = dimensions[index]
        stride = dimension
        typealias T = ProjectionMatrices
        let pair: ([Int16], [Int16])
        switch index {
        case 0: pair = (T.mixing1, T.demixing1)
        case 1: pair = (T.mixing2, T.demixing2)
        case 2: pair = (T.mixing3, T.demixing3)
        case 3: pair = (T.mixing4, T.demixing4)
        default: pair = (T.mixing5, T.demixing5)
        }
        mixing = pair.0
        demixingGainQ8 = index == 1 ? 3050 : 0
        var matrix = [UInt8]()
        for column in 0..<channels {
            for row in 0..<channels {
                let value = UInt16(bitPattern: pair.1[row+column*dimension])
                matrix.append(UInt8(truncatingIfNeeded: value))
                matrix.append(UInt8(value >> 8))
            }
        }
        demixingMatrix = matrix
        let layout = try OpusChannelLayout(streams: (channels+1)/2, coupledStreams: channels/2,
                                           mapping: (0..<channels).map(UInt8.init))
        encoder = try MultistreamEncoder(sampleRate: sampleRate, layout: layout, bitrate: bitrate, application: application)
    }

    public var variableBitrate: Bool {
        get { encoder.variableBitrate }
        set { encoder.variableBitrate = newValue }
    }
    public var constrainedVariableBitrate: Bool {
        get { encoder.constrainedVariableBitrate }
        set { encoder.constrainedVariableBitrate = newValue }
    }
    public mutating func setRateControl(_ value: OpusRateControl) throws { try encoder.setRateControl(value) }
    public mutating func setBitrate(_ value: Int) throws { try encoder.setBitrate(value) }
    public mutating func reset() { encoder.reset() }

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
        guard pcm.count.isMultiple(of: channels) else { throw OpusError.badArgument }
        let original = pcm.map { Float($0)/32768 }
        #if FixedPoint
        let projected = ProjectionMatrix.mixEncoderInput(pcm,coefficients: mixing,stride: stride,inputs: channels,outputs: channels)
        #else
        let projected = ProjectionMatrix.multiply(original,coefficients: mixing,stride: stride,inputs: channels,outputs: channels)
        #endif
        return try encoder.encode(projected,maximumBytes: maximumBytes,precision: 16,analysisPCM: original)
    }

    public mutating func encode(_ pcm: [Float], maximumBytes: Int = .max) throws -> [UInt8] {
        guard pcm.count.isMultiple(of: channels) else { throw OpusError.badArgument }
        let projected = ProjectionMatrix.multiply(pcm, coefficients: mixing, stride: stride,
                                                  inputs: channels, outputs: channels)
        return try encoder.encode(projected,maximumBytes: maximumBytes,precision: 24,analysisPCM: pcm)
    }
}

extension ProjectionEncoder {
    @_spi(CCompatibility) public init(restoring words: UnsafePointer<UInt32>) throws {
        let state = try MultistreamEncoder(restoring: words)
        try self.init(sampleRate: state.sampleRate, channels: state.layout.mapping.count, bitrate: state.bitrate)
        encoder = state
    }
    @_spi(CCompatibility) public func save(to words: UnsafeMutablePointer<UInt32>) { encoder.save(to: words) }
}
