@_spi(CCompatibility) import Opus
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@_cdecl("opus_decoder_get_size")
public func decoderSize(_ channels: Int32) -> Int32 {
    guard (1...2).contains(channels) else { return 0 }
    // One additional word holds the upstream decoder complexity control.
    return Int32((1 + OpusDecoder.storageWords(channels: Int(channels))) * MemoryLayout<UInt32>.stride)
}

@_cdecl("opus_decoder_init")
public func decoderInit(_ memory: UnsafeMutablePointer<UInt32>?, _ rate: Int32, _ channels: Int32) -> Int32 {
    guard let memory else { return OpusError.badArgument.rawValue }
    do {
        let decoder = try OpusDecoder(sampleRate: Int(rate), channels: Int(channels))
        memory.pointee = 0
        decoder.save(to: memory+1)
        return 0
    } catch { return OpusError.badArgument.rawValue }
}

@_cdecl("opus_decoder_create")
public func decoderCreate(_ rate: Int32, _ channels: Int32, _ error: UnsafeMutablePointer<Int32>?) -> UnsafeMutableRawPointer? {
    let size = decoderSize(channels)
    guard size > 0 else { error?.pointee = OpusError.badArgument.rawValue; return nil }
    guard let memory = malloc(Int(size)) else { error?.pointee = OpusError.allocationFailure.rawValue; return nil }
    let result = decoderInit(memory.assumingMemoryBound(to: UInt32.self), rate, channels)
    error?.pointee = result
    if result != 0 { free(memory); return nil }
    return memory
}

@_cdecl("opus_decoder_destroy")
public func decoderDestroy(_ memory: UnsafeMutableRawPointer?) { free(memory) }

@_cdecl("opus_decoder_get_nb_samples")
public func decoderSamples(_ state: UnsafePointer<UInt32>, _ data: UnsafePointer<UInt8>?, _ length: Int32) -> Int32 {
    sampleCount(data, length, Int32(state[1]))
}

private func decode<T>(_ state: UnsafeMutablePointer<UInt32>?, _ data: UnsafePointer<UInt8>?, _ length: Int32,
                       _ pcm: UnsafeMutablePointer<T>?, _ frameSize: Int32, _ fec: Int32,
                       recover: (inout OpusDecoder, Int, [UInt8]?) throws -> [T],
                       using operation: (inout OpusDecoder, [UInt8], UnsafeMutableBufferPointer<T>) throws -> Int) -> Int32 {
    guard let state, let pcm, (length >= 0 || data == nil), frameSize > 0, fec == 0 || fec == 1 else { return OpusError.badArgument.rawValue }
    do {
        var decoder = try OpusDecoder(restoring: state+1)
        let packet = data.flatMap { length > 0 ? Array(UnsafeBufferPointer(start: $0,count: Int(length))) : nil }
        let buffer = UnsafeMutableBufferPointer(start: pcm,count: Int(frameSize)*decoder.channels)
        let count: Int
        if let packet, fec == 0 { count = try operation(&decoder,packet,buffer) }
        else {
            let samples = try recover(&decoder,Int(frameSize),packet)
            _ = buffer.update(from: samples)
            count = samples.count/decoder.channels
        }
        decoder.save(to: state+1)
        return Int32(count)
    } catch let error as OpusError { return error.rawValue }
    catch { return OpusError.internalError.rawValue }
}

@_cdecl("opus_decode")
public func decode16(_ state: UnsafeMutablePointer<UInt32>?, _ data: UnsafePointer<UInt8>?, _ length: Int32,
                     _ pcm: UnsafeMutablePointer<Int16>?, _ size: Int32, _ fec: Int32) -> Int32 {
    decode(state,data,length,pcm,size,fec,recover: { try $0.recoverInt16(samples: $1,from: $2) }) { try $0.decode($1,into: $2) }
}

@_cdecl("opus_decode_float")
public func decodeFloat(_ state: UnsafeMutablePointer<UInt32>?, _ data: UnsafePointer<UInt8>?, _ length: Int32,
                        _ pcm: UnsafeMutablePointer<Float>?, _ size: Int32, _ fec: Int32) -> Int32 {
    decode(state,data,length,pcm,size,fec,recover: { try $0.recoverFloat(samples: $1,from: $2) }) { try $0.decode($1,into: $2) }
}

@_cdecl("swift_opus_decoder_control")
public func decoderControl(_ state: UnsafeMutablePointer<UInt32>?, _ request: Int32,
                           _ value: Int32, _ output: UnsafeMutablePointer<Int32>?) -> Int32 {
    guard let state, var decoder = try? OpusDecoder(restoring: state+1) else { return OpusError.badArgument.rawValue }
    let result: Int32
    switch request {
    case 4009: result = decoder.bandwidth?.rawValue ?? 0
    case 4011: result = Int32(decoder.complexity)
    case 4029: result = Int32(decoder.sampleRate)
    case 4031: result = Int32(bitPattern: decoder.finalRange)
    case 4033: result = Int32(decoder.pitch)
    case 4039: result = Int32(decoder.lastPacketDuration)
    case 4045: result = Int32(decoder.gainQ8)
    case 4047: result = decoder.phaseInversionDisabled ? 1 : 0
    case 4010:
        guard (0...10).contains(value) else { return OpusError.badArgument.rawValue }
        try? decoder.setComplexity(Int(value))
        decoder.save(to: state+1); return 0
    case 4028: decoder.reset(); decoder.save(to: state+1); return 0
    case 4034:
        guard let gain = Int16(exactly: value) else { return OpusError.badArgument.rawValue }
        decoder.gainQ8 = gain; decoder.save(to: state+1); return 0
    case 4046:
        guard value == 0 || value == 1 else { return OpusError.badArgument.rawValue }
        decoder.phaseInversionDisabled = value != 0; decoder.save(to: state+1); return 0
    default: return OpusError.unimplemented.rawValue
    }
    guard let output else { return OpusError.badArgument.rawValue }
    output.pointee = result
    return 0
}
