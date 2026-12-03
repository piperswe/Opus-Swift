// Derived from celt/celt_decoder.c, celt/bands.c, celt/quant_bands.c and celt/celt.c. See LICENSE.
import Foundation

struct CombFilter: Equatable {
    let period: Int
    let gain: Float
    let tap: Int
    static let off = CombFilter(period: 0, gain: 0, tap: 0)
    static let taps: [[Float]] = [[0.306640625,0.2170410156,0.1296386719],
                                   [0.4638671875,0.2680664062,0], [0.7998046875,0.1000976562,0]]
    #if FixedPoint
    // The constant-coefficient path uses rounded tap gains directly. The overlap
    // path multiplies those gains by the squared Q15 window before filtering.
    func fixedSample(to next: Self, at i: Int, fraction: Int, sign: Int, from read: (Int) -> Int) -> Int {
        let x = read(i)
        if gain == 0 && next.gain == 0 { return x }
        func contribution(_ filter: Self, weight: Int?) -> Int {
            guard filter.gain != 0 else { return 0 }
            let taps = Self.taps[filter.tap]
            let g = sign*Int(filter.gain*32768)
            func coefficient(_ index: Int) -> Int {
                let tap = (g*Int((taps[index]*32768).rounded())+16384) >> 15
                return weight.map { ($0*tap) >> 15 } ?? tap
            }
            let j = i-max(15,filter.period)
            return ((coefficient(0)*read(j)) >> 15)
                + ((coefficient(1)*(read(j+1)+read(j-1))) >> 15)
                + ((coefficient(2)*(read(j+2)+read(j-2))) >> 15)
        }
        let y: Int
        if self == next || fraction == 32768 {
            if next.gain == 0 { return x }
            y = x+contribution(next,weight: nil)
        } else {
            y = x+contribution(self,weight: 32767-fraction)+contribution(next,weight: fraction)
        }
        return max(-300000000,min(300000000,y))
    }
    #else
    private func accumulate(_ sample: Float, from buffer: [Float], at i: Int, weight: Float) -> Float {
        guard gain != 0, weight != 0 else { return sample }
        let j = i - max(15, period), taps = Self.taps[tap]
        let center = weight * (gain * taps[0])
        let inner = weight * (gain * taps[1])
        let outer = weight * (gain * taps[2])
        return sample + center * buffer[j] + inner * (buffer[j+1] + buffer[j-1])
            + outer * (buffer[j+2] + buffer[j-2])
    }
    #endif

    func transition(to next: Self, input: [CELTSignal], at i: Int, fraction: Float, sign: Float) -> CELTSignal {
        #if FixedPoint
        return fixedSample(to: next,at: i,fraction: Int(fraction*32768),sign: sign < 0 ? -1 : 1) { input[$0] }
        #else
        if self == next || fraction == 1 {
            return next.accumulate(input[i], from: input, at: i, weight: sign)
        }
        let initial = accumulate(input[i], from: input, at: i, weight: sign * (1 - fraction))
        return next.accumulate(initial, from: input, at: i, weight: sign * fraction)
        #endif
    }
}

struct CELTFrameDecoder {
    private let geometry: CELTGeometry
    private var energies = [Float](repeating: 0, count: 42)
    private var previous = [Float](repeating: -28, count: 42)
    private var prior = [Float](repeating: -28, count: 42)
    private var overlap = Array(repeating: [CELTSignal](repeating: 0, count: 60), count: 2)
    private var history = Array(repeating: [CELTSignal](repeating: 0, count: 2048), count: 2)
    private var emphasis = CELTEmphasis()
    private var filter = CombFilter.off, oldFilter = CombFilter.off
    private var lossDuration = 0, lastPitch = 0
    private var skipPitch = true
    private var plcFilter = Array(repeating: [CELTSignal](repeating: 0,count: 24),count: 2)
    private var background = [Float](repeating: 0,count: 42)
    var phaseInversionDisabled = false
    var pitch: Int { filter.period }
    private(set) var finalRange: UInt32 = 0
    static let means: [Float] = [103,100,92,85,81,77,72,70,78,75,73,71,78,74,69,72,70,74,76,71,60,60,60,60,60].map { $0/16 }
    static let transforms = CELTGeometry.standard.transforms

    init(geometry: CELTGeometry = .standard) {
        self.geometry = geometry
        energies = .init(repeating: 0,count: 2*geometry.bands)
        previous = .init(repeating: -28,count: energies.count); prior = previous
        background = .init(repeating: 0,count: energies.count)
        overlap = .init(repeating: .init(repeating: 0,count: geometry.window.count/2),count: 2)
    }

    mutating func decode(_ bytes: ArraySlice<UInt8>, header: PacketHeader,
                         channels: Int, downsample: Int, shared: RangeDecoder? = nil, firstBand: Int = 0,
                         duration: Int? = nil, customEnd: Int? = nil) throws -> [Float] {
        guard bytes.count > 1 else { throw OpusError.unimplemented }
        let lm = duration ?? Int((header.toc >> 3) & 3), m = 1 << lm, n = geometry.shortSize * m
        let c = header.channels, budget = bytes.count * 8
        let standardEnd: Int
        switch header.bandwidth {
        case .narrow: standardEnd = 13
        case .medium, .wide: standardEnd = 17
        case .superwide: standardEnd = 19
        case .full: standardEnd = 21
        }
        let end = customEnd ?? standardEnd
        let bands = firstBand..<end, edges = geometry.edges
        var coder = shared ?? RangeDecoder(bytes)
        let silence = coder.tell >= budget || (coder.tell == 1 && coder.decodeBit(logProbability: 15))
        if silence { coder.advanceBitAccounting(by: budget - coder.tell) }
        var nextFilter = CombFilter.off
        if firstBand == 0 && coder.tell + 16 <= budget && coder.decodeBit(logProbability: 1) {
            let octave = Int(coder.decodeUInt(total: 6))
            let period = (16 << octave) + Int(coder.decodeBits(count: 4 + octave)) - 1
            let gain = 0.09375 * Float(coder.decodeBits(count: 3) + 1)
            let tap = coder.tell + 2 <= budget ? coder.decodeSymbol(icdf: [2,1,0], bits: 2) : 0
            nextFilter = CombFilter(period: period, gain: gain, tap: tap)
        }
        let transient = lm > 0 && coder.tell + 3 <= budget && coder.decodeBit(logProbability: 3)
        let intra = coder.tell + 3 <= budget && coder.decodeBit(logProbability: 3)
        if c == 1 { for i in bands { energies[i] = max(energies[i], energies[geometry.bands+i]) } }
        let coef: Float = intra ? 0 : [29440,26112,21248,16384][lm] / 32768
        let beta: Float = (intra ? 4915 : [30147,22282,12124,6554][lm]) / 32768
        if lossDuration == 0 { skipPitch = false }
        if !intra && lossDuration != 0 {
            let missing = Float(min(10,lossDuration >> lm))
            for ch in 0..<2 {
                for i in bands {
                    let k = ch*geometry.bands+i, e = energies[k]
                    if e < max(previous[k],prior[k]) {
                        #if FixedPoint
                        let slope = max(previous[k]-e,Float(Int((prior[k]-e)*1024) >> 1)/1024)
                        #else
                        let slope = max(previous[k]-e,0.5*(prior[k]-e))
                        #endif
                        energies[k] = max(-20,e-max(0,(1+missing)*slope))
                    } else { energies[k] = min(e,previous[k],prior[k]) }
                    energies[k] -= lm == 0 ? 1.5 : (lm == 1 ? 0.5 : 0)
                }
            }
        }
        #if FixedPoint
        var priorQ17 = [0,0]
        #else
        var prediction: [Float] = [0,0]
        #endif
        for i in bands {
            let p = (lm * 2 + (intra ? 1 : 0)) * 42 + 2 * min(i,20)
            for ch in 0..<c {
                let left = budget - coder.tell
                let delta: Int
                if left >= 15 {
                    delta = coder.decodeLaplace(zeroFrequency: CELTModeTables.energyModel[p] << 7,
                                                decay: CELTModeTables.energyModel[p+1] << 6)
                } else if left >= 2 {
                    let symbol = coder.decodeSymbol(icdf: [2,1,0], bits: 2)
                    delta = (symbol >> 1) ^ -(symbol & 1)
                } else if left >= 1 { delta = coder.decodeBit(logProbability: 1) ? -1 : 0 }
                else { delta = -1 }
                let q = Float(delta), k = ch * geometry.bands + i
                #if FixedPoint
                let old = Int((max(-9,energies[k])*1024).rounded())
                let energy = max(-28 << 17, ((Int(coef*32768)*old+128) >> 8)+priorQ17[ch]+(delta << 17))
                energies[k] = Float((energy+64) >> 7)/1024
                priorQ17[ch] += (delta << 17)-Int(beta*32768)*(delta << 2)
                #else
                energies[k] = coef * max(-9, energies[k]) + prediction[ch] + q
                prediction[ch] = prediction[ch] + q - beta * q
                #endif
            }
        }
        var tf = [Int](repeating: 0, count: end)
        var probability = transient ? 2 : 4
        let reserve = lm > 0 && coder.tell + probability + 1 <= budget
        var current = 0, changed = 0
        for i in bands {
            if coder.tell + probability <= budget - (reserve ? 1 : 0) && coder.decodeBit(logProbability: probability) {
                current ^= 1
            }
            changed |= current
            tf[i] = current
            probability = transient ? 4 : 5
        }
        let tfBase = lm * 8 + (transient ? 4 : 0)
        let table = CELTModeTables.tfSelect
        let select = reserve && table[tfBase+changed] != table[tfBase+2+changed] && coder.decodeBit(logProbability: 1)
        for i in bands { tf[i] = table[tfBase + (select ? 2 : 0) + tf[i]] }
        let spread = coder.tell + 4 <= budget ? coder.decodeSymbol(icdf: [25,23,2,0], bits: 5) : 2
        var caps = [Int](repeating: 0, count: end), boosts = caps
        var logp = 6, available = budget * 8
        for i in bands {
            let width = c * (edges[i+1]-edges[i]) * m
            caps[i] = ((geometry.caps[geometry.bands*(2*lm+c-1)+i] + 64) * width) >> 2
            let quanta = min(width * 8, max(48,width))
            var p = logp
            while coder.tellFractional + 8*p < available && boosts[i] < caps[i] {
                guard coder.decodeBit(logProbability: p) else { break }
                boosts[i] += quanta; available -= quanta; p = 1
            }
            if boosts[i] > 0 { logp = max(2,logp - 1) }
        }
        let trim = coder.tellFractional + 48 <= available
            ? coder.decodeSymbol(icdf: [126,124,119,109,87,41,19,9,4,2,0], bits: 7) : 5
        let bits = budget * 8 - coder.tellFractional - 1
        let anti = transient && lm >= 2 && bits >= 8*(lm+2) ? 8 : 0
        let allocation = CELTAllocation(bands: bands, channels: c, lm: lm, boosts: boosts,
                                       caps: caps, trim: trim, budget: bits-anti, decoder: &coder,geometry: geometry)
        for i in bands where allocation.fine[i] > 0 {
            let count = allocation.fine[i]
            for ch in 0..<c {
                let q = Float(coder.decodeBits(count: count))
                energies[ch*geometry.bands+i] += (q + 0.5) / Float(1 << count) - 0.5
            }
        }
        var decoder = BandDecoder(coder: coder, seed: finalRange, remaining: 0,
                                  spread: CELTSpread(rawValue: spread)!, intensity: allocation.intensity, disableInversion: phaseInversionDisabled)
        decoder.geometry = geometry
        let blocks = transient ? m : 1
        var spectrum = Array(repeating: [Float](repeating: 0, count: n), count: c)
        var folding = BandFolding(channels: c,samples: n,bands: end)
        var balance = allocation.balance, dual = allocation.dual
        for i in bands {
            let start = edges[i]*m, stop = edges[i+1]*m, width = stop-start
            let tell = decoder.coder.tellFractional
            if i != firstBand { balance -= tell }
            decoder.band = i; decoder.resolution = tf[i]
            decoder.remaining = budget * 8 - anti - tell - 1
            let extra = i < allocation.coded ? balance / min(3, allocation.coded-i) : 0
            let b = i < allocation.coded ? max(0,min(16383,decoder.remaining+1,allocation.pulses[i]+extra)) : 0
            let (low,fill) = folding.source(band: i,first: firstBand,edges: edges,m: m,blocks: blocks,
                                            spread: decoder.spread,resolution: tf[i],dual: dual,bits: b)
            if dual && i == allocation.intensity {
                dual = false
                for j in 0..<start {
                    let sum = folding.normalized[0][j]+folding.normalized[1][j]
                    #if FixedPoint
                    folding.normalized[0][j] = Float(Int(sum*1024) >> 1)/1024
                    #else
                    folding.normalized[0][j] = 0.5*sum
                    #endif
                }
            }
            if c == 2 && !dual {
                let result = decoder.stereo(n: width, bits: b, blocks: blocks,
                                            low: low.map { Array(folding.normalized[0][$0..<$0+width]) }, lm: lm, fill: fill[0] | fill[1])
                spectrum[0].replaceSubrange(start..<stop, with: result.0.samples)
                spectrum[1].replaceSubrange(start..<stop, with: result.1.samples)
                folding.write(result.2,at: start,band: i,channel: 0,mask: result.0.mask)
                folding.setMask(result.1.mask,channel: 1,band: i)
            } else {
                for ch in 0..<c {
                    let result = decoder.mono(n: width, bits: dual ? b/2 : b, blocks: blocks,
                                              low: low.map { Array(folding.normalized[ch][$0..<$0+width]) }, lm: lm, fill: fill[ch])
                    spectrum[ch].replaceSubrange(start..<stop, with: result.samples)
                    folding.write(result.samples,at: start,band: i,channel: ch,mask: result.mask)
                }
            }
            balance += allocation.pulses[i] + tell
        }
        let masks = folding.collapseMasks
        coder = decoder.coder
        let repair = anti > 0 && coder.decodeBits(count: 1) != 0
        var left = budget - coder.tell
        for priority in 0...1 {
            for i in bands where left >= c && allocation.fine[i] < 8 && allocation.priority[i] == priority {
                for ch in 0..<c {
                    energies[ch*geometry.bands+i] += (Float(coder.decodeBits(count: 1)) - 0.5) / Float(2 << allocation.fine[i])
                    left -= 1
                }
            }
        }
        guard coder.tell <= budget else { throw OpusError.internalError }
        if repair {
            var seed = decoder.seed
            for i in bands {
                let width = (edges[i+1] - edges[i])*m
                let depth = (1 + allocation.pulses[i]) / width
                for ch in 0..<c where masks[ch][i] != (1 << m) - 1 {
                    let k = ch*geometry.bands+i
                    let prev1 = c == 1 ? max(previous[i],previous[geometry.bands+i]) : previous[k]
                    let prev2 = c == 1 ? max(prior[i],prior[geometry.bands+i]) : prior[k]
                    let diff = max(0, energies[k]-min(prev1,prev2))
                    BandFolding.repair(&spectrum[ch],start: edges[i]*m,width: width,lm: lm,
                                       mask: masks[ch][i],depth: depth,energyDifference: diff,seed: &seed)
                }
            }
        }
        #if FixedPoint
        var bins = Array(repeating: [Int](repeating: 0,count: n),count: c)
        #else
        var bins = spectrum
        #endif
        for ch in 0..<c {
            for i in bands {
                if silence { energies[ch*geometry.bands+i] = -28 }
                #if FixedPoint
                let log = energies[ch*geometry.bands+i]+Self.means[i]
                for j in edges[i]*m..<edges[i+1]*m {
                    bins[ch][j] = silence || j >= n/downsample ? 0 : CELTFixedMath.gain(spectrum[ch][j],logEnergy: log)
                }
                #else
                let gain = CELTMath.exp2(min(32, energies[ch*geometry.bands+i] + Self.means[i]))
                for j in edges[i]*m..<edges[i+1]*m { bins[ch][j] = silence || j >= n/downsample ? 0 : spectrum[ch][j]*gain }
                #endif
            }
        }
        if c == 1 && channels == 2 { bins.append(bins[0]) }
        if c == 2 && channels == 1 {
            for i in 0..<n {
                #if FixedPoint
                bins[0][i] = (bins[0][i] >> 1)+(bins[1][i] >> 1)
                #else
                bins[0][i] = 0.5 * (bins[0][i] + bins[1][i])
                #endif
            }
        }
        var pcm = [Float](repeating: 0, count: channels*n/downsample)
        for ch in 0..<channels {
            var signal = history[ch]
            for block in 0..<blocks {
                let input = stride(from: block, to: n, by: blocks).map { bins[ch][$0] }
                let output = geometry.backward(input,level: transient ? 0 : lm,previous: overlap[ch])
                signal += output.prefix(n/blocks)
                overlap[ch] = Array(output.suffix(geometry.window.count/2))
            }
            for i in 0..<n {
                let a = i < geometry.shortSize ? oldFilter : filter, b = i < geometry.shortSize ? filter : nextFilter
                let j = 2048+i, phase = i < geometry.shortSize ? i : i-geometry.shortSize
                let weight = geometry.combFraction(at: phase)
                signal[j] = a.transition(to: b, input: signal, at: j, fraction: weight, sign: 1)
                let sample = emphasis.synthesis(signal[j],geometry: geometry,channel: ch)
                if i.isMultiple(of: downsample) { pcm[(i/downsample)*channels+ch] = sample }
            }
            history[ch] = Array(signal.suffix(2048))
        }
        oldFilter = lm == 0 ? filter : nextFilter
        filter = nextFilter
        if c == 1 { for i in 0..<geometry.bands { energies[geometry.bands+i] = energies[i] } }
        if !transient { prior = previous; previous = energies }
        else { for i in previous.indices { previous[i] = min(previous[i], energies[i]) } }
        for ch in 0..<2 {
            for i in 0..<geometry.bands where !bands.contains(i) { energies[geometry.bands*ch+i] = 0; previous[geometry.bands*ch+i] = -28; prior[geometry.bands*ch+i] = -28 }
        }
        #if FixedPoint
        let increase = Float(min(160,lossDuration+m))/1024
        #else
        let increase = Float(min(160,lossDuration+m))*0.001
        #endif
        for k in energies.indices { background[k] = min(background[k]+increase,energies[k]) }
        lossDuration = 0
        finalRange = coder.range
        return pcm
    }
}

// The libopus C ABI promises that memcpy() creates an independent decoder. Store
// numeric words inline in the caller's allocation, including all filter history.
extension CELTFrameDecoder {
    static let stateWordCount = 3*42 + 2*60 + 2*2048 + 2 + 6 + 2 + 3 + 48 + 42

    func writeState(into words: inout [UInt32]) {
        for array in [energies, previous, prior] {
            words += array.map(\.bitPattern)
        }
        for a in overlap+history { words += a.map(CELTGeometry.signalWord) }
        words += emphasis.words
        for comb in [filter, oldFilter] {
            words += [UInt32(comb.period), comb.gain.bitPattern, UInt32(comb.tap)]
        }
        words += [finalRange, phaseInversionDisabled ? 1 : 0,UInt32(lossDuration),UInt32(lastPitch),skipPitch ? 1 : 0]
        for a in plcFilter { words += a.map(CELTGeometry.signalWord) }
        words += background.map(\.bitPattern)
    }

    mutating func readState(from words: UnsafeBufferPointer<UInt32>, cursor: inout Int) {
        func floats(_ n: Int) -> [Float] {
            defer { cursor += n }
            return words[cursor..<cursor+n].map(Float.init(bitPattern:))
        }
        func signals(_ n: Int) -> [CELTSignal] {
            defer { cursor += n }
            return words[cursor..<cursor+n].map(CELTGeometry.storedSignal)
        }
        func comb() -> CombFilter {
            defer { cursor += 3 }
            return CombFilter(period: Int(words[cursor]), gain: Float(bitPattern: words[cursor+1]), tap: Int(words[cursor+2]))
        }
        energies = floats(2*geometry.bands); previous = floats(2*geometry.bands); prior = floats(2*geometry.bands)
        overlap = [signals(geometry.window.count/2), signals(geometry.window.count/2)]
        history = [signals(2048), signals(2048)]
        emphasis = CELTEmphasis(restoring: words.baseAddress!+cursor); cursor += 2
        filter = comb(); oldFilter = comb()
        finalRange = words[cursor]; phaseInversionDisabled = words[cursor+1] != 0
        lossDuration = Int(words[cursor+2]); lastPitch = Int(words[cursor+3]); skipPitch = words[cursor+4] != 0
        cursor += 5
        plcFilter = [signals(24),signals(24)]
        background = floats(2*geometry.bands)
    }
}

extension CELTFrameDecoder {
    mutating func conceal(lm: Int, bands: Range<Int>, channels: Int, downsample: Int) -> [Float] {
        let m = 1 << lm, n = geometry.shortSize*m, window = geometry.window
        let noise = lossDuration >= 40 || bands.lowerBound != 0 || skipPitch
        if !noise && lossDuration == 0 { lastPitch = CELTPitch.period(history.prefix(channels)) }
        var pcm = [Float](repeating: 0,count: n*channels/downsample)
        for ch in 0..<channels {
            var signal: [CELTSignal]
            if noise {
                var spectrum = [CELTSignal](repeating: 0,count: n)
                for band in bands {
                    let k = ch*geometry.bands+band
                    energies[k] = max(background[k],energies[k]-(lossDuration == 0 ? 1.5 : 0.5))
                    let start = geometry.edges[band]*m, end = geometry.edges[band+1]*m
                    guard band < geometry.effective else { continue }
                    #if FixedPoint
                    let noise = (start..<end).map { _ -> Int in
                        finalRange = finalRange &* 1664525 &+ 1013904223
                        return Int(Int32(bitPattern: finalRange) >> 20)
                    }
                    let normalized = CELTFixedMath.normalize(noise,gain: 1,epsilon: 1)
                    for i in start..<end where i < n/downsample {
                        spectrum[i] = CELTFixedMath.gain(normalized[i-start],logEnergy: energies[k]+Self.means[band])
                    }
                    #else
                    var energy = Float(1e-15)
                    for i in start..<end {
                        finalRange = finalRange &* 1664525 &+ 1013904223
                        spectrum[i] = Float(Int32(bitPattern: finalRange) >> 20)
                        energy += spectrum[i]*spectrum[i]
                    }
                    let scale = CELTMath.exp2(min(32,energies[k]+Self.means[band]))/energy.squareRoot()
                    for i in start..<end { spectrum[i] = i < n/downsample ? spectrum[i]*scale : 0 }
                    #endif
                }
                signal = geometry.backward(spectrum,level: lm,previous: overlap[ch])
                overlap[ch] = Array(signal.suffix(window.count/2))
            } else {
                #if FixedPoint
                if lossDuration == 0 { plcFilter[ch] = CELTFixedPitch.lossPredictor(history[ch],window: geometry.fixedWindow) }
                signal = CELTFixedPitch.extrapolate(history[ch],period: lastPitch,count: n+window.count,
                                                    filter: plcFilter[ch],window: geometry.fixedWindow,first: lossDuration == 0)
                #else
                if lossDuration == 0 { plcFilter[ch] = CELTPitch.predictor(Array(history[ch].suffix(1024)),order: 24,window: window) }
                signal = CELTPitch.extrapolate(history[ch],period: lastPitch,count: n+window.count,filter: plcFilter[ch],first: lossDuration == 0)
                #endif
                let extended = history[ch] + signal
                let base = history[ch].count+n
                let tail = (0..<window.count).map { filter.transition(to: filter,input: extended,at: base+$0,fraction: 1,sign: -1) }
                for i in 0..<window.count/2 {
                    let j = window.count-1-i
                    #if FixedPoint
                    overlap[ch][i] = CELTFixedMath.q15(geometry.fixedWindow[i],tail[j])+CELTFixedMath.q15(geometry.fixedWindow[j],tail[i])
                    #else
                    overlap[ch][i] = window[i]*tail[j]+window[j]*tail[i]
                    #endif
                }
            }
            history[ch] = Array((history[ch]+signal.prefix(n)).suffix(2048))
            for i in 0..<n {
                let sample = emphasis.synthesis(signal[i],geometry: geometry,channel: ch)
                if i.isMultiple(of: downsample) { pcm[(i/downsample)*channels+ch] = sample }
            }
        }
        if noise { skipPitch = true }
        lossDuration = min(10000,lossDuration+m)
        return pcm
    }
}
