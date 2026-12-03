@_spi(CCompatibility) import Opus
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@_cdecl("opus_encoder_get_size")
public func encoderSize(_ channels: Int32) -> Int32 {
    (1...2).contains(channels) ? Int32(OpusEncoder.storageWords*4) : 0
}

@_cdecl("opus_encoder_init")
public func encoderInit(_ state: UnsafeMutablePointer<UInt32>?, _ rate: Int32, _ channels: Int32, _ application: Int32) -> Int32 {
    guard let state, let application = OpusApplication(rawValue: application),
          var encoder = try? OpusEncoder(sampleRate: Int(rate),channels: Int(channels),application: application) else { return OpusError.badArgument.rawValue }
    try? encoder.setRateControl(.automatic)
    encoder.variableBitrate = true; encoder.constrainedVariableBitrate = true
    encoder.save(to: state)
    return 0
}

@_cdecl("opus_encoder_create")
public func encoderCreate(_ rate: Int32, _ channels: Int32, _ app: Int32, _ error: UnsafeMutablePointer<Int32>?) -> UnsafeMutableRawPointer? {
    let size = encoderSize(channels)
    guard size > 0 else { error?.pointee = OpusError.badArgument.rawValue; return nil }
    guard let state = malloc(Int(size)) else { error?.pointee = OpusError.allocationFailure.rawValue; return nil }
    let status = encoderInit(state.assumingMemoryBound(to: UInt32.self),rate,channels,app)
    error?.pointee = status
    if status != 0 { free(state); return nil }
    return state
}

@_cdecl("opus_encoder_destroy")
public func encoderDestroy(_ state: UnsafeMutableRawPointer?) { free(state) }

private func encode<T>(_ state: UnsafeMutablePointer<UInt32>?, _ input: UnsafePointer<T>?, _ frames: Int32,
                       _ packet: UnsafeMutablePointer<UInt8>?, _ capacity: Int32,
                       using operation: (inout OpusEncoder,UnsafeBufferPointer<T>,UnsafeMutableBufferPointer<UInt8>) throws -> Int) -> Int32 {
    guard let state, let input, let packet, frames > 0, capacity > 0 else { return OpusError.badArgument.rawValue }
    do {
        var encoder = try OpusEncoder(restoring: state)
        let consumed = encoder.frameDuration.samples(at: encoder.sampleRate) ?? Int(frames)
        guard Int(frames) >= consumed, consumed <= encoder.sampleRate*120/1000 else { throw OpusError.badArgument }
        let analysisSize = min(Int(frames),95*(encoder.sampleRate/50))
        let pcm = UnsafeBufferPointer(start: input,count: analysisSize*encoder.channels)
        let result = try operation(&encoder,pcm,.init(start: packet,count: Int(capacity)))
        encoder.save(to: state)
        return Int32(result)
    } catch let error as OpusError { return error.rawValue }
    catch { return OpusError.internalError.rawValue }
}

@_cdecl("opus_encode")
public func encodeInt16(_ state: UnsafeMutablePointer<UInt32>?,_ pcm: UnsafePointer<Int16>?,_ frames: Int32,
                        _ packet: UnsafeMutablePointer<UInt8>?,_ capacity: Int32) -> Int32 {
    encode(state,pcm,frames,packet,capacity) { try $0.encode($1,into: $2) }
}

@_cdecl("opus_encode_float")
public func encodeFloat(_ state: UnsafeMutablePointer<UInt32>?,_ pcm: UnsafePointer<Float>?,_ frames: Int32,
                        _ packet: UnsafeMutablePointer<UInt8>?,_ capacity: Int32) -> Int32 {
    encode(state,pcm,frames,packet,capacity) { try $0.encode($1,into: $2) }
}

@_cdecl("swift_opus_encoder_control")
public func encoderControl(_ state: UnsafeMutablePointer<UInt32>?,_ request: Int32,_ value: Int32,
                           _ out: UnsafeMutablePointer<Int32>?) -> Int32 {
    guard let state, var encoder = try? OpusEncoder(restoring: state) else { return OpusError.badArgument.rawValue }
    let result: Int32
    switch request {
    case 4014:
        guard (try? encoder.setExpectedLossPercent(Int(value))) != nil else { return OpusError.badArgument.rawValue }
        encoder.save(to: state); return 0
    case 4015: result = Int32(encoder.expectedLossPercent)
    #if DRED
    case 4050:
        guard (try? encoder.setRedundancyDuration(Int(value))) != nil else { return OpusError.badArgument.rawValue }
        encoder.save(to: state); return 0
    case 4051: result = Int32(encoder.redundancyDuration)
    #endif
    case 11002:
        guard [-1000,1000,1001,1002].contains(value) else { return OpusError.badArgument.rawValue }
        encoder.forcedMode = value == -1000 ? nil : ([OpusMode.silk,.hybrid,.celt][Int(value-1000)])
        encoder.save(to: state); return 0
    case 4000:
        guard let app = OpusApplication(rawValue: value), (try? encoder.setApplication(app)) != nil else { return OpusError.badArgument.rawValue }
        encoder.save(to: state); return 0
    case 4004,4008:
        if request == 4008 && value == -1000 { encoder.requestedBandwidth = nil }
        else {
            guard let bandwidth = OpusBandwidth(rawValue: value) else { return OpusError.badArgument.rawValue }
            if request == 4008 { encoder.requestedBandwidth = bandwidth } else { encoder.maximumBandwidth = bandwidth }
        }
        encoder.save(to: state); return 0
    case 4005: result = encoder.maximumBandwidth.rawValue
    case 4009: result = encoder.bandwidth.rawValue
    case 4010:
        guard (try? encoder.setComplexity(Int(value))) != nil else { return OpusError.badArgument.rawValue }
        encoder.save(to: state); return 0
    case 4011: result = Int32(encoder.complexity)
    case 4022:
        guard (try? encoder.setForcedChannels(value == -1000 ? nil : Int(value))) != nil else { return OpusError.badArgument.rawValue }
        encoder.save(to: state); return 0
    case 4023: result = Int32(encoder.forcedChannels ?? -1000)
    case 4024:
        guard let signal = OpusSignal(rawValue: value) else { return OpusError.badArgument.rawValue }
        encoder.signal = signal; encoder.save(to: state); return 0
    case 4025: result = encoder.signal.rawValue
    case 4016,4042,4046:
        guard value == 0 || value == 1 else { return OpusError.badArgument.rawValue }
        if request == 4016 { encoder.discontinuousTransmission = value == 1 }
        if request == 4042 { encoder.predictionDisabled = value == 1 }
        if request == 4046 { encoder.phaseInversionDisabled = value == 1 }
        encoder.save(to: state); return 0
    case 4017: result = encoder.discontinuousTransmission ? 1 : 0
    case 4043: result = encoder.predictionDisabled ? 1 : 0
    case 4047: result = encoder.phaseInversionDisabled ? 1 : 0
    case 4049: result = encoder.inDTX ? 1 : 0
    case 4036:
        guard (try? encoder.setLSBDepth(Int(value))) != nil else { return OpusError.badArgument.rawValue }
        encoder.save(to: state); return 0
    case 4037: result = Int32(encoder.lsbDepth)
    case 4040:
        guard let duration = OpusFrameDuration(rawValue: value) else { return OpusError.badArgument.rawValue }
        encoder.frameDuration = duration; encoder.save(to: state); return 0
    case 4041: result = encoder.frameDuration.rawValue
    case 4012:
        guard let fec = OpusFEC(rawValue: value) else { return OpusError.badArgument.rawValue }
        encoder.fec = fec; encoder.save(to: state); return 0
    case 4001: result = encoder.application.rawValue
    case 4003: result = Int32(encoder.bitrate)
    case 4007: result = encoder.variableBitrate ? 1 : 0
    case 4013: result = encoder.fec.rawValue
    case 4021: result = encoder.constrainedVariableBitrate ? 1 : 0
    case 4027: result = Int32(encoder.lookahead)
    case 4029: result = Int32(encoder.sampleRate)
    case 4031: result = Int32(bitPattern: encoder.finalRange)
    case 4002:
        let control: OpusRateControl = value == -1000 ? .automatic : (value == -1 ? .maximum : .bitsPerSecond(Int(value)))
        guard (try? encoder.setRateControl(control)) != nil else { return OpusError.badArgument.rawValue }
        encoder.save(to: state); return 0
    case 4006,4020:
        guard value == 0 || value == 1 else { return OpusError.badArgument.rawValue }
        if request == 4006 { encoder.variableBitrate = value == 1 }
        else { encoder.constrainedVariableBitrate = value == 1 }
        encoder.save(to: state); return 0
    case 4028: encoder.reset(); encoder.save(to: state); return 0
    default: return OpusError.unimplemented.rawValue
    }
    guard let out else { return OpusError.badArgument.rawValue }
    out.pointee = result
    return 0
}
