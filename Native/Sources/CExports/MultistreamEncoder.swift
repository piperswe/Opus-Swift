@_spi(CCompatibility) import Opus
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

private typealias State = UnsafeMutablePointer<UInt32>
private typealias ResultPointer = UnsafeMutablePointer<Int32>

private func makeState(size: Int32, error: ResultPointer?, run: (State) -> Int32) -> UnsafeMutableRawPointer? {
    guard size > 0 else { error?.pointee = OpusError.badArgument.rawValue; return nil }
    guard let raw = malloc(Int(size)) else { error?.pointee = OpusError.allocationFailure.rawValue; return nil }
    let result = run(raw.assumingMemoryBound(to: UInt32.self))
    error?.pointee = result
    if result != 0 { free(raw); return nil }
    return raw
}

private func configure(_ application: Int32, perform: (OpusApplication) throws -> Void) -> Int32 {
    guard let application = OpusApplication(rawValue: application) else { return OpusError.badArgument.rawValue }
    do { try perform(application); return 0 }
    catch let error as OpusError { return error.rawValue }
    catch { return OpusError.internalError.rawValue }
}

@_cdecl("opus_multistream_encoder_get_size")
public func msEncoderSize(_ streams: Int32, _ coupled: Int32) -> Int32 {
    guard (1...255).contains(streams), (0...streams).contains(coupled), streams+coupled <= 255 else { return 0 }
    return Int32(MultistreamEncoder.encoderOffset(Int(streams))*4)
}

@_cdecl("opus_multistream_surround_encoder_get_size")
public func surroundSize(_ channels: Int32, _ family: Int32) -> Int32 {
    guard let layout = try? OpusChannelLayout(channels: Int(channels), mappingFamily: Int(family)) else { return 0 }
    return msEncoderSize(Int32(layout.streams), Int32(layout.coupledStreams)) + (family == 1 && channels > 2 ? 121*channels*4 : 0)
}

@_cdecl("opus_multistream_encoder_init")
public func msEncoderInit(_ state: UnsafeMutablePointer<UInt32>?, _ rate: Int32, _ channels: Int32, _ streams: Int32,
                   _ coupled: Int32, _ mapping: UnsafePointer<UInt8>?, _ application: Int32) -> Int32 {
    guard let state, let mapping, (1...255).contains(channels) else { return OpusError.badArgument.rawValue }
    return configure(application) { app in
        let layout = try OpusChannelLayout(streams: Int(streams), coupledStreams: Int(coupled),
                                          mapping: Array(UnsafeBufferPointer(start: mapping, count: Int(channels))))
        var encoder = try MultistreamEncoder(sampleRate: Int(rate), layout: layout, bitrate: 64000*layout.streams,application: app)
        encoder.variableBitrate = true; encoder.constrainedVariableBitrate = true
        try encoder.setRateControl(.automatic)
        encoder.save(to: state)
    }
}

@_cdecl("opus_multistream_surround_encoder_init")
public func surroundInit(_ state: UnsafeMutablePointer<UInt32>?, _ rate: Int32, _ channels: Int32, _ family: Int32,
                  _ streams: UnsafeMutablePointer<Int32>?, _ coupled: UnsafeMutablePointer<Int32>?,
                  _ map: UnsafeMutablePointer<UInt8>?, _ application: Int32) -> Int32 {
    guard let state, let streams, let coupled, let map else { return OpusError.badArgument.rawValue }
    return configure(application) { app in
        let layout = try OpusChannelLayout(channels: Int(channels), mappingFamily: Int(family))
        var encoder = try MultistreamEncoder(sampleRate: Int(rate), layout: layout, bitrate: 64000*layout.streams,application: app)
        encoder.variableBitrate = true; encoder.constrainedVariableBitrate = true
        try encoder.setRateControl(.automatic)
        encoder.save(to: state)
        streams.pointee = Int32(layout.streams)
        coupled.pointee = Int32(layout.coupledStreams)
        map.update(from: layout.mapping, count: layout.mapping.count)
    }
}

@_cdecl("opus_multistream_encoder_create")
public func msEncoderCreate(_ rate: Int32, _ channels: Int32, _ streams: Int32, _ coupled: Int32,
                     _ mapping: UnsafePointer<UInt8>?, _ application: Int32,
                     _ error: UnsafeMutablePointer<Int32>?) -> UnsafeMutableRawPointer? {
    makeState(size: msEncoderSize(streams,coupled), error: error) {
        msEncoderInit($0,rate,channels,streams,coupled,mapping,application)
    }
}

@_cdecl("opus_multistream_surround_encoder_create")
public func surroundCreate(_ rate: Int32, _ channels: Int32, _ family: Int32, _ streams: UnsafeMutablePointer<Int32>?,
                    _ coupled: UnsafeMutablePointer<Int32>?, _ map: UnsafeMutablePointer<UInt8>?,
                    _ app: Int32, _ error: UnsafeMutablePointer<Int32>?) -> UnsafeMutableRawPointer? {
    makeState(size: surroundSize(channels,family), error: error) {
        surroundInit($0,rate,channels,family,streams,coupled,map,app)
    }
}

@_cdecl("opus_multistream_encoder_destroy")
public func msEncoderDestroy(_ state: UnsafeMutableRawPointer?) { free(state) }

@_cdecl("opus_projection_ambisonics_encoder_get_size")
public func projectionEncoderSize(_ channels: Int32, _ family: Int32) -> Int32 {
    guard family == 3, [4,6,9,11,16,18,25,27,36,38].contains(channels) else { return 0 }
    return msEncoderSize((channels+1)/2,channels/2)
}

@_cdecl("opus_projection_ambisonics_encoder_init")
public func projectionEncoderInit(_ state: UnsafeMutablePointer<UInt32>?, _ rate: Int32, _ channels: Int32, _ family: Int32,
                           _ streams: UnsafeMutablePointer<Int32>?, _ coupled: UnsafeMutablePointer<Int32>?, _ app: Int32) -> Int32 {
    guard let state, let streams, let coupled, projectionEncoderSize(channels,family) > 0 else { return OpusError.badArgument.rawValue }
    return configure(app) { application in
        var encoder = try ProjectionEncoder(sampleRate: Int(rate), channels: Int(channels), bitrate: 64000*Int((channels+1)/2),application: application)
        encoder.variableBitrate = true; encoder.constrainedVariableBitrate = true
        try encoder.setRateControl(.automatic)
        encoder.save(to: state)
        streams.pointee = Int32(encoder.streams)
        coupled.pointee = Int32(encoder.coupledStreams)
    }
}

@_cdecl("opus_projection_ambisonics_encoder_create")
public func projectionEncoderCreate(_ rate: Int32, _ channels: Int32, _ family: Int32,
                             _ streams: UnsafeMutablePointer<Int32>?, _ coupled: UnsafeMutablePointer<Int32>?,
                             _ app: Int32, _ error: UnsafeMutablePointer<Int32>?) -> UnsafeMutableRawPointer? {
    makeState(size: projectionEncoderSize(channels,family), error: error) {
        projectionEncoderInit($0,rate,channels,family,streams,coupled,app)
    }
}

@_cdecl("opus_projection_encoder_destroy")
public func projectionEncoderDestroy(_ st: UnsafeMutableRawPointer?) { free(st) }

private func encode<T>(_ state: State?, _ input: UnsafePointer<T>?, _ frames: Int32,
                       _ output: UnsafeMutablePointer<UInt8>?, _ capacity: Int32,
                       using operation: (State, [T], Int) throws -> [UInt8]) -> Int32 {
    guard let state, let input, let output, frames > 0, frames <= 6*(state[0]/50), capacity > 0 else {
        return OpusError.badArgument.rawValue
    }
    do {
        let pcm = Array(UnsafeBufferPointer(start: input, count: Int(frames)*Int(state[1])))
        let packet = try operation(state, pcm, Int(capacity))
        output.update(from: packet, count: packet.count)
        return Int32(packet.count)
    } catch let error as OpusError { return error.rawValue }
    catch { return OpusError.internalError.rawValue }
}

@_cdecl("opus_multistream_encode")
public func encodeMultistreamInt16(_ state: UnsafeMutablePointer<UInt32>?, _ input: UnsafePointer<Int16>?, _ frames: Int32,
                          _ output: UnsafeMutablePointer<UInt8>?, _ capacity: Int32) -> Int32 {
    encode(state,input,frames,output,capacity) { words, pcm, maximum in
        var encoder = try MultistreamEncoder(restoring: words)
        let packet = try encoder.encode(pcm, maximumBytes: maximum)
        encoder.save(to: words)
        return packet
    }
}

@_cdecl("opus_multistream_encode_float")
public func encodeMultistreamFloat(_ state: UnsafeMutablePointer<UInt32>?, _ input: UnsafePointer<Float>?, _ frames: Int32,
                          _ output: UnsafeMutablePointer<UInt8>?, _ capacity: Int32) -> Int32 {
    encode(state,input,frames,output,capacity) { words, pcm, maximum in
        var encoder = try MultistreamEncoder(restoring: words)
        let packet = try encoder.encode(pcm, maximumBytes: maximum)
        encoder.save(to: words)
        return packet
    }
}

@_cdecl("opus_projection_encode")
public func encodeProjectionInt16(_ state: UnsafeMutablePointer<UInt32>?, _ input: UnsafePointer<Int16>?, _ frames: Int32,
                          _ output: UnsafeMutablePointer<UInt8>?, _ capacity: Int32) -> Int32 {
    encode(state,input,frames,output,capacity) { words, pcm, maximum in
        var encoder = try ProjectionEncoder(restoring: words)
        let packet = try encoder.encode(pcm, maximumBytes: maximum)
        encoder.save(to: words)
        return packet
    }
}

@_cdecl("opus_projection_encode_float")
public func encodeProjectionFloat(_ state: UnsafeMutablePointer<UInt32>?, _ input: UnsafePointer<Float>?, _ frames: Int32,
                          _ output: UnsafeMutablePointer<UInt8>?, _ capacity: Int32) -> Int32 {
    encode(state,input,frames,output,capacity) { words, pcm, maximum in
        var encoder = try ProjectionEncoder(restoring: words)
        let packet = try encoder.encode(pcm, maximumBytes: maximum)
        encoder.save(to: words)
        return packet
    }
}

@_cdecl("swift_opus_subencoder")
public func subencoder(_ state: UnsafeMutablePointer<UInt32>, _ index: Int32) -> UnsafeMutablePointer<UInt32>? {
    guard index >= 0 && index < state[2] else { return nil }
    return state+MultistreamEncoder.encoderOffset(Int(index))
}

@_cdecl("swift_opus_ms_encoder_control")
public func msEncoderControl(_ state: UnsafeMutablePointer<UInt32>?, _ request: Int32, _ value: Int32,
                      _ out: UnsafeMutablePointer<Int32>?) -> Int32 {
    guard let state, var encoder = try? MultistreamEncoder(restoring: state) else { return OpusError.badArgument.rawValue }
    switch request {
    case 4002:
        let control: OpusRateControl = value == -1000 ? .automatic : (value == -1 ? .maximum : .bitsPerSecond(Int(value)))
        guard (try? encoder.setRateControl(control)) != nil else { return OpusError.badArgument.rawValue }
        encoder.save(to: state)
    case 4003,4031:
        guard let out else { return OpusError.badArgument.rawValue }
        out.pointee = request == 4003 ? Int32(encoder.bitrate) : Int32(bitPattern: encoder.finalRange)
    case 4028: encoder.reset(); encoder.save(to: state)
    default: return OpusError.unimplemented.rawValue
    }
    return 0
}

@_cdecl("swift_opus_projection_matrix")
public func projectionMatrix(_ state: UnsafePointer<UInt32>, _ request: Int32, _ out: UnsafeMutablePointer<Int32>?,
                      _ bytes: UnsafeMutablePointer<UInt8>?, _ size: Int32) -> Int32 {
    guard let encoder = try? ProjectionEncoder(restoring: state) else { return OpusError.invalidState.rawValue }
    switch request {
    case 6001,6003:
        guard let out else { return OpusError.badArgument.rawValue }
        out.pointee = Int32(request == 6001 ? encoder.demixingGainQ8 : encoder.demixingMatrix.count)
    case 6005:
        guard let bytes, Int(size) == encoder.demixingMatrix.count else { return OpusError.badArgument.rawValue }
        bytes.update(from: encoder.demixingMatrix,count: Int(size))
    default: return OpusError.unimplemented.rawValue
    }
    return 0
}
