@_spi(CCompatibility) import Opus
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@_cdecl("opus_multistream_decoder_get_size")
public func multistreamSize(_ streams: Int32,_ coupled: Int32) -> Int32 {
    guard (1...255).contains(streams),(0...streams).contains(coupled),streams+coupled <= 255 else { return 0 }
    return Int32(MultistreamDecoder.decoderOffset(index: Int(streams),coupled: Int(coupled))*4)
}

@_cdecl("opus_multistream_decoder_init")
public func multistreamInit(_ state: UnsafeMutablePointer<UInt32>?,_ rate: Int32,_ channels: Int32,
                            _ streams: Int32,_ coupled: Int32,_ mapping: UnsafePointer<UInt8>?) -> Int32 {
    guard let mapping, let state, (1...255).contains(channels) else { return OpusError.badArgument.rawValue }
    do {
        let decoder = try MultistreamDecoder(sampleRate: Int(rate),streams: Int(streams),coupledStreams: Int(coupled),
                                         mapping: Array(UnsafeBufferPointer(start: mapping,count: Int(channels))))
        decoder.save(to: state,initializing: true)
        return 0
    } catch { return OpusError.badArgument.rawValue }
}

@_cdecl("opus_multistream_decoder_create")
public func multistreamCreate(_ rate: Int32,_ channels: Int32,_ streams: Int32,_ coupled: Int32,
                              _ mapping: UnsafePointer<UInt8>?,_ error: UnsafeMutablePointer<Int32>?) -> UnsafeMutableRawPointer? {
    let size = multistreamSize(streams,coupled)
    guard size > 0 else { error?.pointee = OpusError.badArgument.rawValue; return nil }
    guard let st = malloc(Int(size)) else { error?.pointee = OpusError.allocationFailure.rawValue; return nil }
    let result = multistreamInit(st.assumingMemoryBound(to: UInt32.self),rate,channels,streams,coupled,mapping)
    error?.pointee = result
    if result != 0 { free(st); return nil }
    return st
}

@_cdecl("opus_multistream_decoder_destroy")
public func multistreamDestroy(_ st: UnsafeMutableRawPointer?) { free(st) }

@_cdecl("swift_opus_subdecoder")
public func subdecoder(_ state: UnsafeMutablePointer<UInt32>,_ index: Int32) -> UnsafeMutablePointer<UInt32>? {
    guard index >= 0 && index < Int32(state[2]) else { return nil }
    return state+MultistreamDecoder.decoderOffset(index: Int(index),coupled: Int(state[3]))
}

private func multistreamDecode<T>(_ words: UnsafeMutablePointer<UInt32>?,_ data: UnsafePointer<UInt8>?,_ length: Int32,
                                  _ output: UnsafeMutablePointer<T>?,_ frames: Int32,_ fec: Int32,
                                  recover: (inout MultistreamDecoder,Int,[UInt8]?) throws -> [T],
                                  using decode: (inout MultistreamDecoder,[UInt8]) throws -> [T]) -> Int32 {
    guard let words, let output, frames > 0, length >= 0, (0...1).contains(fec) else { return OpusError.badArgument.rawValue }
    do {
        var decoder = try MultistreamDecoder(restoring: words)
        let bytes = data.flatMap { length > 0 ? Array(UnsafeBufferPointer(start: $0,count: Int(length))) : nil }
        let pcm: [T]
        if let bytes, fec == 0 { pcm = try decode(&decoder,bytes) }
        else {
            let samples = min(Int(frames), decoder.sampleRate * 120 / 1000)
            pcm = try recover(&decoder,samples,bytes)
        }
        let count = pcm.count/decoder.channels
        guard count <= Int(frames) else { throw OpusError.bufferTooSmall }
        output.update(from: pcm,count: pcm.count)
        decoder.save(to: words)
        return Int32(count)
    } catch let error as OpusError { return error.rawValue }
    catch { return OpusError.internalError.rawValue }
}

@_cdecl("opus_multistream_decode")
public func msInt16(_ state: UnsafeMutablePointer<UInt32>?,_ data: UnsafePointer<UInt8>?,_ length: Int32,
                    _ output: UnsafeMutablePointer<Int16>?,_ frames: Int32,_ fec: Int32) -> Int32 {
    multistreamDecode(state,data,length,output,frames,fec,recover: { try $0.recoverInt16(samples: $1,from: $2) }) { try $0.decodeInt16($1) }
}

@_cdecl("opus_multistream_decode_float")
public func msFloat(_ state: UnsafeMutablePointer<UInt32>?,_ data: UnsafePointer<UInt8>?,_ length: Int32,
                    _ output: UnsafeMutablePointer<Float>?,_ frames: Int32,_ fec: Int32) -> Int32 {
    multistreamDecode(state,data,length,output,frames,fec,recover: { try $0.recoverFloat(samples: $1,from: $2) }) { try $0.decodeFloat($1) }
}
