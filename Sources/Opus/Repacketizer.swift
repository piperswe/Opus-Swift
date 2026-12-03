// Derived from libopus 1.5.2, src/repacketizer.c. See LICENSE.

public struct Repacketizer: Sendable {
    private struct Frame: Sendable {
        let payload: ArraySlice<UInt8>
        let padding: ArraySlice<UInt8>
    }
    private var frames: [Frame] = []
    private var toc: UInt8 = 0
    public var frameCount: Int { frames.count }
    public init() {}
    public mutating func reset() { frames.removeAll(keepingCapacity: true) }

    public mutating func append(_ bytes: [UInt8]) throws { try append(OpusPacket(bytes)) }

    public mutating func append(_ packet: OpusPacket) throws {
        let config = packet.header.toc & 0xfc
        guard frames.isEmpty || config == toc,
              (frameCount + packet.frames.count) * packet.header.samplesPerFrame(at: 48000) <= 5760
        else { throw OpusError.invalidPacket }
        toc = config
        for (index, payload) in packet.frames.enumerated() {
            frames.append(Frame(payload: payload, padding: index == 0 ? packet.padding : []))
        }
    }

    /// Import a frame whose packet header was validated when it was appended by a C caller.
    @_spi(CCompatibility) public mutating func appendParsedFrame(toc: UInt8, payload: [UInt8], padding: [UInt8]) {
        self.toc = toc & 0xfc
        frames.append(Frame(payload: payload[...],padding: padding[...]))
    }

    /// Emits the selected frames into caller-owned storage and returns the number of bytes written.
    public func packet(frames selection: Range<Int>? = nil, into output: UnsafeMutableBufferPointer<UInt8>) throws -> Int {
        let bytes = try packet(frames: selection)
        guard bytes.count <= output.count else { throw OpusError.bufferTooSmall }
        _ = output.update(from: bytes)
        return bytes.count
    }

    private static func sizeField(_ size: Int) -> [UInt8] {
        if size < 252 { return [UInt8(size)] }
        let first = 252 + size % 4
        return [UInt8(first), UInt8((size - first) / 4)]
    }

    public func packet(frames selection: Range<Int>? = nil, paddedTo size: Int? = nil,
                       selfDelimited: Bool = false, keepExtensions: Bool = true,
                       adding extensionsToAdd: [PacketExtension] = []) throws -> [UInt8] {
        let range = selection ?? frames.indices
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= frameCount else {
            throw OpusError.badArgument
        }
        let selected = frames[range]
        let lengths = selected.map { $0.payload.count }
        let count = lengths.count
        let vbr = lengths.dropFirst().contains { $0 != lengths[0] }
        let sizeFields = vbr ? lengths.dropLast().flatMap(Self.sizeField) : []
        let finalSize = selfDelimited ? Self.sizeField(lengths[count - 1]) : []
        let payloadSize = lengths.reduce(0, +) + finalSize.count + sizeFields.count
        var extensions: [PacketExtension] = []
        if keepExtensions {
            for (index, frame) in selected.enumerated() where !frame.padding.isEmpty {
                do {
                    for var item in try PacketExtension.parse(frame.padding) {
                        item.frame += index
                        extensions.append(item)
                    }
                } catch { throw OpusError.internalError }
            }
        }
        extensions += extensionsToAdd
        guard extensionsToAdd.allSatisfy({ (0..<count).contains($0.frame) }) else { throw OpusError.badArgument }
        let extensionBytes = try PacketExtension.encode(extensions)
        let compactSize = payloadSize + (count > 2 ? 2 : 1)
        guard size.map({ $0 >= compactSize }) ?? true else { throw OpusError.bufferTooSmall }
        var bytes: [UInt8]
        var filler = 0
        if count > 2 || !extensions.isEmpty || (size ?? compactSize) > compactSize {
            bytes = [toc | 3, UInt8(count) | (vbr ? 128 : 0)]
            let base = payloadSize + 2
            let extra = size.map { $0 - base } ??
                (extensions.isEmpty ? 0 : extensionBytes.count + extensionBytes.count / 254 + 1)
            if extra > 0 {
                let full = (extra - 1) / 255
                filler = extra - full - 1 - extensionBytes.count
                guard filler >= 0 else { throw OpusError.bufferTooSmall }
                bytes[1] |= 64
                bytes += repeatElement(255, count: full)
                bytes.append(UInt8((extra - 1) % 255))
            } else if !extensions.isEmpty { throw OpusError.bufferTooSmall }
        } else {
            bytes = [toc | (count == 1 ? 0 : (vbr ? 2 : 1))]
        }
        bytes += sizeFields
        bytes += finalSize
        for frame in selected { bytes += frame.payload }
        bytes += repeatElement(extensions.isEmpty ? 0 : 1, count: filler)
        bytes += extensionBytes
        return bytes
    }
}

extension OpusPacket {
    /// Pads only the last stream, preserving earlier self-delimited streams byte for byte.
    public static func pad(_ bytes: [UInt8], to size: Int, streams: Int = 1) throws -> [UInt8] {
        guard !bytes.isEmpty, size >= bytes.count, streams > 0 else { throw OpusError.badArgument }
        if size == bytes.count { return bytes }
        var cursor = 0
        for _ in 1..<streams {
            cursor += try OpusPacket(bytes[cursor...], selfDelimited: true).byteCount
        }
        var rp = Repacketizer()
        try rp.append(OpusPacket(bytes[cursor...]))
        return try Array(bytes[..<cursor]) + rp.packet(paddedTo: size - cursor)
    }

    /// Rewrites each stream with minimal framing and removes padding and extensions.
    public static func unpad(_ bytes: [UInt8], streams: Int = 1) throws -> [UInt8] {
        guard !bytes.isEmpty, streams > 0 else { throw OpusError.badArgument }
        var cursor = 0
        var output: [UInt8] = []
        for stream in 0..<streams {
            let delimited = stream < streams - 1
            let packet = try OpusPacket(bytes[cursor...], selfDelimited: delimited)
            var rp = Repacketizer()
            try rp.append(packet)
            output += try rp.packet(selfDelimited: delimited, keepExtensions: false)
            cursor += packet.byteCount
        }
        return output
    }
}
