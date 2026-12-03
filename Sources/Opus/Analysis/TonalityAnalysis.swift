// Streaming 24 kHz analysis from src/analysis.c. See LICENSE.
import Foundation

struct TonalityAnalysis: Sendable {
    struct Spectrum: Sendable {
        var tone: Float = 0, slope: Float = 0, activity: Float = 0, pitchRatio: Float = 1
        var leakage = [UInt8](repeating: 0, count: 19)
    }
    struct Observation: Sendable {
        var music: Float = 0, activity: Float = 0
        var bandwidth = -1
        var spectrum = Spectrum()
    }

    #if FixedPoint
    private typealias Sample = Int
    private static let fft = try! FixedFFT(size: 480)
    #else
    private typealias Sample = Float
    private static let fft = try! CELTFFT(size: 480, standardRoots: TonalityTables.roots)
    #endif
    private static let bands = [4,8,12,16,20,24,28,32,40,48,56,64,80,96,112,136,160,192,240]
    private var input = [Sample](repeating: 0, count: 240)
    var previousAngle = [Float](repeating: 0, count: 240), firstDifference = [Float](repeating: 0, count: 240)
    var secondDifference = [Float](repeating: 0, count: 240)
    var previousBand = [Float](repeating: 0, count: 18), low = [Float](repeating: 0, count: 18)
    var high = [Float](repeating: 0, count: 18), meanEnergy = [Float](repeating: 0, count: 19)
    var energy = [Float](repeating: 0, count: 144), logs = [Float](repeating: 0, count: 144)
    var memory = [Float](repeating: 0, count: 32), mean = [Float](repeating: 0, count: 4)
    var variance = [Float](repeating: 0, count: 9), recurrent = [Float](repeating: 0, count: 24)
    private var downsample = [Sample](repeating: 0, count: 3)
    var hp: Float = 0, loudness: Float = 0, lowCount: Float = 0, tone: Float = 0
    var count = 0, slot = 0, bandwidth = 0
    var records = [Observation](repeating: Observation(), count: 100)
    var write = 0, read = 0, subframe = 0, analyzedAhead = 0

    private mutating func append(_ pcm: ArraySlice<Float>, channels: Int, sampleRate: Int) {
        var mono = [Sample]()
        for i in stride(from: pcm.startIndex, to: pcm.endIndex, by: channels) {
            #if FixedPoint
            let left = SILKFrameEncoder.sample(pcm[i])
            let x = channels == 1 ? left << 12 : (left+SILKFrameEncoder.sample(pcm[i+1])) << 11
            #else
            let x = channels == 1 ? pcm[i] : (pcm[i]+pcm[i+1])*0.5
            #endif
            mono.append(x)
            if sampleRate == 16000 { mono.append(x); mono.append(x) }
        }
        if sampleRate == 24000 {
            input += mono
            return
        }
        #if FixedPoint
        var power: Int64 = 0
        for i in stride(from: 0, to: mono.count, by: 2) {
            let even = mono[i], odd = mono[i+1]
            let a = (19904*(even-downsample[0])) >> 15
            let first = downsample[0]+a
            downsample[0] = even+a
            let b = (4936*(odd-downsample[1])) >> 15
            input.append((first+downsample[1]+b) >> 1)
            downsample[1] = odd+b
            let c = (4936*(-odd-downsample[2])) >> 15
            let high = Int64(first+downsample[2]+c)
            downsample[2] = -odd+c
            power &+= high*high
        }
        if sampleRate == 48000 { hp += Float(Int32(truncatingIfNeeded: power >> 32)) }
        #else
        var power = 0.0
        for i in stride(from: 0, to: mono.count, by: 2) {
            let even = mono[i], odd = mono[i+1]
            let a = 0.6074371*(even-downsample[0])
            let first = downsample[0]+a
            downsample[0] = even+a
            let b = 0.15063*(odd-downsample[1])
            input.append(0.5*(first+downsample[1]+b))
            downsample[1] = odd+b
            if sampleRate == 48000 {
                let c = 0.15063*(-odd-downsample[2])
                let sample = first+downsample[2]+c
                downsample[2] = -odd+c
                power += Double(sample)*Double(sample)
            }
        }
        hp += Float(power)
        #endif
    }

    typealias Result = (music: Float, minimum: Float, maximum: Float, bandwidth: Int, spectrum: Spectrum, activity: Float)

    mutating func analyze(_ pcm: [Float], channels: Int, sampleRate: Int, lsb: Int, frameSize: Int? = nil) -> Result? {
        let requested = pcm.count/channels
        let available = min(requested & ~1,95*(sampleRate/50))
        let length = frameSize ?? requested
        var offset = min(analyzedAhead,available)*channels
        while offset < available*channels {
            let remaining = (720-input.count)*sampleRate/24000*channels
            let end = min(available*channels,offset+remaining)
            append(pcm[offset..<end], channels: channels, sampleRate: sampleRate)
            offset = end
            if input.count == 720 {
                #if FixedPoint
                let silence = input.allSatisfy { $0 == 0 }
                #else
                let silence = input.allSatisfy { abs($0) <= 1/Float(1 << lsb) }
                #endif
                records[write] = silence ? records[(write+99)%100] : observe(sampleRate: sampleRate, lsb: lsb)
                write = (write+1)%100
                input = Array(input.suffix(240))
                hp = 0
            }
        }
        analyzedAhead = max(0,available-length)
        return info(length: length, sampleRate: sampleRate)
    }

    mutating func info(length: Int, sampleRate: Int) -> Result? {
        var pos = read
        let lookahead = (write-read+100)%100
        subframe += length/(sampleRate/400)
        read = (read+subframe/8)%100
        subframe %= 8
        if length > sampleRate/50 && pos != write { pos = (pos+1)%100 }
        if pos == write { pos = (pos+99)%100 }
        let current = records[pos]
        guard current.bandwidth >= 0 else { return nil }
        var stats = current.spectrum, tones = stats.tone, peak = stats.tone, seen = 1
        var widest = current.bandwidth, span = 6, next = pos
        for _ in 0..<3 {
            next = (next+1)%100
            if next == write { break }
            widest = max(widest, records[next].bandwidth)
            tones += records[next].spectrum.tone
            peak = max(peak,records[next].spectrum.tone); seen += 1
            span -= 1
        }
        next = pos
        for _ in 0..<span {
            next = (next+99)%100
            if next == write { break }
            widest = max(widest, records[next].bandwidth)
        }
        var m = (pos+(lookahead>15 ? 5 : 0))%100, v = (pos+(lookahead>15 ? 1 : 0))%100
        let activity = records[v].activity
        var weight = max(0.1, activity), total = weight*records[m].music
        var minimum: Float = 1, maximum: Float = 0
        while true {
            m = (m+1)%100
            v = (v+1)%100
            if m == write || v == write { break }
            let a = records[v].activity
            minimum = min(minimum, (total-10*(activity-a))/weight)
            maximum = max(maximum, (total+10*(activity-a))/weight)
            weight += max(0.1, a)
            total += max(0.1, a)*records[m].music
        }
        let average = total/weight
        minimum = max(0, min(minimum, average))
        maximum = min(1, max(maximum, average))
        if lookahead < 10 {
            var lo = minimum, hi = maximum
            for _ in 0..<min(max(0, count-1), 15) {
                pos = (pos+99)%100
                lo = min(lo, records[pos].music)
                hi = max(hi, records[pos].music)
            }
            let blend = 1-0.1*Float(lookahead)
            minimum += blend*(max(0, lo-0.1*activity)-minimum)
            maximum += blend*(min(1, hi+0.1*activity)-maximum)
        }
        stats.tone = max(tones/Float(seen),peak-0.2)
        return (average, minimum, maximum, widest, stats, current.activity)
    }

    private mutating func observe(sampleRate: Int, lsb: Int) -> Observation {
        let alpha = 1/Float(min(10, 1+count)), alphaE = 1/Float(min(25, 1+count))
        let decay: Float = count <= 1 ? 1 : 1/Float(min(100, 1+count))
        #if FixedPoint
        var fixed = [FixedComplex](repeating: .zero, count: 480)
        for i in 0..<240 {
            let w = TonalityTables.window[i]
            fixed[i] = FixedComplex(Int(w*Float(input[i])), Int(w*Float(input[240+i])))
            fixed[479-i] = FixedComplex(Int(w*Float(input[479-i])), Int(w*Float(input[719-i])))
        }
        let spectrum = Self.fft.transform(fixed).map { ComplexPair(Float($0.x), Float($0.y)) }
        let energyScale: Float = 1/Float(Int64(1) << 54)
        #else
        let energyScale: Float = 1
        var z = [ComplexPair](repeating: .zero, count: 480)
        for i in 0..<240 {
            let w = TonalityTables.window[i]
            z[i] = ComplexPair(w*input[i], w*input[240+i])
            z[479-i] = ComplexPair(w*input[479-i], w*input[719-i])
        }
        let spectrum = Self.fft.transform(z.map { $0*0.002083333 }, scaled: false)
        #endif
        var tonality = [Float](repeating: 0, count: 240), tonality2 = tonality
        var noise = tonality, power = tonality
        let pi4 = Float(pow(Double.pi, 4)), scale = Float(0.5/Double.pi)
        for i in 1..<240 {
            let a = spectrum[i], b = spectrum[480-i]
            let angle = scale*CELTMath.fastAtan2(a.y-b.y, a.x+b.x)
            let angle2 = scale*CELTMath.fastAtan2(b.x-a.x, a.y+b.y)
            let d1 = angle-previousAngle[i], d2 = angle2-angle
            let dd1 = d1-firstDifference[i], dd2 = d2-d1
            var m1 = dd1-dd1.rounded(.toNearestOrEven), m2 = dd2-dd2.rounded(.toNearestOrEven)
            noise[i] = abs(m1)+abs(m2)
            m1 *= m1; m1 *= m1
            m2 *= m2; m2 *= m2
            let modulation = 0.25*(secondDifference[i]+m1+2*m2)
            tonality[i] = 1/(1+640*pi4*modulation)-0.015
            tonality2[i] = 1/(1+640*pi4*m2)-0.015
            previousAngle[i] = angle2
            firstDifference[i] = d2
            secondDifference[i] = m2
            power[i] = (a.x*a.x+b.x*b.x+a.y*a.y+b.y*b.y)*energyScale
        }
        for i in 2..<239 {
            let nearby = min(tonality2[i], max(tonality2[i-1], tonality2[i+1]))
            tonality[i] = 0.9*max(tonality[i], nearby-0.1)
        }
        var frameNoise: Float = 0, frameStationarity: Float = 0, relative: Float = 0
        var frameTone: Float = 0, maxTone: Float = 0, slope: Float = 0, level: Float = 0
        var maxEnergy: Float = 0, mask: Float = 0, detected = 0
        var belowPitch: Float = 0, abovePitch: Float = 0
        let dc = spectrum[0]
        let lowEnergy = power[1..<4].reduce((4*dc.x*dc.x+4*dc.y*dc.y)*energyScale,+)
        var bandLevels = [0.7213475*Float(log(Double(lowEnergy+1e-10)))]
        var masked = [Bool](repeating: false, count: 19)
        var logEnergy = [Float](repeating: 0, count: 18)
        let floorLevel: Float = 5.7e-4/Float(1 << max(0, lsb-8))
        let floorPower = floorLevel*floorLevel
        for b in 0..<18 {
            let range = Self.bands[b]..<Self.bands[b+1]
            var e: Float = 0, tonal: Float = 0, noisy: Float = 0
            for i in range {
                e += power[i]
                tonal += power[i]*max(0,tonality[i])
                noisy += power[i]*2*(0.5-noise[i])
            }
            guard e < 1e9 else { return Observation() }
            let logE = Float(log(Double(e+1e-10)))
            bandLevels.append(0.7213475*logE)
            if range.lowerBound < 64 { belowPitch += e } else { abovePitch += e }
            energy[slot*18+b] = e
            logs[slot*18+b] = logE
            logEnergy[b] = logE
            frameNoise += noisy/(1e-15+e)
            level += (e+1e-10).squareRoot()
            if count == 0 { high[b] = logE; low[b] = logE }
            if high[b] > low[b]+7.5 {
                if high[b]-logE > logE-low[b] { high[b] -= 0.01 } else { low[b] += 0.01 }
            }
            if logE > high[b] { high[b] = logE; low[b] = max(logE-15, low[b]) }
            else if logE < low[b] { low[b] = logE; high[b] = min(logE+15, high[b]) }
            relative += (logE-low[b])/(1e-5+(high[b]-low[b]))
            var l1: Float = 0, l2: Float = 0
            for j in 0..<8 { l1 += energy[j*18+b].squareRoot(); l2 += energy[j*18+b] }
            var stationarity = min(0.99, l1/Float(sqrt(1e-15+Double(8*l2))))
            stationarity *= stationarity; stationarity *= stationarity
            frameStationarity += stationarity
            previousBand[b] = max(tonal/(1e-15+e), stationarity*previousBand[b])
            frameTone += previousBand[b]
            if b >= 9 { frameTone -= previousBand[b-9] }
            maxTone = max(maxTone, (1+0.03*Float(b-18))*frameTone)
            slope += previousBand[b]*Float(b-8)
            maxEnergy = max(maxEnergy, e)
            meanEnergy[b] = max((1-decay)*meanEnergy[b], e)
            if e*1e9 > maxEnergy && (meanEnergy[b] > 3*floorPower*Float(range.count) || e > floorPower*Float(range.count)) { detected = b+1 }
            masked[b] = e < (bandwidth >= b+1 ? 0.01 : 0.05)*mask
            mask = max(0.05*mask, e)
        }
        if sampleRate == 48000 {
            var e = hp*(1/Float(3600))
            #if FixedPoint
            e *= 256*(1/Float(32767))*(1/Float(32767))
            #endif
            let ratio: Float = bandwidth == 20 ? 10 : 30
            abovePitch += e
            meanEnergy[18] = max((1-decay)*meanEnergy[18], e)
            if meanEnergy[18] > 3*ratio*floorPower*160 || e > ratio*floorPower*160 { detected = 20 }
            masked[18] = e < (bandwidth == 20 ? 0.01 : 0.05)*mask
        }
        if detected == 20 && masked[18] { detected -= 2 }
        else if (1...18).contains(detected) && masked[detected-1] { detected -= 1 }
        bandwidth = count <= 2 ? 20 : detected
        let db = 20*Float(log10(Double(level)))
        loudness = max(loudness-0.003, db)
        lowCount *= 1-alphaE
        if db < loudness-30 { lowCount += alphaE }
        var variability: Float = 0
        for i in 0..<8 {
            var nearest: Float = 1e15
            for j in 0..<8 where i != j {
                var distance: Float = 0
                for b in 0..<18 {
                    let d = logs[i*18+b]-logs[j*18+b]
                    distance += d*d
                }
                nearest = min(nearest, distance)
            }
            variability += nearest
        }
        var cepstrum = [Float](repeating: 0, count: 8), middle = cepstrum
        for i in 0..<8 {
            for b in 0..<16 {
                let weight = TonalityTables.dct[i*16+b]
                cepstrum[i] += weight*logEnergy[b]
                middle[i] += weight*0.5*(high[b]+low[b])
            }
        }
        relative = count < 10 ? 0.5 : relative/18
        frameNoise /= 18
        tone = max(maxTone/9, tone*0.8)
        slot = (slot+1)%8
        count = min(count+1, 10000)
        var features = [Float](repeating: 0, count: 25)
        for i in 0..<4 {
            features[i] = -0.12299*(cepstrum[i]+memory[i+24])+0.49195*(memory[i]+memory[i+16])+0.69693*memory[i+8]-1.4349*mean[i]
            mean[i] = (1-alpha)*mean[i]+alpha*cepstrum[i]
            features[i+4] = 0.63246*(cepstrum[i]-memory[i+24])+0.31623*(memory[i]-memory[i+16])
        }
        for i in 0..<3 {
            features[i+8] = 0.53452*(cepstrum[i]+memory[i+24])-0.26726*(memory[i]+memory[i+16])-0.53452*memory[i+8]
        }
        if count > 5 {
            for i in 0..<9 { variance[i] = (1-alpha)*variance[i]+alpha*features[i]*features[i] }
        }
        for i in 0..<4 { features[i] = cepstrum[i]-middle[i] }
        memory = cepstrum+memory.prefix(24)
        for i in 0..<9 { features[i+11] = variance[i].squareRoot()-TonalityTables.bias[i] }
        features[18] = (variability/8/18).squareRoot()-0.78
        features[20] = tone-0.154723
        features[21] = (frameNoise+(1-frameNoise)*relative)-0.724643
        features[22] = frameStationarity/18-0.743717
        features[23] = slope/64+0.069216
        features[24] = lowCount-0.067930
        let result = TonalityNetwork.classify(features, state: &recurrent)
        var from = bandLevels, to = bandLevels.map { $0-2.5 }
        for i in 1..<bandLevels.count {
            let step = Float(Self.bands[i]-Self.bands[i-1])*0.5
            from[i] = min(from[i],from[i-1]+step)
            to[i] = max(to[i],to[i-1]-step)
        }
        for i in (0..<17).reversed() {
            let step = Float(Self.bands[i+1]-Self.bands[i])*0.5
            from[i] = min(from[i],from[i+1]+step)
            to[i] = max(to[i],to[i+1]-step)
        }
        let leak = bandLevels.indices.map { i in
            let boost = max(0,to[i]-bandLevels[i])+max(0,bandLevels[i]-(from[i]+2.5))
            return UInt8(clamping: Int(floor(0.5+64*boost)))
        }
        let stats = Spectrum(tone: tone,slope: slope/64,activity: frameNoise+(1-frameNoise)*relative,
                             pitchRatio: abovePitch > belowPitch ? belowPitch/abovePitch : 1,leakage: leak)
        return Observation(music: result.music, activity: result.activity, bandwidth: bandwidth,spectrum: stats)
    }
}

extension TonalityAnalysis {
    static let storageWords = 720+720+54+19+288+32+4+9+24+3+4+8+1200

    func save() -> [UInt32] {
        var words = [count, slot, bandwidth, write, read, subframe, input.count, analyzedAhead].map(UInt32.init)
        for array in [previousAngle, firstDifference, secondDifference, previousBand, low, high, meanEnergy,
                      energy, logs, memory, mean, variance, recurrent] {
            words += array.map(\.bitPattern)
        }
        #if FixedPoint
        words += downsample.map { UInt32(truncatingIfNeeded: $0) }
        #else
        words += downsample.map(\.bitPattern)
        #endif
        words += [hp, loudness, lowCount, tone].map(\.bitPattern)
        #if FixedPoint
        words += input.map { UInt32(truncatingIfNeeded: $0) }
        #else
        words += input.map(\.bitPattern)
        #endif
        words += repeatElement(0, count: 720-input.count)
        for record in records {
            let stats = record.spectrum
            words += [stats.tone.bitPattern,stats.slope.bitPattern,stats.activity.bitPattern,stats.pitchRatio.bitPattern]
            for i in stride(from: 0,to: 19,by: 4) {
                var word: UInt32 = 0
                for j in i..<min(19,i+4) { word |= UInt32(stats.leakage[j]) << (8*(j-i)) }
                words.append(word)
            }
            words += [record.music.bitPattern, record.activity.bitPattern, UInt32(record.bandwidth+1)]
        }
        return words
    }

    init(restoring data: UnsafePointer<UInt32>) {
        var cursor = 0
        func integer() -> Int {
            defer { cursor += 1 }
            return Int(data[cursor])
        }
        func floats(_ count: Int) -> [Float] {
            defer { cursor += count }
            return UnsafeBufferPointer(start: data+cursor, count: count).map(Float.init(bitPattern:))
        }
        count = integer(); slot = integer(); bandwidth = integer()
        write = integer(); read = integer(); subframe = integer()
        let samples = integer()
        analyzedAhead = integer()
        previousAngle = floats(240); firstDifference = floats(240); secondDifference = floats(240)
        previousBand = floats(18); low = floats(18); high = floats(18); meanEnergy = floats(19)
        energy = floats(144); logs = floats(144); memory = floats(32); mean = floats(4)
        variance = floats(9); recurrent = floats(24)
        #if FixedPoint
        func signal(_ count: Int) -> [Int] {
            defer { cursor += count }
            return UnsafeBufferPointer(start: data+cursor, count: count).map { Int(Int32(bitPattern: $0)) }
        }
        downsample = signal(3)
        #else
        downsample = floats(3)
        #endif
        let values = floats(4)
        hp = values[0]; loudness = values[1]; lowCount = values[2]; tone = values[3]
        #if FixedPoint
        input = Array(signal(720).prefix(samples))
        #else
        input = Array(floats(720).prefix(samples))
        #endif
        for i in records.indices {
            let values = floats(4)
            let leak = (0..<19).map { UInt8(truncatingIfNeeded: data[cursor+$0/4] >> (8*($0%4))) }
            cursor += 5
            let stats = Spectrum(tone: values[0],slope: values[1],activity: values[2],pitchRatio: values[3],leakage: leak)
            records[i] = Observation(music: Float(bitPattern: data[cursor]), activity: Float(bitPattern: data[cursor+1]), bandwidth: Int(data[cursor+2])-1,spectrum: stats)
            cursor += 3
        }
    }
}
