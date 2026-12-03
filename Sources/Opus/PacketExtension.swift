// Derived from libopus 1.5.2, src/extensions.c. Copyright 2022 Amazon. See LICENSE.

public struct PacketExtension: Equatable, Sendable {
    public let id: Int
    public var frame: Int
    public let data: ArraySlice<UInt8>

    public init(id: Int, frame: Int, data: ArraySlice<UInt8>) {
        self.id = id
        self.frame = frame
        self.data = data
    }

    public static func parse(_ padding: ArraySlice<UInt8>, capacity: Int = .max) throws -> [Self] {
        var extensions: [Self] = []
        try visit(padding) { item in
            guard extensions.count < capacity else { throw OpusError.bufferTooSmall }
            extensions.append(item)
            return true
        }
        return extensions
    }

    /// Counts extension records without interpreting their frame increments.
    public static func count(in padding: ArraySlice<UInt8>) throws -> Int {
        var count = 0
        try visit(padding, validateFrames: false) { _ in count += 1; return true }
        return count
    }

    static func visit(_ padding: ArraySlice<UInt8>, validateFrames: Bool = true, _ next: (Self) throws -> Bool) throws {
        var cursor = padding.startIndex
        var frame = 0
        while cursor < padding.endIndex {
            let tag = Int(padding[cursor])
            cursor += 1
            let id = tag >> 1
            let flag = tag & 1
            if tag == 1 { continue }
            let size: Int
            if (1..<32).contains(id) {
                size = flag
            } else if flag == 0 {
                size = padding.endIndex - cursor
            } else {
                var total = 0
                var part: Int
                repeat {
                    guard cursor < padding.endIndex else { throw OpusError.invalidPacket }
                    part = Int(padding[cursor])
                    cursor += 1
                    total += part
                    guard total <= padding.endIndex - cursor else { throw OpusError.invalidPacket }
                } while part == 255
                size = total
            }
            guard size <= padding.endIndex - cursor else { throw OpusError.invalidPacket }
            if id == 1 {
                frame += flag == 0 ? 1 : Int(padding[cursor])
                guard !validateFrames || frame < 48 else { throw OpusError.invalidPacket }
            } else if id > 1 {
                if try !next(Self(id: id, frame: frame, data: padding[cursor..<cursor + size])) { return }
            }
            cursor += size
        }
    }

    public static func encode(_ extensions: [Self], paddedTo size: Int? = nil) throws -> [UInt8] {
        var result: [UInt8] = []
        var frame = 0
        for (index, item) in extensions.sorted(by: { $0.frame < $1.frame }).enumerated() {
            guard (0..<48).contains(item.frame), (2...127).contains(item.id) else {
                throw OpusError.badArgument
            }
            let delta = item.frame - frame
            if delta == 1 { result.append(2) }
            else if delta > 1 { result += [3, UInt8(delta)] }
            frame = item.frame
            let count = item.data.count
            var tag = UInt8(item.id << 1)
            if item.id < 32 {
                guard count <= 1 else { throw OpusError.badArgument }
                tag |= UInt8(count)
                result.append(tag)
            } else if index == extensions.count - 1 {
                result.append(tag)
            } else {
                result.append(tag | 1)
                result += repeatElement(255, count: count / 255)
                result.append(UInt8(count % 255))
            }
            result += item.data
        }
        guard let size else { return result }
        guard size >= result.count else { throw OpusError.bufferTooSmall }
        return Array(repeating: 1, count: size - result.count) + result
    }
}
