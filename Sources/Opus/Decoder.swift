/// Stateful decoder for interleaved PCM.
public struct OpusDecoder: Sendable {
    public let sampleRate: Int
    public let channels: Int
    public private(set) var finalRange: UInt32 = 0
    private var lastHeader = PacketHeader(toc: 0)
    private var lastMode: OpusMode?
    private var previousRedundancy = false
    private var silk = SILKDecoder()
    public private(set) var complexity = 0
    public mutating func setComplexity(_ value: Int) throws {
        guard (0...10).contains(value) else { throw OpusError.badArgument }
        complexity = value
        silk.enhancementMethod = value >= 7 ? 2 : (value == 6 ? 1 : 0)
        #if DeepPLC
        silk.neuralConcealment = value >= 5
        #endif
    }
    public var gainQ8: Int16 = 0
    public private(set) var lastPacketDuration = 0
    public private(set) var bandwidth: OpusBandwidth?
    public var pitch: Int { lastMode == .celt ? celt.pitch : silk.synthesis[0].pitch }
    public var phaseInversionDisabled: Bool {
        get { celt.phaseInversionDisabled }
        set { celt.phaseInversionDisabled = newValue }
    }
    private var celt = CELTFrameDecoder()
    private var clipper: SoftClipper

    public init(sampleRate: Int, channels: Int) throws {
        guard [8000,12000,16000,24000,48000].contains(sampleRate), (1...2).contains(channels)
        else { throw OpusError.badArgument }
        self.sampleRate = sampleRate
        self.channels = channels
        clipper = try SoftClipper(channels: channels)
        celt.phaseInversionDisabled = channels == 1
    }

    public mutating func reset() {
        let disabled = phaseInversionDisabled
        celt = CELTFrameDecoder()
        celt.phaseInversionDisabled = disabled
        clipper = try! SoftClipper(channels: channels)
        lastMode = nil
        silk = SILKDecoder()
        #if DeepPLC
        silk.neuralConcealment = complexity >= 5
        silk.enhancementMethod = complexity >= 7 ? 2 : (complexity == 6 ? 1 : 0)
        #endif
        previousRedundancy = false
        finalRange = 0
        bandwidth = nil
        lastPacketDuration = 0
    }

    private mutating func decode(_ packet: OpusPacket) throws -> [Float] {
        var next = self
        var pcm: [Float] = []
        for frame in packet.frames { pcm += try next.decodeFrame(frame, header: packet.header) }
        self = next
        bandwidth = packet.header.bandwidth
        lastPacketDuration = pcm.count / channels
        applyGain(to: &pcm)
        return pcm
    }

    private func applyGain(to pcm: inout [Float]) {
        if gainQ8 != 0 {
            let scale = CELTMath.exp2(6.48814081e-4 * Float(gainQ8))
            for i in pcm.indices { pcm[i] *= scale }
        }
    }

    private mutating func decodeFrame(_ frame: ArraySlice<UInt8>, header: PacketHeader) throws -> [Float] {
        let mode = header.mode, stride = 48000/sampleRate
        guard frame.count > 1 else {
            return concealRaw(samples: header.samplesPerFrame(at: Int32(sampleRate)))
        }
        var coder = RangeDecoder(frame), length = frame.count
        var pcm = [Float](), redundantPCM = [Float]()
        var celtFirst = false, redundantRange: UInt32 = 0, redundancy = false
        let phase = celt.phaseInversionDisabled
        var transition = [Float]()
        if let lastMode, (mode == .celt && lastMode != .celt && !previousRedundancy) ||
            (mode != .celt && lastMode == .celt) {
            var previous = self
            transition = previous.concealRaw(samples: min(sampleRate/200,header.samplesPerFrame(at: Int32(sampleRate))))
        }
        if mode != .celt {
            if lastMode == .celt {
                #if DeepPLC
                let history = silk.deep
                #endif
                silk = SILKDecoder()
                #if DeepPLC
                silk.deep = history
                silk.neuralConcealment = complexity >= 5
                silk.enhancementMethod = complexity >= 7 ? 2 : (complexity == 6 ? 1 : 0)
                #endif
            }
            pcm = silk.decode(&coder, header: header, outputRate: sampleRate, outputChannels: channels)
            let hybrid = mode == .hybrid
            if coder.tell + (hybrid ? 37 : 17) <= length*8 && (!hybrid || coder.decodeBit(logProbability: 12)) {
                celtFirst = coder.decodeBit(logProbability: 1)
                let extra = hybrid ? Int(coder.decodeUInt(total: 256))+2 : length-(coder.tell+7)/8
                if extra <= length && (length-extra)*8 >= coder.tell {
                    length -= extra
                    coder.removeRedundancy(extra)
                    redundancy = true
                } else { length = 0 }
            }
        }
        if redundancy && celtFirst {
            redundantPCM = try celt.decode(frame.dropFirst(length), header: header, channels: channels,
                                            downsample: stride, duration: 1)
            redundantRange = celt.finalRange
        }
        finalRange = coder.range
        if mode != .silk {
            if let lastMode, mode != lastMode && !previousRedundancy {
                celt = CELTFrameDecoder(); celt.phaseInversionDisabled = phase
            }
            let high: [Float]
            let lm = mode == .hybrid ? (header.toc & 8 == 0 ? 2 : 3) : Int(header.toc >> 3 & 3)
            if length <= 1 {
                high = celt.conceal(lm: lm,bands: 17..<(header.bandwidth == .full ? 21 : 19),
                                    channels: channels,downsample: stride)
            } else {
                high = try celt.decode(frame.prefix(length),header: header,channels: channels,downsample: stride,
                                       shared: coder,firstBand: mode == .hybrid ? 17 : 0,duration: lm)
            }
            if pcm.isEmpty { pcm = high }
            else { for i in pcm.indices { pcm[i] += high[i] } }
            finalRange = celt.finalRange
        } else if lastMode == .hybrid && !(redundancy && celtFirst && previousRedundancy) {
            let overlap = try celt.decode([255,255][...],header: header,channels: channels,downsample: stride,duration: 0)
            for i in overlap.indices { pcm[i] += overlap[i] }
        }
        if redundancy {
            let half = sampleRate/400*channels
            if !celtFirst {
                celt = CELTFrameDecoder(); celt.phaseInversionDisabled = phase
                redundantPCM = try celt.decode(frame.dropFirst(length), header: header, channels: channels,
                                                downsample: stride,duration: 1)
                redundantRange = celt.finalRange
            }
            if !celtFirst || lastMode != .silk || previousRedundancy {
                if celtFirst { pcm.replaceSubrange(0..<half,with: redundantPCM.prefix(half)) }
                let base = celtFirst ? half : pcm.count-half
                for i in 0..<half {
                    let w = CELTModeTables.window[(i/channels)*stride]
                    let blend = celtFirst ? 1-w*w : w*w
                    pcm[base+i] = pcm[base+i]*(1-blend) + redundantPCM[half+i]*blend
                }
            }
        }
        if !redundancy && !transition.isEmpty {
            let half = sampleRate/400*channels, offset = transition.count-half
            pcm.replaceSubrange(0..<offset,with: transition.prefix(offset))
            for i in 0..<half {
                let w = CELTModeTables.window[(i/channels)*stride]
                pcm[offset+i] = (1-w*w)*transition[offset+i] + w*w*pcm[offset+i]
            }
        }
        finalRange = length <= 1 ? 0 : finalRange ^ redundantRange
        previousRedundancy = redundancy && !celtFirst
        lastHeader = header
        lastMode = mode
        return pcm
    }

    private mutating func concealRaw(samples: Int) -> [Float] {
        guard let lastMode else { return .init(repeating: 0,count: samples*channels) }
        let mode = previousRedundancy ? .celt : lastMode
        var remaining = samples, pcm = [Float](), dummy = RangeDecoder([][...])
        let quantum = sampleRate/400
        while remaining > 0 {
            let units = min(8,remaining/quantum)
            let lm = units >= 8 ? 3 : (units >= 4 ? 2 : (units >= 2 ? 1 : 0))
            let count = (1 << lm)*quantum
            var frame = [Float](repeating: 0,count: count*channels)
            if mode != .celt {
                let low = silk.decode(&dummy,header: lastHeader,outputRate: sampleRate,outputChannels: channels,
                                      recovery: .loss,duration: max(10,1000*count/sampleRate))
                frame = Array(low.prefix(frame.count))
            }
            if mode != .silk {
                let end: Int
                switch lastHeader.bandwidth {
                case .narrow: end = 13
                case .wide, .medium: end = 17
                case .superwide: end = 19
                case .full: end = 21
                }
                let high = celt.conceal(lm: lm,bands: (mode == .hybrid ? 17 : 0)..<end,channels: channels,downsample: 48000/sampleRate)
                for j in frame.indices { frame[j] += high[j] }
            }
            pcm += frame
            remaining -= count
        }
        finalRange = 0
        return pcm
    }

    /// Recover missing PCM using the next packet's SILK redundancy when available.
    /// The duration is measured in samples per channel in multiples of 2.5 ms.
    public mutating func recoverFloat(samples: Int, from nextPacket: [UInt8]? = nil) throws -> [Float] {
        guard samples > 0, samples <= Int(Int32.max)/channels, samples.isMultiple(of: sampleRate/400) else {
            throw OpusError.badArgument
        }
        return try recoverFloat(samples: samples,from: nextPacket.map { try OpusPacket($0) })
    }

    mutating func recoverFloat(samples: Int, from packet: OpusPacket?) throws -> [Float] {
        var pcm: [Float]
        if let packet, packet.header.mode != .celt, lastMode != .celt,
           samples >= packet.header.samplesPerFrame(at: Int32(sampleRate)), packet.frames[0].count > 1 {
            let size = packet.header.samplesPerFrame(at: Int32(sampleRate))
            pcm = samples > size ? concealRaw(samples: samples-size) : []
            var coder = RangeDecoder(packet.frames[0])
            var frame = silk.decode(&coder,header: packet.header,outputRate: sampleRate,outputChannels: channels,recovery: .fec)
            if packet.header.mode == .hybrid {
                let end = packet.header.bandwidth == .full ? 21 : 19
                let high = celt.conceal(lm: packet.header.toc & 8 == 0 ? 2 : 3,bands: 17..<end,
                                        channels: channels,downsample: 48000/sampleRate)
                for i in frame.indices { frame[i] += high[i] }
            }
            pcm += frame
            finalRange = coder.range
            lastHeader = packet.header; lastMode = packet.header.mode
            bandwidth = packet.header.bandwidth; previousRedundancy = false
        } else { pcm = concealRaw(samples: samples) }
        lastPacketDuration = samples
        applyGain(to: &pcm)
        return pcm
    }

    public mutating func recoverInt16(samples: Int, from nextPacket: [UInt8]? = nil) throws -> [Int16] {
        let pcm = try recoverFloat(samples: samples,from: nextPacket)
        return pcm.map { Int16(clamping: Int((max(-1,min(1,$0))*32768).rounded(.toNearestOrEven))) }
    }

    public mutating func decodeFloat(_ bytes: [UInt8]) throws -> [Float] {
        try decodeFloat(OpusPacket(bytes))
    }

    mutating func decodeFloat(_ packet: OpusPacket) throws -> [Float] {
        let result = try decode(packet)
        clipper = try SoftClipper(channels: channels)
        return result
    }

    public mutating func decodeInt16(_ bytes: [UInt8]) throws -> [Int16] {
        try decodeInt16(OpusPacket(bytes))
    }

    mutating func decodeInt16(_ packet: OpusPacket) throws -> [Int16] {
        var pcm = try decode(packet)
        try clipper.process(&pcm)
        return pcm.map { Int16(clamping: Int(($0 * 32768).rounded(.toNearestOrEven))) }
    }

    /// Returns the number of decoded sample frames per channel.
    public mutating func decode(_ bytes: [UInt8], into output: UnsafeMutableBufferPointer<Float>) throws -> Int {
        let packet = try OpusPacket(bytes)
        let count = packet.header.samplesPerFrame(at: Int32(sampleRate)) * packet.frames.count
        guard count * channels <= output.count else { throw OpusError.bufferTooSmall }
        let pcm = try decode(packet)
        clipper = try SoftClipper(channels: channels)
        _ = output.update(from: pcm)
        return count
    }
}

extension OpusDecoder {
    /// Returns decoded frames per channel and leaves decoder state intact on insufficient capacity.
    public mutating func decode(_ bytes: [UInt8], into output: UnsafeMutableBufferPointer<Int16>) throws -> Int {
        let packet = try OpusPacket(bytes)
        let count = packet.header.samplesPerFrame(at: Int32(sampleRate)) * packet.frames.count
        guard count * channels <= output.count else { throw OpusError.bufferTooSmall }
        var pcm = try decode(packet)
        try clipper.process(&pcm)
        for i in pcm.indices { output[i] = Int16(clamping: Int((pcm[i] * 32768).rounded(.toNearestOrEven))) }
        return count
    }
}

extension OpusDecoder {
    @_spi(CCompatibility) public static func storageWords(channels: Int) -> Int {
        let base = 10 + CELTFrameDecoder.stateWordCount + SILKDecoder.stateWords + channels
        #if DeepPLC
        return base + 1 + DeepConcealment.storageWords
        #else
        return base
        #endif
    }

    @_spi(CCompatibility) public func save(to storage: UnsafeMutablePointer<UInt32>) {
        var words = [UInt32(sampleRate), UInt32(channels), UInt32(bitPattern: Int32(gainQ8)),
                     UInt32(lastPacketDuration), UInt32(bandwidth?.rawValue ?? 0)]
        let modes: [OpusMode?] = [nil, .silk, .hybrid, .celt]
        words += [finalRange, UInt32(modes.firstIndex(of: lastMode)!), previousRedundancy ? 1 : 0, UInt32(lastHeader.toc)]
        silk.writeState(into: &words)
        celt.writeState(into: &words)
        words += clipper.coefficients.map(\.bitPattern)
        words.append(UInt32(complexity))
        #if DeepPLC
        words.append(silk.deep == nil ? 0 : 1)
        if var deep = silk.deep {
            var archive = SpeechStateArchive()
            deep.archive(&archive)
            words += archive.output
        }
        #endif
        storage.update(from: words, count: words.count)
    }

    @_spi(CCompatibility) public init(restoring storage: UnsafePointer<UInt32>) throws {
        try self.init(sampleRate: Int(storage[0]), channels: Int(storage[1]))
        let words = UnsafeBufferPointer(start: storage, count: Self.storageWords(channels: channels))
        gainQ8 = Int16(truncatingIfNeeded: words[2])
        lastPacketDuration = Int(words[3])
        bandwidth = OpusBandwidth(rawValue: Int32(words[4]))
        finalRange = words[5]
        lastMode = [nil, .silk, .hybrid, .celt][Int(words[6])]
        previousRedundancy = words[7] != 0
        lastHeader = PacketHeader(toc: UInt8(words[8]))
        var cursor = 9
        silk.readState(from: words, cursor: &cursor)
        celt.readState(from: words, cursor: &cursor)
        clipper = SoftClipper(coefficients: words[cursor..<cursor+channels].map(Float.init(bitPattern:)))
        cursor += channels
        try setComplexity(Int(words[cursor]))
        #if DeepPLC
        if words[cursor+1] != 0 {
            var restored = try DeepConcealment.initial.get()
            var archive = SpeechStateArchive(reading: .init(rebasing: words[(cursor+2)...]))
            restored.archive(&archive)
            silk.deep = restored
        }
        #endif
    }
}


#if DRED
extension OpusDecoder {
    /// Recover missing audio using a parsed DRED packet. Offset is measured in samples per channel.
    public mutating func recoverFloat(samples: Int, redundancy: OpusRedundancy, offset: Int) throws -> [Float] {
        try recoverDRED(samples: samples,features: redundancy.features(),frameOffset: redundancy.frameOffset,offset: offset)
    }

    @_spi(CCompatibility) public mutating func recoverDRED(samples: Int, features: [Float],
        frameOffset: Int, offset: Int) throws -> [Float] {
        guard samples > 0, samples <= Int(Int32.max)/channels, samples.isMultiple(of: sampleRate/400),
              Int32(exactly: offset) != nil, features.count.isMultiple(of: 20) else { throw OpusError.badArgument }
        if silk.deep == nil { silk.deep = try DeepConcealment.initial.get() }
        let length = sampleRate/100, prime = silk.deep!.blending ? 0 : 2
        silk.deep!.future = []; silk.deep!.skip = 0
        let position = Int(((Float(offset)+Float(frameOffset*length/4))/Float(length)).rounded(.down))
        for i in 0..<prime+max(1,samples/length) {
            let index = prime-i-2+position
            if index >= 0 && index < features.count/20 { silk.deep!.future.append(Array(features[20*index..<20*(index+1)])) }
            else if index >= 0 { silk.deep!.skip += 1 }
        }
        return try recoverFloat(samples: samples)
    }
}
#endif
