import Foundation
import Opus
import OpusNeural
#if LossGen
import OpusLossGen
#endif

private struct DemoError: Error, CustomStringConvertible {
    var description: String
    init(_ message: String) { description = message }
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
    private(set) var failedSamples = 0

    mutating func nextRandom() -> Int { random.next() }

    mutating func loadTrace(_ path: String) throws {
        let text = try String(contentsOfFile: path, encoding: .utf8)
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
        checkRange = !lost && !packet.isEmpty && missing == 0
        if lost || packet.isEmpty { missing += 1; return [] }
        let duration = decoder.lastPacketDuration
        var pcm = [Int16]()
        if duration == 0 && missing > 0 {
            for _ in 0..<missing { report("error decoding frame: invalid argument") }
            failedSamples = missing
        }
        if missing > 0 && duration > 0 {
            let fec = try OpusPacket(packet).hasInBandFEC
            #if DRED
            let redundancy = try OpusRedundancy.parse(packet, maximumSamples: min(48000, missing*duration),
                                                       sampleRate: decoder.sampleRate)
            #endif
            for distance in (1...missing).reversed() {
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
            }
        }
        missing = 0
        pcm += try decoder.decodeInt16(packet)
        return pcm
    }
}

private func decode(_ args: [String]) throws {
    guard args.count >= 5, args[0] == "-d", let rate = Int(args[1]), let channels = Int(args[2]) else {
        throw DemoError("Usage: opus_demo -d RATE CHANNELS [options] INPUT OUTPUT")
    }
    var decoder = try OpusDecoder(sampleRate: rate, channels: channels)
    var transmission = Transmission(), options = args[3..<args.count-2]
    var fec = false
    while let key = options.popFirst() {
        if key == "-inbandfec" { fec = true; continue }
        guard let value = options.popFirst() else { throw OpusError.badArgument }
        switch key {
        #if LossGen
        case "-sim_loss": try transmission.simulate(value)
        #endif
        case "-lossfile": try transmission.loadTrace(value)
        case "-loss": guard let n = Int(value) else { throw OpusError.badArgument }; transmission.lossPercent = n
        case "-dec_complexity": guard let n = Int(value) else { throw OpusError.badArgument }; try decoder.setComplexity(n)
        case "-dred": guard Int(value) != nil else { throw OpusError.badArgument }
        default: throw DemoError("Unsupported decoder option " + key)
        }
    }
    let input = try Data(contentsOf: URL(fileURLWithPath: args[args.count-2]), options: .mappedIfSafe)
    let url = URL(fileURLWithPath: args.last!)
    if !FileManager.default.fileExists(atPath: url.path) {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
    }
    let output = try FileHandle(forWritingTo: url)
    defer { try? output.close() }
    try output.truncate(atOffset: 0)
    report("Decoding with \(rate) Hz output (\(channels) channels)")
    var statistics = BitrateStatistics(sampleRate: rate,inBandFEC: fec)
    var offset = 0, packet = 0
    func word(at i: Int) -> UInt32 {
        input[i..<i+4].reduce(0) { $0 << 8 | UInt32($1) }
    }
    while offset < input.count {
        guard input.count-offset >= 8 else { break }
        let length = Int(word(at: offset)), expected = word(at: offset+4)
        offset += 8
        if length > 1500 || length > input.count-offset {
            let message = length > 1500 ? "Invalid payload length: " + String(Int32(bitPattern: UInt32(length))) :
                "Ran out of input, expecting " + String(length) + " bytes got " + String(input.count-offset)
            FileHandle.standardError.write(Data((message+"\n").utf8))
            break
        }
        let pcm = try transmission.receive(Array(input[offset..<offset+length]), decoder: &decoder)
        guard !transmission.checkRange || expected == 0 || decoder.finalRange == expected else {
            throw DemoError("Final range mismatch at packet \(packet): expected \(expected), decoded \(decoder.finalRange)")
        }
        let bytes = pcm.map { $0.littleEndian }.withUnsafeBytes { Data($0) }
        try output.write(contentsOf: bytes)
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
    guard args.count >= 6, let app = args.popFirst().flatMap({ apps[$0] }),
          let rate = args.popFirst().flatMap(Int.init), let channels = args.popFirst().flatMap(Int.init),
          let bitrate = args.popFirst().flatMap(Int.init) else {
        throw DemoError("Usage: opus_demo [-e] {voip|audio|restricted-lowdelay} RATE CHANNELS BITRATE [-cbr] [-framesize MS] [-max_payload BYTES] INPUT OUTPUT")
    }
    var encoder = try OpusEncoder(sampleRate: rate,channels: channels,bitrate: bitrate,application: app)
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
            guard let name = args.popFirst(), let band = values[name] else { throw OpusError.badArgument }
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
            try encoder.setComplexity(n)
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
            try encoder.setExpectedLossPercent(value)
            transmission.lossPercent = value
        case "-dec_complexity" where !writePackets:
            guard let complexity = args.popFirst().flatMap(Int.init) else { throw OpusError.badArgument }
            try decoder.setComplexity(complexity)
        case "-dred":
            guard let duration = args.popFirst().flatMap(Int.init) else { throw OpusError.badArgument }
            #if DRED
            if duration > 0 { try? encoder.setRedundancyDuration(duration) }
            #endif
        case "-framesize":
            guard let ms = args.popFirst().flatMap(Double.init), [2.5,5,10,20,40,60,80,100,120].contains(ms) else { throw OpusError.badArgument }
            size = Int(Double(rate)*ms/1000)
        case "-max_payload":
            guard let bytes = args.popFirst().flatMap(Int.init), (1...1500).contains(bytes) else { throw OpusError.badArgument }
            capacity = bytes
        default: throw DemoError("Unsupported encoder option")
        }
    }
    guard args.count == 2 else { throw OpusError.badArgument }
    let input = try Data(contentsOf: URL(fileURLWithPath: args.first!),options: .mappedIfSafe)
    let outputURL = URL(fileURLWithPath: args.last!)
    var output = Data(), cursor = 0
    let frames = input.count/(2*channels)
    if !schedule.isEmpty {
        report("File size is \(input.count) bytes")
        report("Switching mode every \(frames/schedule.count) samples")
    }
    let names: [OpusBandwidth:String] = [.narrow:"narrowband",.medium:"mediumband",.wide:"wideband",
                                         .superwide:"superwideband",.full:"fullband"]
    let band = encoder.requestedBandwidth.flatMap { names[$0] } ?? "auto bandwidth"
    report(String(format: "Encoding %d Hz input at %.3f kb/s in %@ with %d-sample frames.",rate,Double(bitrate)*0.001,band,size))
    var statistics = BitrateStatistics(sampleRate: rate,inBandFEC: encoder.inBandFEC)
    var modeIndex = 0, modeFrames = 0, pendingSize: Int?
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
        let packet = try encoder.encode(pcm,maximumBytes: capacity)
        var samplesProcessed = size
        if writePackets {
            for value in [UInt32(packet.count),encoder.finalRange] {
                withUnsafeBytes(of: value.bigEndian) { output.append(contentsOf: $0) }
            }
            output.append(contentsOf: packet)
        } else {
            let decoded = try transmission.receive(packet, decoder: &decoder)
            samplesProcessed = min(decoded.count/channels,frames-written/channels)-transmission.failedSamples
            let unused = min(skip,decoded.count)
            skip -= unused
            let keep = min(decoded.count-unused,frames*channels-written)
            for sample in decoded[unused..<unused+keep] {
                withUnsafeBytes(of: sample.littleEndian) { output.append(contentsOf: $0) }
            }
            written += keep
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
        cursor += size
        if writePackets && read < window { break }
        if !writePackets && cursor > frames && transmission.trace == nil && transmission.lossPercent == 100 { break }
    } while writePackets ? cursor <= frames : written < frames*channels
    try output.write(to: outputURL)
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
