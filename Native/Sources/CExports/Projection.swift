@_spi(CCompatibility) import Opus
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@_cdecl("opus_projection_decoder_get_size")
public func projectionSize(_ channels: Int32,_ streams: Int32,_ coupled: Int32) -> Int32 {
    let size = multistreamSize(streams,coupled)
    guard size > 0, (1...255).contains(channels) else { return 0 }
    let elements = channels*(streams+coupled)
    guard elements*2 <= 65004 else { return 0 }
    return size+(1+elements)*4
}

@_cdecl("swift_opus_projection_multistream")
public func projectionState(_ state: UnsafeMutablePointer<UInt32>) -> UnsafeMutablePointer<UInt32> { state+1+Int(state[0]) }

@_cdecl("opus_projection_decoder_init")
public func projectionInit(_ state: UnsafeMutablePointer<UInt32>?,_ rate: Int32,_ channels: Int32,_ streams: Int32,
                           _ coupled: Int32,_ matrix: UnsafePointer<UInt8>?,_ bytes: Int32) -> Int32 {
    guard let state, let matrix, projectionSize(channels,streams,coupled) > 0,
          bytes == 2*channels*(streams+coupled) else { return OpusError.badArgument.rawValue }
    state[0] = UInt32(bytes/2)
    for i in 0..<Int(bytes/2) { state[i+1] = UInt32(matrix[2*i]) | UInt32(matrix[2*i+1]) << 8 }
    let map = (0..<channels).map(UInt8.init)
    return multistreamInit(projectionState(state),rate,channels,streams,coupled,map)
}

@_cdecl("opus_projection_decoder_create")
public func projectionCreate(_ rate: Int32,_ channels: Int32,_ streams: Int32,_ coupled: Int32,
                             _ matrix: UnsafePointer<UInt8>?,_ bytes: Int32,_ error: UnsafeMutablePointer<Int32>?) -> UnsafeMutableRawPointer? {
    let size = projectionSize(channels,streams,coupled)
    guard size > 0, let st = malloc(Int(size)) else { error?.pointee = OpusError.allocationFailure.rawValue; return nil }
    let status = projectionInit(st.assumingMemoryBound(to: UInt32.self),rate,channels,streams,coupled,matrix,bytes)
    error?.pointee = status
    if status != 0 { free(st); return nil }
    return st
}

@_cdecl("opus_projection_decoder_destroy")
public func projectionDestroy(_ st: UnsafeMutableRawPointer?) { free(st) }

private func projectionDecode<T>(_ words: UnsafeMutablePointer<UInt32>?,_ data: UnsafePointer<UInt8>?,_ length: Int32,
                                 _ output: UnsafeMutablePointer<T>?,_ frames: Int32,_ fec: Int32,
                                 recover: (inout ProjectionDecoder,Int,[UInt8]?) throws -> [T],
                                 decode: (inout ProjectionDecoder,[UInt8]) throws -> [T]) -> Int32 {
    guard let words, let output, frames > 0, length >= 0, (0...1).contains(fec) else { return OpusError.badArgument.rawValue }
    do {
        let ms = projectionState(words)
        let decoder = try MultistreamDecoder(restoring: ms)
        let matrix = UnsafeBufferPointer(start: words+1,count: Int(words[0])).map(Int16.init(truncatingIfNeeded:))
        var projection = ProjectionDecoder(decoder: decoder,matrix: matrix)
        let bytes = data.flatMap { length > 0 ? Array(UnsafeBufferPointer(start: $0,count: Int(length))) : nil }
        let pcm: [T]
        if let bytes, fec == 0 { pcm = try decode(&projection,bytes) }
        else {
            let samples = min(Int(frames), decoder.sampleRate * 120 / 1000)
            pcm = try recover(&projection,samples,bytes)
        }
        let count = pcm.count/decoder.channels
        guard count <= Int(frames) else { throw OpusError.bufferTooSmall }
        output.update(from: pcm,count: pcm.count)
        projection.decoder.save(to: ms)
        return Int32(count)
    } catch let error as OpusError { return error.rawValue }
    catch { return OpusError.internalError.rawValue }
}

@_cdecl("opus_projection_decode")
public func projectionInt16(_ st: UnsafeMutablePointer<UInt32>?,_ bytes: UnsafePointer<UInt8>?,_ length: Int32,
                            _ pcm: UnsafeMutablePointer<Int16>?,_ frames: Int32,_ fec: Int32) -> Int32 {
    projectionDecode(st,bytes,length,pcm,frames,fec,recover: { try $0.recoverInt16(samples: $1,from: $2) }) { try $0.decodeInt16($1) }
}

@_cdecl("opus_projection_decode_float")
public func projectionFloat(_ st: UnsafeMutablePointer<UInt32>?,_ bytes: UnsafePointer<UInt8>?,_ length: Int32,
                            _ pcm: UnsafeMutablePointer<Float>?,_ frames: Int32,_ fec: Int32) -> Int32 {
    projectionDecode(st,bytes,length,pcm,frames,fec,recover: { try $0.recoverFloat(samples: $1,from: $2) }) { try $0.decodeFloat($1) }
}
