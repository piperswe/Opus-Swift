@_spi(CCompatibility) import Opus
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@_cdecl("opus_dred_decoder_get_size")
public func dredDecoderSize() -> Int32 { 4 }

@_cdecl("opus_dred_decoder_init")
public func dredDecoderInit(_ decoder: UnsafeMutablePointer<UInt32>?) -> Int32 {
    guard let decoder else { return OpusError.badArgument.rawValue }
    decoder.pointee = 0xD8EDDEC0
    return 0
}

@_cdecl("opus_dred_decoder_create")
public func dredDecoderCreate(_ error: UnsafeMutablePointer<Int32>?) -> UnsafeMutableRawPointer? {
    guard let ptr = malloc(4) else { error?.pointee = OpusError.allocationFailure.rawValue; return nil }
    error?.pointee = 0
    _ = dredDecoderInit(ptr.assumingMemoryBound(to: UInt32.self))
    return ptr
}

@_cdecl("opus_dred_decoder_destroy")
public func dredDecoderDestroy(_ state: UnsafeMutableRawPointer?) { free(state) }

@_cdecl("opus_dred_get_size")
public func dredSize() -> Int32 {
    #if DRED
    let latentWords = 26*21, featureWords = 26*80
    return Int32((22+latentWords+featureWords)*MemoryLayout<UInt32>.stride)
    #else
    return 0
    #endif
}

@_cdecl("opus_dred_alloc")
public func dredAlloc(_ error: UnsafeMutablePointer<Int32>?) -> UnsafeMutableRawPointer? {
    let size = dredSize()
    guard size > 0 else { error?.pointee = OpusError.unimplemented.rawValue; return nil }
    guard let ptr = calloc(1,Int(size)) else { error?.pointee = OpusError.allocationFailure.rawValue; return nil }
    error?.pointee = 0
    return ptr
}

@_cdecl("opus_dred_free")
public func dredFree(_ state: UnsafeMutableRawPointer?) { free(state) }

@_cdecl("opus_dred_parse")
public func dredParse(_ decoder: UnsafePointer<UInt32>?, _ storage: UnsafeMutablePointer<UInt32>?, _ data: UnsafePointer<UInt8>?,
                      _ length: Int32, _ maximum: Int32, _ rate: Int32, _ end: UnsafeMutablePointer<Int32>?, _ deferred: Int32) -> Int32 {
    #if DRED
    guard decoder?.pointee == 0xD8EDDEC0, let storage, let data, length >= 0 else { return OpusError.badArgument.rawValue }
    storage[0] = 0
    do {
        let bytes = Array(UnsafeBufferPointer(start: data,count: Int(length)))
        guard let parsed = try OpusRedundancy.parse(bytes,maximumSamples: Int(maximum),sampleRate: Int(rate)) else {
            end?.pointee = 0; return 0
        }
        parsed.save(to: storage)
        if deferred == 0 { try OpusRedundancy.processStored(storage) }
        end?.pointee = Int32(parsed.endOffset)
        return Int32(parsed.sampleCount)
    } catch let error as OpusError { return error.rawValue }
    catch { return OpusError.internalError.rawValue }
    #else
    return OpusError.unimplemented.rawValue
    #endif
}

@_cdecl("opus_dred_process")
public func dredProcess(_ decoder: UnsafePointer<UInt32>?, _ src: UnsafePointer<UInt32>?, _ dst: UnsafeMutablePointer<UInt32>?) -> Int32 {
    #if DRED
    guard decoder?.pointee == 0xD8EDDEC0, let src, let dst, src[0] == 1 || src[0] == 2 else { return OpusError.badArgument.rawValue }
    if UnsafePointer(dst) != src { _ = memmove(dst,src,Int(dredSize())) }
    do { try OpusRedundancy.processStored(dst); return 0 }
    catch { return OpusError.internalError.rawValue }
    #else
    return OpusError.unimplemented.rawValue
    #endif
}

private func dredDecode<T>(_ state: UnsafeMutablePointer<UInt32>?, _ data: UnsafePointer<UInt32>?, _ offset: Int32,
                           _ pcm: UnsafeMutablePointer<T>?, _ size: Int32, convert: (Float) -> T) -> Int32 {
    #if DRED
    guard let state, let pcm, size > 0 else { return OpusError.badArgument.rawValue }
    do {
        var decoder = try OpusDecoder(restoring: state+1)
        let frame: [Float]
        if let data, data[0] == 2 {
            let values = UnsafeBufferPointer(start: data+22+26*21,count: 80*Int(data[2])).map(Float.init(bitPattern:))
            frame = try decoder.recoverDRED(samples: Int(size),features: values,frameOffset: Int(Int32(bitPattern: data[1])),offset: Int(offset))
        } else { frame = try decoder.recoverFloat(samples: Int(size)) }
        pcm.update(from: frame.map(convert),count: frame.count)
        decoder.save(to: state+1)
        return size
    } catch let error as OpusError { return error.rawValue }
    catch { return OpusError.internalError.rawValue }
    #else
    return OpusError.unimplemented.rawValue
    #endif
}

@_cdecl("opus_decoder_dred_decode")
public func dredDecode16(_ state: UnsafeMutablePointer<UInt32>?, _ data: UnsafePointer<UInt32>?, _ offset: Int32,
                         _ pcm: UnsafeMutablePointer<Int16>?, _ size: Int32) -> Int32 {
    dredDecode(state,data,offset,pcm,size) { Int16(clamping: Int((max(-1,min(1,$0))*32768).rounded(.toNearestOrEven))) }
}

@_cdecl("opus_decoder_dred_decode_float")
public func dredDecodeFloat(_ state: UnsafeMutablePointer<UInt32>?, _ data: UnsafePointer<UInt32>?, _ offset: Int32,
                            _ pcm: UnsafeMutablePointer<Float>?, _ size: Int32) -> Int32 {
    dredDecode(state,data,offset,pcm,size) { $0 }
}
