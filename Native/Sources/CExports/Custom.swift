@_spi(CCompatibility) import Opus
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

#if CustomModes
private final class CustomModeBox {
    let mode: OpusCustomMode
    init(_ mode: OpusCustomMode) { self.mode = mode }
}

// The mode belongs to the caller and must outlive the states created with it.
// Everything mutable follows this header in the caller's contiguous allocation.
private struct CustomHeader {
    let mode: UnsafeMutableRawPointer
    let channels: Int32
}
private func modeAt(_ address: UnsafeMutableRawPointer) -> OpusCustomMode {
    Unmanaged<CustomModeBox>.fromOpaque(address).takeUnretainedValue().mode
}

@_cdecl("opus_custom_mode_create")
public func customModeCreate(_ rate: Int32,_ frame: Int32,_ result: UnsafeMutablePointer<Int32>?) -> UnsafeMutableRawPointer? {
    do {
        let mode = try OpusCustomMode(sampleRate: Int(rate),frameSize: Int(frame))
        result?.pointee = 0
        return Unmanaged.passRetained(CustomModeBox(mode)).toOpaque()
    } catch { result?.pointee = OpusError.badArgument.rawValue; return nil }
}

@_cdecl("opus_custom_mode_destroy")
public func customModeDestroy(_ mode: UnsafeMutableRawPointer?) {
    if let mode { Unmanaged<CustomModeBox>.fromOpaque(mode).release() }
}

private func stateSize(_ mode: UnsafeMutableRawPointer?,_ channels: Int32,encoding: Bool) -> Int32 {
    guard let mode,(1...2).contains(channels) else { return 0 }
    let configuration = modeAt(mode), n = Int(channels), count: Int
    if encoding { count = try! OpusCustomEncoder(mode: configuration,channels: n).storageWords }
    else { count = try! OpusCustomDecoder(mode: configuration,channels: n).storageWords }
    return Int32(MemoryLayout<CustomHeader>.stride + count*4)
}

private func stateInit(_ state: UnsafeMutableRawPointer?,_ mode: UnsafeMutableRawPointer?,_ channels: Int32,encoding: Bool) -> Int32 {
    guard let state,let mode,(1...2).contains(channels) else { return OpusError.badArgument.rawValue }
    state.storeBytes(of: CustomHeader(mode: mode,channels: channels),as: CustomHeader.self)
    let words = (state+MemoryLayout<CustomHeader>.stride).assumingMemoryBound(to: UInt32.self)
    if encoding { try! OpusCustomEncoder(mode: modeAt(mode),channels: Int(channels)).save(to: words) }
    else { try! OpusCustomDecoder(mode: modeAt(mode),channels: Int(channels)).save(to: words) }
    return 0
}

private func stateCreate(_ mode: UnsafeMutableRawPointer?,_ channels: Int32, _ error: UnsafeMutablePointer<Int32>?,encoding: Bool) -> UnsafeMutableRawPointer? {
    let size = stateSize(mode,channels,encoding: encoding)
    guard size > 0 else { error?.pointee = OpusError.badArgument.rawValue; return nil }
    guard let state = malloc(Int(size)) else { error?.pointee = OpusError.allocationFailure.rawValue; return nil }
    let status = stateInit(state,mode,channels,encoding: encoding)
    error?.pointee = status
    if status != 0 { free(state); return nil }
    return state
}

private func useEncoder(_ state: UnsafeMutableRawPointer?,_ body: (inout OpusCustomEncoder) throws -> Int) -> Int32 {
    guard let state else { return OpusError.badArgument.rawValue }
    let header = state.load(as: CustomHeader.self)
    let words = (state+MemoryLayout<CustomHeader>.stride).assumingMemoryBound(to: UInt32.self)
    do {
        var codec = try OpusCustomEncoder(mode: modeAt(header.mode),channels: Int(header.channels))
        codec.restore(from: words)
        let n = try body(&codec); codec.save(to: words)
        return Int32(n)
    } catch let error as OpusError { return error.rawValue }
    catch { return OpusError.internalError.rawValue }
}

private func useDecoder(_ state: UnsafeMutableRawPointer?,_ body: (inout OpusCustomDecoder) throws -> Int) -> Int32 {
    guard let state else { return OpusError.badArgument.rawValue }
    let header = state.load(as: CustomHeader.self)
    let words = (state+MemoryLayout<CustomHeader>.stride).assumingMemoryBound(to: UInt32.self)
    do {
        var codec = try OpusCustomDecoder(mode: modeAt(header.mode),channels: Int(header.channels))
        codec.restore(from: words)
        let n = try body(&codec); codec.save(to: words)
        return Int32(n)
    } catch let error as OpusError { return error.rawValue }
    catch { return OpusError.internalError.rawValue }
}

@_cdecl("opus_custom_encoder_get_size")
public func customEncoderSize(_ mode: UnsafeMutableRawPointer?,_ channels: Int32) -> Int32 {
    stateSize(mode,channels,encoding: true)
}
@_cdecl("opus_custom_encoder_init")
public func customEncoderInit(_ state: UnsafeMutableRawPointer?,_ mode: UnsafeMutableRawPointer?,_ channels: Int32) -> Int32 {
    stateInit(state,mode,channels,encoding: true)
}
@_cdecl("opus_custom_encoder_create")
public func customEncoderCreate(_ mode: UnsafeMutableRawPointer?,_ channels: Int32,_ error: UnsafeMutablePointer<Int32>?) -> UnsafeMutableRawPointer? {
    stateCreate(mode,channels,error,encoding: true)
}
@_cdecl("opus_custom_encoder_destroy")
public func customEncoderDestroy(_ state: UnsafeMutableRawPointer?) { free(state) }

@_cdecl("opus_custom_decoder_get_size")
public func customDecoderSize(_ mode: UnsafeMutableRawPointer?,_ channels: Int32) -> Int32 {
    stateSize(mode,channels,encoding: false)
}
@_cdecl("opus_custom_decoder_init")
public func customDecoderInit(_ state: UnsafeMutableRawPointer?,_ mode: UnsafeMutableRawPointer?,_ channels: Int32) -> Int32 {
    stateInit(state,mode,channels,encoding: false)
}
@_cdecl("opus_custom_decoder_create")
public func customDecoderCreate(_ mode: UnsafeMutableRawPointer?,_ channels: Int32,_ error: UnsafeMutablePointer<Int32>?) -> UnsafeMutableRawPointer? {
    stateCreate(mode,channels,error,encoding: false)
}
@_cdecl("opus_custom_decoder_destroy")
public func customDecoderDestroy(_ state: UnsafeMutableRawPointer?) { free(state) }

@_cdecl("opus_custom_encode")
public func customEncodeInt16(_ state: UnsafeMutableRawPointer?,_ pcm: UnsafePointer<Int16>?,_ frame: Int32,
                             _ packet: UnsafeMutablePointer<UInt8>?,_ size: Int32) -> Int32 {
    guard let pcm,let packet,frame>0,frame<=1024,size>=2 else { return OpusError.badArgument.rawValue }
    return useEncoder(state) { codec in
        let input = UnsafeBufferPointer(start: pcm, count: Int(frame) * codec.channels)
        return try codec.encode(input, into: .init(start: packet, count: Int(size)))
    }
}
@_cdecl("opus_custom_decode")
public func customDecodeInt16(_ state: UnsafeMutableRawPointer?,_ packet: UnsafePointer<UInt8>?,_ size: Int32,
                             _ pcm: UnsafeMutablePointer<Int16>?,_ frame: Int32) -> Int32 {
    guard let pcm,(0...1276).contains(size),frame>0 else { return OpusError.badArgument.rawValue }
    return useDecoder(state) { codec in
        let bytes = packet.map { Array(UnsafeBufferPointer(start: $0,count: Int(size))) }
        if bytes == nil && Int(frame) > codec.mode.maximumFrameSize { throw OpusError.badArgument }
        let capacity = min(Int(frame), codec.mode.maximumFrameSize) * codec.channels
        return try codec.decode(bytes, into: .init(start: pcm, count: capacity))
    }
}

@_cdecl("opus_custom_encode_float")
public func customEncodeFloat(_ state: UnsafeMutableRawPointer?,_ pcm: UnsafePointer<Float>?,_ frame: Int32,
                             _ packet: UnsafeMutablePointer<UInt8>?,_ size: Int32) -> Int32 {
    guard let pcm,let packet,frame>0,frame<=1024,size>=2 else { return OpusError.badArgument.rawValue }
    return useEncoder(state) { codec in
        let input = UnsafeBufferPointer(start: pcm, count: Int(frame) * codec.channels)
        return try codec.encode(input, into: .init(start: packet, count: Int(size)))
    }
}
@_cdecl("opus_custom_decode_float")
public func customDecodeFloat(_ state: UnsafeMutableRawPointer?,_ packet: UnsafePointer<UInt8>?,_ size: Int32,
                             _ pcm: UnsafeMutablePointer<Float>?,_ frame: Int32) -> Int32 {
    guard let pcm,(0...1276).contains(size),frame>0 else { return OpusError.badArgument.rawValue }
    return useDecoder(state) { codec in
        let bytes = packet.map { Array(UnsafeBufferPointer(start: $0,count: Int(size))) }
        if bytes == nil && Int(frame) > codec.mode.maximumFrameSize { throw OpusError.badArgument }
        let capacity = min(Int(frame), codec.mode.maximumFrameSize) * codec.channels
        return try codec.decode(bytes, into: .init(start: pcm, count: capacity))
    }
}
#endif

@_cdecl("swift_opus_custom_control")
public func customControl(_ state: UnsafeMutableRawPointer?,_ isEncoder: Int32,_ request: Int32,_ value: Int32,
                          _ out: UnsafeMutablePointer<Int32>?) -> Int32 {
    #if CustomModes
    guard let state else { return OpusError.badArgument.rawValue }
    let header = state.assumingMemoryBound(to: CustomHeader.self), encoding = isEncoder != 0
    switch request {
    case 4010:
        guard (0...10).contains(value) else { return OpusError.badArgument.rawValue }
        if encoding { return useEncoder(state) { try $0.setComplexity(Int(value)); return 0 } }
        return useDecoder(state) { try $0.setComplexity(Int(value)); return 0 }
    case 4002 where encoding:
        return useEncoder(state) { try $0.setBitrate(value == -1 ? nil : Int(value)); return 0 }
    case 4006 where encoding:
        return useEncoder(state) { $0.variableBitrate = value != 0; return 0 }
    case 4020 where encoding:
        return useEncoder(state) { $0.constrainedVariableBitrate = value != 0; return 0 }
    case 4014 where encoding:
        return useEncoder(state) { try $0.setExpectedLossPercent(Int(value)); return 0 }
    case 4036 where encoding:
        return useEncoder(state) { try $0.setLSBDepth(Int(value)); return 0 }
    case 4046:
        guard (0...1).contains(value) else { return OpusError.badArgument.rawValue }
        if encoding { return useEncoder(state) { $0.phaseInversionDisabled = value != 0; return 0 } }
        return useDecoder(state) { $0.phaseInversionDisabled = value != 0; return 0 }
    case 4028:
        return encoding ? useEncoder(state) { $0.reset(); return 0 } : useDecoder(state) { $0.reset(); return 0 }
    default: break
    }
    guard let out else { return OpusError.unimplemented.rawValue }
    switch request {
    case 4011 where !encoding: return useDecoder(state) { out.pointee = Int32($0.complexity); return 0 }
    case 4027 where !encoding: out.pointee = Int32(modeAt(header.pointee.mode).lookahead)
    case 4031:
        return encoding ? useEncoder(state) { out.pointee = Int32(bitPattern: $0.finalRange); return 0 } :
                          useDecoder(state) { out.pointee = Int32(bitPattern: $0.finalRange); return 0 }
    case 4033 where !encoding: return useDecoder(state) { out.pointee = Int32($0.pitch); return 0 }
    case 4037 where encoding: return useEncoder(state) { out.pointee = Int32($0.lsbDepth); return 0 }
    case 4047:
        if encoding { return useEncoder(state) { out.pointee = $0.phaseInversionDisabled ? 1 : 0; return 0 } }
        return useDecoder(state) { out.pointee = $0.phaseInversionDisabled ? 1 : 0; return 0 }
    default: return OpusError.unimplemented.rawValue
    }
    return 0
    #else
    return OpusError.unimplemented.rawValue
    #endif
}
