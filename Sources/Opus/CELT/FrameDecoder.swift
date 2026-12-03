// Derived from celt/celt_decoder.c, celt/bands.c, celt/quant_bands.c and celt/celt.c. See LICENSE.
import Foundation

struct CombFilter {
    let period: Int
    let gain: Float
    let tap: Int
    static let off = CombFilter(period: 0, gain: 0, tap: 0)
    static let taps: [[Float]] = [[0.306640625,0.2170410156,0.1296386719],
                                   [0.4638671875,0.2680664062,0], [0.7998046875,0.1000976562,0]]
    func apply(to buffer: [Float], at i: Int) -> Float {
        guard gain != 0 else { return 0 }
        let j = i - max(15, period), t = Self.taps[tap]
        return gain*t[0]*buffer[j] + gain*t[1]*(buffer[j-1]+buffer[j+1]) + gain*t[2]*(buffer[j-2]+buffer[j+2])
    }
}

struct CELTFrameDecoder {
    private let geometry: CELTGeometry
    private var energies = [Float](repeating: 0, count: 42)
    private var previous = [Float](repeating: -28, count: 42)
    private var prior = [Float](repeating: -28, count: 42)
    private var overlap = Array(repeating: [Float](repeating: 0, count: 60), count: 2)
    private var history = Array(repeating: [Float](repeating: 0, count: 2048), count: 2)
    private var emphasis: [Float] = [0,0]
    private var filter = CombFilter.off, oldFilter = CombFilter.off
    private var lossDuration = 0, lastPitch = 0
    private var skipPitch = true
    private var plcFilter = Array(repeating: [Float](repeating: 0,count: 24),count: 2)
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
                        let slope = max(previous[k]-e,0.5*(prior[k]-e))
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
        var norm = spectrum, masks = [[Int]](repeating: Array(repeating: 0, count: end), count: c)
        var balance = allocation.balance, dual = allocation.dual
        var offset = 0, update = true
        for i in bands {
            let start = edges[i]*m, stop = edges[i+1]*m, width = stop-start
            let tell = decoder.coder.tellFractional
            if i != firstBand { balance -= tell }
            decoder.band = i; decoder.resolution = tf[i]
            decoder.remaining = budget * 8 - anti - tell - 1
            let extra = i < allocation.coded ? balance / min(3, allocation.coded-i) : 0
            let b = i < allocation.coded ? max(0,min(16383,decoder.remaining+1,allocation.pulses[i]+extra)) : 0
            if (start-width >= edges[firstBand]*m || i == firstBand+1) && (update || offset == 0) { offset = i }
            if firstBand > 0 && i == firstBand+1 {
                let firstWidth = (edges[i]-edges[firstBand])*m
                for ch in 0..<(dual ? 2 : 1) {
                    for j in 0..<(width-firstWidth) { norm[ch][start+j] = norm[ch][start+firstWidth-width+j] }
                }
            }
            var fill = [Int](repeating: (1 << blocks) - 1, count: c)
            var low: Int?
            if offset > 0 && (spread != 3 || blocks > 1 || tf[i] < 0) {
                let k = max(edges[firstBand]*m, m * edges[offset] - width)
                low = k
                for ch in 0..<c {
                    fill[ch] = 0
                    for j in firstBand..<i where edges[j]*m < k+width && edges[j+1]*m > k { fill[ch] |= masks[ch][j] }
                }
            }
            if dual && i == allocation.intensity {
                dual = false
                for j in 0..<start { norm[0][j] = 0.5 * (norm[0][j] + norm[1][j]) }
            }
            #if FixedPoint
            let root = CELTFixedMath.squareRoot(width << 22)
            func fold(_ v: Float) -> Float { Float(CELTFixedMath.q15(root,Int((v*16384).rounded())))/1024 }
            #else
            let scale = Float(width).squareRoot()
            func fold(_ v: Float) -> Float { v*scale }
            #endif
            if c == 2 && !dual {
                let result = decoder.stereo(n: width, bits: b, blocks: blocks,
                                            low: low.map { Array(norm[0][$0..<$0+width]) }, lm: lm, fill: fill[0] | fill[1])
                spectrum[0].replaceSubrange(start..<stop, with: result.0.samples)
                spectrum[1].replaceSubrange(start..<stop, with: result.1.samples)
                masks[0][i] = result.0.mask; masks[1][i] = result.1.mask
                norm[0].replaceSubrange(start..<stop, with: result.2.map(fold))
            } else {
                for ch in 0..<c {
                    let result = decoder.mono(n: width, bits: dual ? b/2 : b, blocks: blocks,
                                              low: low.map { Array(norm[ch][$0..<$0+width]) }, lm: lm, fill: fill[ch])
                    spectrum[ch].replaceSubrange(start..<stop, with: result.samples)
                    norm[ch].replaceSubrange(start..<stop, with: result.samples.map(fold))
                    masks[ch][i] = result.mask
                }
            }
            balance += allocation.pulses[i] + tell
            update = b > width * 8
        }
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
                let threshold = 0.5 * CELTMath.exp2(-0.125 * Float(depth))
                for ch in 0..<c where masks[ch][i] != (1 << m) - 1 {
                    let k = ch*geometry.bands+i
                    let prev1 = c == 1 ? max(previous[i],previous[geometry.bands+i]) : previous[k]
                    let prev2 = c == 1 ? max(prior[i],prior[geometry.bands+i]) : prior[k]
                    let diff = max(0, energies[k]-min(prev1,prev2))
                    let amp = min(threshold, 2 * CELTMath.exp2(-diff) * (lm == 3 ? 1.41421356 : 1)) / Float(width).squareRoot()
                    let start = edges[i]*m
                    for block in 0..<m where masks[ch][i] & (1 << block) == 0 {
                        for j in stride(from: start+block, to: start+width, by: m) {
                            seed = seed &* 1664525 &+ 1013904223
                            spectrum[ch][j] = seed & 0x8000 != 0 ? amp : -amp
                        }
                    }
                    let energy = spectrum[ch][start..<start+width].reduce(Float(1e-15)) { $0+$1*$1 }
                    let factor = 1 / energy.squareRoot()
                    for j in start..<start+width { spectrum[ch][j] *= factor }
                }
            }
        }
        for ch in 0..<c {
            for i in bands {
                if silence { energies[ch*geometry.bands+i] = -28 }
                #if FixedPoint
                let log = energies[ch*geometry.bands+i]+Self.means[i]
                for j in edges[i]*m..<edges[i+1]*m {
                    spectrum[ch][j] = silence || j >= n/downsample ? 0 : CELTFixedMath.gain(spectrum[ch][j],logEnergy: log)
                }
                #else
                let gain = CELTMath.exp2(min(32, energies[ch*geometry.bands+i] + Self.means[i]))
                for j in edges[i]*m..<edges[i+1]*m { spectrum[ch][j] = silence || j >= n/downsample ? 0 : spectrum[ch][j]*gain }
                #endif
            }
        }
        if c == 1 && channels == 2 { spectrum.append(spectrum[0]) }
        if c == 2 && channels == 1 {
            for i in 0..<n { spectrum[0][i] = 0.5 * (spectrum[0][i] + spectrum[1][i]) }
        }
        var pcm = [Float](repeating: 0, count: channels*n/downsample)
        for ch in 0..<channels {
            var signal = history[ch]
            for block in 0..<blocks {
                let input = stride(from: block, to: n, by: blocks).map { spectrum[ch][$0] }
                let output = geometry.backward(input,level: transient ? 0 : lm,previous: overlap[ch])
                signal += output.prefix(n/blocks)
                overlap[ch] = Array(output.suffix(geometry.window.count/2))
            }
            for i in 0..<n {
                let a = i < geometry.shortSize ? oldFilter : filter, b = i < geometry.shortSize ? filter : nextFilter
                let j = 2048+i, phase = i < geometry.shortSize ? i : i-geometry.shortSize
                let weight = phase < geometry.window.count ? geometry.window[phase] * geometry.window[phase] : 1
                signal[j] += (1-weight)*a.apply(to: signal, at: j) + weight*b.apply(to: signal, at: j)
                let sample = signal[j] + 1e-30 + emphasis[ch]
                emphasis[ch] = geometry.preemphasis[0]*sample-geometry.preemphasis[1]*signal[j]
                if i.isMultiple(of: downsample) { pcm[(i/downsample)*channels+ch] = geometry.preemphasis[3]*sample / 32768 }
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
        for k in energies.indices { background[k] = min(background[k]+Float(min(160,lossDuration+m))*0.001,energies[k]) }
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
        for array in [energies, previous, prior, overlap[0], overlap[1], history[0], history[1], emphasis] {
            words += array.map(\.bitPattern)
        }
        for comb in [filter, oldFilter] {
            words += [UInt32(comb.period), comb.gain.bitPattern, UInt32(comb.tap)]
        }
        words += [finalRange, phaseInversionDisabled ? 1 : 0,UInt32(lossDuration),UInt32(lastPitch),skipPitch ? 1 : 0]
        for a in [plcFilter[0],plcFilter[1],background] { words += a.map(\.bitPattern) }
    }

    mutating func readState(from words: UnsafeBufferPointer<UInt32>, cursor: inout Int) {
        func floats(_ n: Int) -> [Float] {
            defer { cursor += n }
            return words[cursor..<cursor+n].map(Float.init(bitPattern:))
        }
        func comb() -> CombFilter {
            defer { cursor += 3 }
            return CombFilter(period: Int(words[cursor]), gain: Float(bitPattern: words[cursor+1]), tap: Int(words[cursor+2]))
        }
        energies = floats(2*geometry.bands); previous = floats(2*geometry.bands); prior = floats(2*geometry.bands)
        overlap = [floats(geometry.window.count/2), floats(geometry.window.count/2)]
        history = [floats(2048), floats(2048)]
        emphasis = floats(2)
        filter = comb(); oldFilter = comb()
        finalRange = words[cursor]; phaseInversionDisabled = words[cursor+1] != 0
        lossDuration = Int(words[cursor+2]); lastPitch = Int(words[cursor+3]); skipPitch = words[cursor+4] != 0
        cursor += 5
        plcFilter = [floats(24),floats(24)]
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
            var signal: [Float]
            if noise {
                var spectrum = [Float](repeating: 0,count: n)
                for band in bands {
                    let k = ch*geometry.bands+band
                    energies[k] = max(background[k],energies[k]-(lossDuration == 0 ? 1.5 : 0.5))
                    let start = geometry.edges[band]*m, end = geometry.edges[band+1]*m
                    var energy = Float(1e-15)
                    for i in start..<end {
                        finalRange = finalRange &* 1664525 &+ 1013904223
                        spectrum[i] = Float(Int32(bitPattern: finalRange) >> 20)
                        energy += spectrum[i]*spectrum[i]
                    }
                    let scale = CELTMath.exp2(min(32,energies[k]+Self.means[band]))/energy.squareRoot()
                    for i in start..<end { spectrum[i] = i < n/downsample ? spectrum[i]*scale : 0 }
                }
                signal = geometry.backward(spectrum,level: lm,previous: overlap[ch])
                overlap[ch] = Array(signal.suffix(window.count/2))
            } else {
                if lossDuration == 0 { plcFilter[ch] = CELTPitch.predictor(Array(history[ch].suffix(1024)),order: 24,window: window) }
                signal = CELTPitch.extrapolate(history[ch],period: lastPitch,count: n+window.count,filter: plcFilter[ch],first: lossDuration == 0)
                let extended = history[ch] + signal
                let base = history[ch].count+n
                let tail = (0..<window.count).map { signal[n+$0] - filter.apply(to: extended,at: base+$0) }
                for i in 0..<window.count/2 { overlap[ch][i] = window[i]*tail[window.count-1-i]+window[window.count-1-i]*tail[i] }
            }
            history[ch] = Array((history[ch]+signal.prefix(n)).suffix(2048))
            for i in 0..<n {
                let x = signal[i]+1e-30+emphasis[ch]
                emphasis[ch] = geometry.preemphasis[0]*x-geometry.preemphasis[1]*signal[i]
                if i.isMultiple(of: downsample) { pcm[(i/downsample)*channels+ch] = geometry.preemphasis[3]*x/32768 }
            }
        }
        if noise { skipPitch = true }
        lossDuration = min(10000,lossDuration+m)
        return pcm
    }
}
