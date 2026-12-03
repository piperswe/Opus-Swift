// SILK decoder packet and channel state from silk/dec_API.c and stereo_MS_to_LR.c.
// Copyright 2006-2011 Skype Limited. See LICENSE.
struct SILKDecoder {
    typealias T = SILKTables
    var synthesis = [SILKSynthesis(), SILKSynthesis()]
    var resamplers = [SILKResampler(), SILKResampler()]
    var rate = 0, channels = 0, middleOnly = false
    var midHistory = [0,0], sideHistory = [0,0], predictor = [0,0]
    #if DeepPLC
    var deep: DeepConcealment?
    var neuralConcealment = false
    #endif
    var enhancementMethod = 0
    var priorType = [0,0], priorLag = [0,0]

    private func stereoPrediction(_ coder: inout RangeDecoder) -> [Int] {
        let joint = coder.silkSymbol(T.stereo_pred_joint_iCDF)
        var pred = [Int]()
        for coarse in [joint/5, joint%5] {
            let index = 3*coarse + coder.silkSymbol(T.uniform3_iCDF)
            let fraction = 2*coder.silkSymbol(T.uniform5_iCDF)+1
            let low = T.stereo_pred_quant_Q13[index]
            pred.append(low + fraction*(((T.stereo_pred_quant_Q13[index+1]-low)*6554) >> 16))
        }
        pred[0] -= pred[1]
        return pred
    }

    enum Recovery { case normal, loss, fec }

    mutating func decode(_ coder: inout RangeDecoder, header: PacketHeader, outputRate: Int,
                         outputChannels: Int, recovery: Recovery = .normal, duration: Int? = nil) -> [Float] {
        let nextRate = header.bandwidth == .narrow ? 8 : (header.bandwidth == .medium ? 12 : 16)
        let ch = header.channels, milliseconds = duration ?? header.samplesPerFrame(at: 1000)
        let blocks = max(1,milliseconds/20), subframes = milliseconds == 10 ? 2 : 4
        if ch > channels { synthesis[1] = SILKSynthesis(); resamplers[1] = SILKResampler(); priorType[1] = 0; priorLag[1] = 0 }
        let collapsing = ch == 1 && channels == 2 && rate == nextRate
        if rate != nextRate {
            for n in 0..<ch { synthesis[n].resetPrediction(); resamplers[n] = SILKResampler() }
        }
        if ch == 2 && outputChannels == 2 && channels == 1 {
            predictor = [0,0]; sideHistory = [0,0]; resamplers[1] = resamplers[0]
        }
        channels = ch; rate = nextRate
        var vad = [[Bool]](), redundant = [Int]()
        for _ in 0..<ch {
            vad.append((0..<blocks).map { _ in recovery != .loss && coder.decodeBit(logProbability: 1) })
            redundant.append(recovery != .loss && coder.decodeBit(logProbability: 1) ? 1 : 0)
        }
        for n in 0..<ch where redundant[n] != 0 && blocks > 1 {
            redundant[n] = 1 + coder.silkSymbol(blocks == 2 ? T.LBRR_flags_2_iCDF : T.LBRR_flags_3_iCDF)
        }
        for i in 0..<blocks where recovery == .normal {
            for n in 0..<ch where redundant[n] & (1 << i) != 0 {
                if ch == 2 && n == 0 {
                    _ = stereoPrediction(&coder)
                    if redundant[1] & (1 << i) == 0 { _ = coder.silkSymbol(T.stereo_only_code_mid_iCDF) }
                }
                let dependent = i > 0 && redundant[n] & (1 << (i-1)) != 0
                _ = SILKFrame(coder: &coder,rate: rate,subframes: subframes,active: true,
                    coding: dependent ? .conditional : .independent,previousType: &priorType[n],previousLag: &priorLag[n])
            }
        }
        var result = [Float]()
        for i in 0..<blocks {
            let midFEC = redundant[0] & (1 << i) != 0
            let sideFEC = ch == 2 && redundant[1] & (1 << i) != 0
            let stereo = ch == 2 && (recovery == .normal || (recovery == .fec && midFEC))
            let pred = stereo ? stereoPrediction(&coder) : predictor
            let sideInactive = recovery == .fec ? !sideFEC : (ch == 2 && !vad[1][i])
            let midOnly = stereo && sideInactive && coder.silkSymbol(T.stereo_only_code_mid_iCDF) == 1
            if ch == 2 && !midOnly && middleOnly { synthesis[1].resetPrediction() }
            let hasSide = recovery == .normal ? !midOnly : (!middleOnly || (recovery == .fec && sideFEC))
            var signals = [[Int]]()
            for n in 0..<ch where n == 0 || hasSide {
                let lost = recovery == .loss || (recovery == .fec && redundant[n] & (1 << i) == 0)
                var replacement: [Int]?
                #if DeepPLC
                if rate == 16 && n == 0 {
                    if deep == nil { deep = try? DeepConcealment.initial.get() }
                    if lost, deep != nil, neuralConcealment || !(deep?.future.isEmpty ?? true) {
                        replacement = (0..<subframes/2).flatMap { _ in deep!.conceal() }
                    }
                }
                #endif
                if lost {
                    signals.append(synthesis[n].conceal(rate: rate,subframes: subframes,replacement: replacement))
                } else {
                    let coding: SILKFrame.Coding
                    if i == 0 { coding = .independent }
                    else if recovery == .fec { coding = redundant[n] & (1 << (i-1)) != 0 ? .conditional : .independent }
                    else { coding = n == 1 && middleOnly ? .withoutScaling : .conditional }
                    let startBits = coder.tell
                    let frame = SILKFrame(coder: &coder,rate: rate,subframes: subframes,active: recovery == .fec || vad[n][i],
                        coding: coding,previousType: &priorType[n],previousLag: &priorLag[n])
                    signals.append(synthesis[n].decode(frame,rate: rate,conditional: coding == .conditional,bits: coder.tell-startBits,method: enhancementMethod))
                }
                #if DeepPLC
                if n == 0, rate == 16, replacement == nil {
                    let pcm = signals[0]
                    for j in stride(from: 0,to: pcm.count,by: 160) { deep?.update(pcm[j..<j+160]) }
                }
                #endif
            }
            if recovery != .loss { middleOnly = midOnly }
            let mid = midHistory+signals[0], count = signals[0].count
            midHistory = Array(mid.suffix(2))
            var left = Array(mid[1...count]), right = left
            if ch == 2 && outputChannels == 2 {
                let side = sideHistory + (!hasSide ? [Int](repeating: 0,count: count) : signals[1])
                sideHistory = Array(side.suffix(2))
                let ramp = 8*rate
                let delta = zip(pred,predictor).map { (($0-$1)*(65536/ramp)+32768) >> 16 }
                var p = predictor
                for j in 0..<count {
                    if j < ramp { p[0] += delta[0]; p[1] += delta[1] } else { p = pred }
                    let smooth = (mid[j]+2*mid[j+1]+mid[j+2])*512
                    let diff = Int64(side[j+1])*256 + ((Int64(smooth)*Int64(p[0])) >> 16)
                        + ((Int64(mid[j+1])*2048*Int64(p[1])) >> 16)
                    let sample = Int(Int16(clamping: (diff+128) >> 8))
                    left[j] = Int(Int16(clamping: mid[j+1]+sample))
                    right[j] = Int(Int16(clamping: mid[j+1]-sample))
                }
                predictor = pred
            }
            let mono = resamplers[0].process(left,from: rate,to: outputRate/1000)
            if outputChannels == 1 { result += mono.map { Float($0)/32768 } }
            else {
                let other = ch == 2 || collapsing ? resamplers[1].process(right,from: rate,to: outputRate/1000) : mono
                for j in mono.indices { result.append(Float(mono[j])/32768); result.append(Float(other[j])/32768) }
            }
        }
        return result
    }
}

// C callers can copy a decoder with memcpy. Keep signal history and filter
// coefficients inline as fixed-width words. Variable-length fields carry a count.
extension SILKDecoder {
    static var stateWords: Int {
        let base = 13 + 2*(3 + 17 + 16 + 321 + 17 + 6 + 25 + 703)
        #if OSCE
        return base + 2*(1+OSCESpeechEnhancer.capacity)
        #else
        return base
        #endif
    }

    func writeState(into words: inout [UInt32]) {
        func append(_ values: [Int]) { words += values.map(UInt32.init(truncatingIfNeeded:)) }
        func vector(_ data: [Int], capacity: Int) {
            words.append(UInt32(data.count))
            append(data)
            words.append(contentsOf: repeatElement(0,count: capacity-data.count))
        }
        append([rate,channels,middleOnly ? 1 : 0])
        for a in [midHistory,sideHistory,predictor,priorType,priorLag] { append(a) }
        for i in 0..<2 {
            let s = synthesis[i], r = resamplers[i]
            append([s.lastGainIndex,Int(s.previousGain),s.pitch])
            vector(s.previousFrequencies,capacity: 16)
            append(s.lpcMemory)
            vector(s.history,capacity: 320)
            vector(r.inputDelay,capacity: 16)
            append(r.iir)
            vector(r.fir,capacity: 24)
            #if OSCE
            words.append(s.enhancer.map { $0.noLACE ? 2 : 1 } ?? 0)
            var archive = SpeechStateArchive()
            if var enhancer = s.enhancer { enhancer.archive(&archive) }
            words += archive.output
            words += repeatElement(0,count: OSCESpeechEnhancer.capacity-archive.output.count)
            #endif
            let p = s.plc
            append([p.count,p.type,p.lagQ8,p.harmonic,p.scale,p.noiseScale,Int(p.seed),p.length,p.blocks,
                    p.energy,p.energyShift,p.ambientGain,Int(p.ambientSeed)])
            for a in [p.gains,p.lpc,p.excitation,p.ambientLSF,p.ambientExc,p.ambientMemory] { append(a) }
        }
    }

    mutating func readState(from words: UnsafeBufferPointer<UInt32>, cursor: inout Int) {
        func read(_ count: Int) -> [Int] {
            defer { cursor += count }
            return words[cursor..<cursor+count].map { Int(Int32(bitPattern: $0)) }
        }
        func vector(_ capacity: Int) -> [Int] {
            let count = read(1)[0]
            return Array(read(capacity).prefix(count))
        }
        let header = read(3)
        rate = header[0]; channels = header[1]; middleOnly = header[2] != 0
        midHistory = read(2); sideHistory = read(2); predictor = read(2); priorType = read(2); priorLag = read(2)
        for i in 0..<2 {
            let control = read(3)
            synthesis[i].lastGainIndex = control[0]
            synthesis[i].previousGain = Int32(control[1])
            synthesis[i].pitch = control[2]
            synthesis[i].previousFrequencies = vector(16)
            synthesis[i].lpcMemory = read(16)
            synthesis[i].history = vector(320)
            resamplers[i].inputDelay = vector(16)
            resamplers[i].iir = read(6)
            resamplers[i].fir = vector(24)
            #if OSCE
            let method = read(1)[0]
            if method != 0 {
                var enhancer = try! (method == 2 ? OSCESpeechEnhancer.noLace : OSCESpeechEnhancer.lace).get()
                var ar = SpeechStateArchive(reading: .init(rebasing: words[cursor..<cursor+OSCESpeechEnhancer.capacity]))
                enhancer.archive(&ar)
                synthesis[i].enhancer = enhancer
            }
            cursor += OSCESpeechEnhancer.capacity
            #endif
            var p = SILKConcealment()
            let v = read(13)
            p.count = v[0]; p.type = v[1]; p.lagQ8 = v[2]; p.harmonic = v[3]; p.scale = v[4]
            p.noiseScale = v[5]; p.seed = Int32(v[6]); p.length = v[7]; p.blocks = v[8]
            p.energy = v[9]; p.energyShift = v[10]; p.ambientGain = v[11]; p.ambientSeed = Int32(v[12])
            p.gains = read(2); p.lpc = read(16); p.excitation = read(320); p.ambientLSF = read(16)
            p.ambientExc = read(320); p.ambientMemory = read(16)
            synthesis[i].plc = p
        }
    }
}
