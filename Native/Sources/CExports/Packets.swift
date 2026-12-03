#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@_spi(CCompatibility) import Opus

private typealias Bytes = UnsafePointer<UInt8>
private func copyBytes(_ input: Bytes?, _ length: Int32) throws -> [UInt8] {
    guard length >= 0, input != nil || length == 0 else { throw OpusError.badArgument }
    return Array(UnsafeBufferPointer(start: input, count: Int(length)))
}

private func status(_ body: () throws -> Int32) -> Int32 {
    do { return try body() }
    catch let error as OpusError { return error.rawValue }
    catch { return OpusError.internalError.rawValue }
}

@_cdecl("opus_packet_get_bandwidth")
public func bandwidth(_ data: UnsafePointer<UInt8>) -> Int32 { PacketHeader(toc: data.pointee).bandwidth.rawValue }

@_cdecl("opus_packet_get_nb_channels")
public func channels(_ data: UnsafePointer<UInt8>) -> Int32 { Int32(PacketHeader(toc: data.pointee).channels) }

@_cdecl("opus_packet_get_samples_per_frame")
public func frameSize(_ data: UnsafePointer<UInt8>, _ rate: Int32) -> Int32 {
    Int32(truncatingIfNeeded: PacketHeader(toc: data.pointee).samplesPerFrame(at: rate))
}

@_cdecl("opus_packet_get_nb_frames")
public func frameCount(_ data: UnsafePointer<UInt8>?, _ length: Int32) -> Int32 {
    guard let data, length > 0 else { return OpusError.badArgument.rawValue }
    switch data[0] & 3 {
    case 0: return 1
    case 3: return length < 2 ? OpusError.invalidPacket.rawValue : Int32(data[1] & 63)
    default: return 2
    }
}

@_cdecl("opus_packet_get_nb_samples")
public func sampleCount(_ data: UnsafePointer<UInt8>?, _ length: Int32, _ rate: Int32) -> Int32 {
    let count = frameCount(data, length)
    guard count >= 0, let data else { return count }
    let samples = Int64(count) * Int64(frameSize(data, rate))
    return samples * 25 > Int64(rate) * 3 ? OpusError.invalidPacket.rawValue : Int32(truncatingIfNeeded: samples)
}

@_cdecl("opus_packet_parse")
public func parse(_ data: UnsafePointer<UInt8>?, _ length: Int32, _ toc: UnsafeMutablePointer<UInt8>?,
                  _ frames: UnsafeMutablePointer<UnsafePointer<UInt8>?>?, _ sizes: UnsafeMutablePointer<Int16>?,
                  _ offset: UnsafeMutablePointer<Int32>?) -> Int32 {
    status {
        guard let sizes, length >= 0, data != nil || length == 0 else { throw OpusError.badArgument }
        let packet = try OpusPacketLayout(UnsafeBufferPointer(start: data,count: Int(length)))
        toc?.pointee = packet.header.toc
        offset?.pointee = Int32(packet.payloadOffset)
        for (index, frame) in packet.frames.enumerated() {
            sizes[index] = Int16(frame.count)
            frames?[index] = data?.advanced(by: frame.lowerBound)
        }
        return Int32(packet.frames.count)
    }
}

@_cdecl("opus_packet_has_lbrr")
public func hasLBRR(_ data: UnsafePointer<UInt8>?, _ length: Int32) -> Int32 {
    status {
        if let data, length > 0, PacketHeader(toc: data.pointee).mode == .celt { return 0 }
        return try OpusPacket(copyBytes(data, length)).hasInBandFEC ? 1 : 0
    }
}

@_cdecl("opus_multistream_packet_pad")
public func padStreams(_ data: UnsafeMutablePointer<UInt8>?, _ length: Int32, _ target: Int32, _ streams: Int32) -> Int32 {
    status {
        guard let data, length > 0 else { throw OpusError.badArgument }
        let bytes = try OpusPacket.pad(copyBytes(data, length), to: Int(target), streams: Int(streams))
        data.update(from: bytes, count: bytes.count)
        return 0
    }
}

@_cdecl("opus_packet_pad")
public func pad(_ data: UnsafeMutablePointer<UInt8>?, _ length: Int32, _ target: Int32) -> Int32 {
    padStreams(data, length, target, 1)
}

@_cdecl("opus_multistream_packet_unpad")
public func unpadStreams(_ data: UnsafeMutablePointer<UInt8>?, _ length: Int32, _ streams: Int32) -> Int32 {
    status {
        guard let data else { throw OpusError.badArgument }
        let bytes = try OpusPacket.unpad(copyBytes(data, length), streams: Int(streams))
        data.update(from: bytes, count: bytes.count)
        return Int32(bytes.count)
    }
}

@_cdecl("opus_packet_unpad")
public func unpad(_ data: UnsafeMutablePointer<UInt8>?, _ length: Int32) -> Int32 {
    unpadStreams(data, length, 1)
}

// Caller-owned, trivially copyable storage. The C API borrows each appended
// packet until reset. Store its address and length without retaining Swift objects.
private struct Entry {
    let pointer: UnsafePointer<UInt8>
    let length: Int32
    let padding: UnsafePointer<UInt8>?
    let paddingLength: Int32
}
private struct State {
    var packetCount: Int32 = 0
    var frameCount: Int32 = 0
    var toc: UInt8 = 0
}
private let entriesOffset = (MemoryLayout<State>.stride + MemoryLayout<Entry>.alignment - 1)
    / MemoryLayout<Entry>.alignment * MemoryLayout<Entry>.alignment

@_cdecl("opus_repacketizer_get_size")
public func stateSize() -> Int32 { Int32(entriesOffset + 48 * MemoryLayout<Entry>.stride) }

@_cdecl("opus_repacketizer_init")
public func initialize(_ state: UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? {
    state?.storeBytes(of: State(), as: State.self)
    return state
}

@_cdecl("opus_repacketizer_create")
public func create() -> UnsafeMutableRawPointer? { initialize(malloc(Int(stateSize()))) }

@_cdecl("opus_repacketizer_destroy")
public func destroy(_ state: UnsafeMutableRawPointer?) { free(state) }

@_cdecl("opus_repacketizer_get_nb_frames")
public func framesInState(_ storage: UnsafeRawPointer) -> Int32 { storage.load(as: State.self).frameCount }

@_cdecl("opus_repacketizer_cat")
public func append(_ storage: UnsafeMutableRawPointer, _ data: UnsafePointer<UInt8>?, _ length: Int32) -> Int32 {
    status {
        guard let data, length > 0 else { throw OpusError.invalidPacket }
        let packet = try OpusPacketLayout(UnsafeBufferPointer(start: data,count: Int(length)))
        var state = storage.load(as: State.self)
        let count = Int(state.frameCount) + packet.frames.count
        guard state.packetCount == 0 || state.toc >> 2 == packet.header.toc >> 2,
              count * packet.header.samplesPerFrame(at: 48000) <= 5760 else { throw OpusError.invalidPacket }
        for (i, frame) in packet.frames.enumerated() {
            let entry = Entry(pointer: data+frame.lowerBound,length: Int32(frame.count),
                              padding: i == 0 ? data+packet.padding.lowerBound : nil,
                              paddingLength: i == 0 ? Int32(packet.padding.count) : 0)
            let offset = entriesOffset+(Int(state.frameCount)+i)*MemoryLayout<Entry>.stride
            storage.storeBytes(of: entry,toByteOffset: offset,as: Entry.self)
        }
        state.packetCount += 1
        state.frameCount = Int32(count)
        state.toc = packet.header.toc
        storage.storeBytes(of: state, as: State.self)
        return 0
    }
}

@_cdecl("opus_repacketizer_out_range")
public func outputRange(_ storage: UnsafeRawPointer, _ begin: Int32, _ end: Int32,
                        _ output: UnsafeMutablePointer<UInt8>?, _ capacity: Int32) -> Int32 {
    status {
        let state = storage.load(as: State.self)
        guard begin >= 0, begin < end, end <= state.frameCount else { throw OpusError.badArgument }
        var rp = Repacketizer()
        for i in Int(begin)..<Int(end) {
            let offset = entriesOffset + i * MemoryLayout<Entry>.stride
            let entry = storage.load(fromByteOffset: offset, as: Entry.self)
            rp.appendParsedFrame(toc: state.toc,payload: try copyBytes(entry.pointer,entry.length),
                                 padding: try copyBytes(entry.padding,entry.paddingLength))
        }
        let bytes = try rp.packet()
        guard bytes.count <= capacity, let output else { throw OpusError.bufferTooSmall }
        output.update(from: bytes, count: bytes.count)
        return Int32(bytes.count)
    }
}

@_cdecl("opus_repacketizer_out")
public func output(_ state: UnsafeRawPointer, _ data: UnsafeMutablePointer<UInt8>?, _ capacity: Int32) -> Int32 {
    outputRange(state, 0, framesInState(state), data, capacity)
}

@_cdecl("opus_pcm_soft_clip")
public func softClip(_ samples: UnsafeMutablePointer<Float>?, _ frames: Int32, _ channels: Int32,
                     _ memory: UnsafeMutablePointer<Float>?) {
    guard let samples, let memory, frames > 0, channels > 0 else { return }
    try? SoftClipper.process(.init(start: samples, count: Int(frames) * Int(channels)),
                             memory: .init(start: memory, count: Int(channels)))
}
