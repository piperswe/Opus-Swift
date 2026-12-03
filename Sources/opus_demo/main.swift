import Foundation
import Opus
import OpusNeural
#if LossGen
import OpusLossGen
#endif

private func inputData(_ path: String) throws -> Data {
    do { return try Data(contentsOf: URL(fileURLWithPath: path),options: .mappedIfSafe) }
    catch { throw DemoError("Could not open input file \(path)") }
}

private func openOutput(_ path: String) throws -> FileHandle {
    let url = URL(fileURLWithPath: path)
    do {
        if !FileManager.default.fileExists(atPath: path) {
            guard FileManager.default.createFile(atPath: path,contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        }
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 0)
        return handle
    } catch { throw DemoError("Could not open output file \(path)") }
}

private struct Transmission {
    var lossPercent = 0
    #if LossGen
    private var simulator: LossGenerator?
    private var simulatedLoss: Float = -1

    mutating func simulate(_ percent: String) throws {
        guard let value = Float(percent), value.isFinite else { throw OpusError.badArgument }
        simulatedLoss = 0.01*value
        simulator = try LossGenerator()
    }
    #endif
    var trace: [Bool]?
    private var random = DemoRandom(seed: 1)
    private var index = 0, missing = 0
    private(set) var checkRange = false
    private let checkFirstRange = ProcessInfo.processInfo.environment["OPUS_CHECK_FIRST_RANGE"] == "1"
    private(set) var failedSamples = 0

    mutating func nextRandom() -> Int { random.next() }

    mutating func loadTrace(_ path: String) throws {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { throw DemoError("failed to open loss file \(path)") }
        trace = try text.split(whereSeparator: { $0.isWhitespace }).map {
            guard let n = Int($0) else { throw OpusError.badArgument }
            return n != 0
        }
    }

    mutating func receive(_ packet: [UInt8], decoder: inout OpusDecoder) throws -> [Int16] {
        let lost: Bool
        if let trace { lost = index < trace.count && trace[index] }
        else {
            #if LossGen
            if simulatedLoss >= 0, simulator != nil { lost = simulator!.sample(probability: simulatedLoss, random: &random) != 0 }
            else { lost = lossPercent > 0 && random.next()%100 < lossPercent }
            #else
            lost = lossPercent > 0 && random.next()%100 < lossPercent
            #endif
        }
        failedSamples = 0
        index += 1
        checkRange = !lost && !packet.isEmpty && missing == 0 && (index > 1 || checkFirstRange)
        if lost || packet.isEmpty { missing += 1; return [] }
        let duration = decoder.lastPacketDuration
        var pcm = [Int16]()
        if duration == 0 && missing > 0 {
            for _ in 0..<missing { report("error decoding frame: invalid argument") }
            failedSamples = missing
        }
        if missing > 0 && duration > 0 {
            let fec = (try? OpusPacket(packet).hasInBandFEC) ?? (PacketHeader(toc: packet[0]).mode != .celt)
            #if DRED
            let redundancy = try? OpusRedundancy.parse(packet, maximumSamples: min(48000, missing*duration),
                                                       sampleRate: decoder.sampleRate)
            #endif
            for distance in (1...missing).reversed() {
                do {
                    if distance == 1 && fec {
                        pcm += try decoder.recoverInt16(samples: duration, from: packet)
                        continue
                    }
                    #if DRED
                    if let redundancy, redundancy.sampleCount > 0 {
                        let recovered = try decoder.recoverFloat(samples: duration, redundancy: redundancy, offset: distance*duration)
                        pcm += recovered.map { Int16(clamping: Int((max(-1,min(1,$0))*32768).rounded(.toNearestOrEven))) }
                        continue
                    }
                    #endif
                    pcm += try decoder.recoverInt16(samples: duration)
                } catch let error as OpusError {
                    failedSamples -= Int(error.rawValue)
                    report("error decoding frame: \(error)")
                }
            }
        }
        missing = 0
        do { pcm += try decoder.decodeInt16(packet) }
        catch let error as OpusError {
            failedSamples -= Int(error.rawValue)
            report("error decoding frame: \(error)")
        }
        return pcm
    }
    func validateRange(_ expected: UInt32, actual: UInt32, frame: Int) throws {
        if checkRange && expected != 0 && actual != expected {
            throw DemoError(String(format: "Error: Range coder state mismatch between encoder and decoder in frame %d: 0x%8x vs 0x%8x",
                                   frame,expected,actual))
        }
    }

}

private func decode(_ args: [String]) throws {
    guard args.count >= 5 else { throw DemoError(DemoArguments.usage) }
    let rate = Int(args[1]) ?? 0, channels = Int(args[2]) ?? 0
    try DemoArguments.validate(rate: rate,channels: channels)
    var decoder = try OpusDecoder(sampleRate: rate, channels: channels)
    var transmission = Transmission(), options = args[3..<args.count-2]
    var fec = false
    while let key = options.popFirst() {
        if key == "-inbandfec" { fec = true; continue }
        let encoderOptions = ["-cbr","-cvbr","-bandwidth","-framesize","-max_payload","-complexity","-forcemono",
                              "-delayed-decision","-dtx","-sweep","-sweep_max","-random_fec","-random_framesize"]
        if encoderOptions.contains(key) || ModeSetting.schedule(key) != nil { throw DemoError("option \(key) is only for encoding") }
        let value = options.popFirst() ?? ""
        switch key {
        #if LossGen
        case "-sim_loss": try transmission.simulate(value)
        #endif
        case "-lossfile": try transmission.loadTrace(value)
        case "-loss": guard let n = Int(value) else { throw OpusError.badArgument }; transmission.lossPercent = n
        case "-dec_complexity": guard let n = Int(value) else { throw OpusError.badArgument }; try? decoder.setComplexity(n)
        case "-dred": guard Int(value) != nil else { throw OpusError.badArgument }
        default: throw DemoArguments.unknown(key)
        }
    }
    let input = try inputData(args[args.count-2])
    let output = try openOutput(args.last!)
    defer { try? output.close() }
    report("Decoding with \(rate) Hz output (\(channels) channels)")
    var statistics = BitrateStatistics(sampleRate: rate,inBandFEC: fec)
    var offset = 0, packet = 0
    func word(at i: Int) -> UInt32 {
        input[i..<i+4].reduce(0) { $0 << 8 | UInt32($1) }
    }
    while offset < input.count {
        guard input.count-offset >= 4 else { break }
        let length = Int(Int32(bitPattern: word(at: offset)))
        offset += 4
        guard (0...1500).contains(length) else {
            report("Invalid payload length: \(length)")
            break
        }
        guard input.count-offset >= 4 else { break }
        let expected = word(at: offset)
        offset += 4
        if length > input.count-offset {
            report("Ran out of input, expecting \(length) bytes got \(input.count-offset)")
            break
        }
        let pcm = try transmission.receive(Array(input[offset..<offset+length]), decoder: &decoder)
        let bytes = pcm.map { $0.littleEndian }.withUnsafeBytes { Data($0) }
        try output.write(contentsOf: bytes)
        try transmission.validateRange(expected,actual: decoder.finalRange,frame: packet)
        statistics.record(bytes: length,samples: pcm.count/channels-transmission.failedSamples)
        offset += length; packet += 1
    }
    statistics.finish()
}

private func encode(_ arguments: [String]) throws {
    var args = arguments[...]
    let writePackets = args.first == "-e"
    if writePackets { args = args.dropFirst() }
    let apps: [String:OpusApplication] = ["restricted-lowdelay":.restrictedLowDelay,"voip":.voice,"audio":.audio]
    guard args.count >= 6 else { throw DemoError(DemoArguments.usage) }
    let name = args.removeFirst()
    guard let app = apps[name] else { throw DemoError("unknown application: \(name)\n"+DemoArguments.usage) }
    let rate = Int(args.removeFirst()) ?? 0, channels = Int(args.removeFirst()) ?? 0
    try DemoArguments.validate(rate: rate,channels: channels)
    let bitrate = Int(Int32(args.removeFirst()) ?? 0)
    var encoder = try OpusEncoder(sampleRate: rate,channels: channels,application: app)
    try encoder.setRateControl(.automatic)
    if bitrate == -1 { try encoder.setRateControl(.maximum) }
    else if bitrate > 0 { try encoder.setBitrate(bitrate) }
    var decoder = try OpusDecoder(sampleRate: rate,channels: channels)
    try encoder.setComplexity(10)
    encoder.variableBitrate = true
    var size = rate/50, capacity = 1500, transmission = Transmission()
    var randomSize = false, randomFEC = false, delayed = false
    var sweep = 0, maximumRate = 0, currentRate = bitrate
    var schedule = [ModeSetting]()
    while args.count > 2 {
        guard let option = args.popFirst() else { throw OpusError.badArgument }
        if let sequence = ModeSetting.schedule(option) { schedule = sequence; continue }
        switch option {
        case "-bandwidth":
            let values: [String:OpusBandwidth] = ["NB":.narrow,"MB":.medium,"WB":.wide,"SWB":.superwide,"FB":.full]
            let name = String(args.removeFirst())
            guard let band = values[name] else { throw DemoError("Unknown bandwidth \(name). Supported are NB, MB, WB, SWB, FB.") }
            encoder.requestedBandwidth = band
        case "-sweep", "-sweep_max":
            guard let value = args.popFirst().flatMap(Int32.init) else { throw OpusError.badArgument }
            if option == "-sweep" { sweep = Int(value) } else { maximumRate = Int(value) }
        case "-random_framesize": randomSize = true
        case "-random_fec": randomFEC = true
        case "-delayed-decision": delayed = true
        case "-dtx": encoder.discontinuousTransmission = true
        case "-forcemono": try encoder.setForcedChannels(1)
        case "-complexity":
            guard let n = args.popFirst().flatMap(Int.init) else { throw OpusError.badArgument }
            try? encoder.setComplexity(n)
        case "-cbr": encoder.variableBitrate = false
        case "-cvbr": encoder.constrainedVariableBitrate = true
        case "-inbandfec": encoder.inBandFEC = true
        #if LossGen
        case "-sim_loss":
            guard let value = args.popFirst() else { throw OpusError.badArgument }
            try transmission.simulate(value)
        #endif
        case "-lossfile":
            guard let path = args.popFirst() else { throw OpusError.badArgument }
            try transmission.loadTrace(path)
        case "-loss":
            guard let value = args.popFirst().flatMap(Int.init) else { throw OpusError.badArgument }
            try? encoder.setExpectedLossPercent(value)
            transmission.lossPercent = value
        case "-dec_complexity":
            if writePackets { throw DemoError("option -dec_complexity is only for decoding") }
            guard let complexity = args.popFirst().flatMap(Int.init) else { throw OpusError.badArgument }
            try? decoder.setComplexity(complexity)
        case "-dred":
            guard let duration = args.popFirst().flatMap(Int.init) else { throw OpusError.badArgument }
            #if DRED
            if duration > 0 { try? encoder.setRedundancyDuration(duration) }
            #endif
        case "-framesize":
            let text = args.removeFirst()
            guard ["2.5","5","10","20","40","60","80","100","120"].contains(text), let ms = Double(text) else {
                throw DemoError("Unsupported frame size: \(text) ms. Supported are 2.5, 5, 10, 20, 40, 60, 80, 100, 120.")
            }
            size = Int(Double(rate)*ms/1000)
        case "-max_payload":
            capacity = Int(args.removeFirst()) ?? 0
        default: throw DemoArguments.unknown(option)
        }
    }
    guard args.count == 2 else { throw OpusError.badArgument }
    guard (0...1500).contains(capacity) else { throw DemoError("max_payload_bytes must be between 0 and 1500") }
    let input = try inputData(args.first!)
    var cursor = 0
    let frames = input.count/(2*channels)
    if !schedule.isEmpty {
        report("File size is \(input.count) bytes")
        report("Switching mode every \(frames/schedule.count) samples")
    }
    let output = try openOutput(args.last!)
    defer { try? output.close() }
    let names: [OpusBandwidth:String] = [.narrow:"narrowband",.medium:"mediumband",.wide:"wideband",
                                         .superwide:"superwideband",.full:"fullband"]
    let band = encoder.requestedBandwidth.flatMap { names[$0] } ?? "auto bandwidth"
    report(String(format: "Encoding %d Hz input at %.3f kb/s in %@ with %d-sample frames.",rate,Double(bitrate)*0.001,band,size))
    var statistics = BitrateStatistics(sampleRate: rate,inBandFEC: encoder.inBandFEC)
    var modeIndex = 0, modeFrames = 0, packetIndex = 0, pendingSize: Int?
    var skip = encoder.lookahead*channels, written = 0
    repeat {
        if let pending = pendingSize { size = pending; pendingSize = nil }
        else if randomSize && transmission.nextRandom()%20 == 0 {
            let lengths = [rate/400,rate/200,rate/100,rate/50,rate/25,3*rate/50]
            var chosen = lengths[transmission.nextRandom()%6]
            while chosen < rate/25 && currentRate-abs(sweep) <= 36*rate/chosen { chosen *= 2 }
            if chosen < rate/100 && size >= rate/100 { encoder.forcedMode = .celt; pendingSize = chosen }
            else { size = chosen }
        }
        if randomFEC && transmission.nextRandom()%30 == 0 { encoder.inBandFEC = transmission.nextRandom()%4 == 0 }
        if !schedule.isEmpty {
            let setting = schedule[modeIndex]
            size = setting.size; encoder.forcedMode = setting.mode
            encoder.requestedBandwidth = setting.bandwidth
            try encoder.setForcedChannels(min(channels,setting.channels))
        }
        let window: Int
        if delayed {
            guard let duration = (5001...5009).compactMap({ OpusFrameDuration(rawValue: $0) }).first(where: { $0.samples(at: rate) == size })
            else { throw OpusError.badArgument }
            encoder.frameDuration = duration
            window = 96000
        } else { window = size }
        var pcm = [Int16](repeating: 0,count: window*channels)
        let read = min(window,max(0,frames-cursor))
        for i in 0..<read*channels {
            let k = (cursor*channels+i)*2
            pcm[i] = Int16(bitPattern: UInt16(input[k]) | UInt16(input[k+1]) << 8)
        }
        let packet: [UInt8]
        do { packet = try encoder.encode(pcm,maximumBytes: capacity) }
        catch let err as OpusError { throw DemoError("opus_encode() returned \(err.rawValue)") }
        var samplesProcessed = size
        if writePackets {
            var record = Data()
            for value in [UInt32(packet.count),encoder.finalRange] {
                withUnsafeBytes(of: value.bigEndian) { record.append(contentsOf: $0) }
            }
            record.append(contentsOf: packet)
            try output.write(contentsOf: record)
        } else {
            let decoded = try transmission.receive(packet, decoder: &decoder)
            samplesProcessed = min(decoded.count/channels,frames-written/channels)-transmission.failedSamples
            let unused = min(skip,decoded.count)
            skip -= unused
            let keep = min(decoded.count-unused,frames*channels-written)
            let samples = decoded[unused..<unused+keep].map { $0.littleEndian }
            try samples.withUnsafeBytes { try output.write(contentsOf: Data($0)) }
            written += keep
            try transmission.validateRange(encoder.finalRange,actual: decoder.finalRange,frame: packetIndex)
        }
        var energy = 0.0
        let consumed = min(size*channels,pcm.count)
        for x in pcm.dropFirst(consumed) { energy += Double(x)*Double(x) }
        for x in pcm.suffix(consumed) { energy += Double(x)*Double(x) }
        statistics.record(bytes: packet.count,samples: samplesProcessed,active: energy > 1e5*Double(pcm.count))
        if sweep != 0 {
            currentRate += sweep
            if maximumRate != 0 && (currentRate > maximumRate || currentRate < bitrate) { sweep = -sweep }
            currentRate = max(1000,currentRate)
            try encoder.setBitrate(currentRate)
        }
        modeFrames += size
        if !schedule.isEmpty && modeFrames > frames/schedule.count && modeIndex+1 < schedule.count {
            modeIndex += 1; modeFrames = 0
        }
        cursor += size; packetIndex += 1
        if writePackets && read < window { break }
        if !writePackets && cursor > frames && transmission.trace == nil && transmission.lossPercent == 100 { break }
    } while writePackets ? cursor <= frames : written < frames*channels
    statistics.finish(encoderFrameSize: delayed ? 96000 : size)
}

do {
    let args = Array(CommandLine.arguments.dropFirst())
    if args.count >= 4 {
        #if FixedPoint
        report("libopus 1.5.2-fixed")
        #else
        report("libopus 1.5.2")
        #endif
    }
    if args.first == "-d" { try decode(args) } else { try encode(args) }
}
catch { FileHandle.standardError.write(Data("\(error)\n".utf8)); exit(1) }
