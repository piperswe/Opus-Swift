// Four-band SILK voice activity estimator from silk/VAD.c and silk/ana_filt_bank_1.c.
// Copyright 2006-2011 Skype Limited. See LICENSE.
struct SILKVoiceActivity {
    static let storageWords = 24
    private static let bias = [50,25,16,12]
    private var filter = [Int](repeating: 0,count: 6)
    private var highpass = 0, frames = 15
    private var lastEnergy = [Int](repeating: 0,count: 4)
    private var noise = bias.map { 100*$0 }
    private var inverseNoise = bias.map { Int(Int32.max)/(100*$0) }
    private var averageRatio = [Int](repeating: 25600,count: 4)

    private mutating func split(_ input: [Int], at stage: Int) -> (low: [Int], high: [Int]) {
        var low = [Int](), high = [Int]()
        for i in stride(from: 0,to: input.count,by: 2) {
            let a = input[i] << 10, b = input[i+1] << 10
            let diff = a-filter[2*stage]
            let even = diff+((diff * -24290) >> 16), odd = ((b-filter[2*stage+1])*10788) >> 16
            let x = filter[2*stage]+even, y = filter[2*stage+1]+odd
            filter[2*stage] = a+even
            filter[2*stage+1] = b+odd
            low.append(Int(Int16(clamping: (y+x+1024) >> 11)))
            high.append(Int(Int16(clamping: (y-x+1024) >> 11)))
        }
        return (low,high)
    }

    private static func logQ7(_ value: Int) -> Int {
        let bits = UInt32(value), zeros = bits.leadingZeroBitCount
        let fraction = Int(((bits << zeros) >> 24) & 127)
        return (31-zeros)*128+fraction+((fraction*(128-fraction)*179) >> 16)
    }

    private static func sigmoid(_ input: Int) -> Int {
        let x = abs(input)
        guard x < 192 else { return input < 0 ? 0 : 32767 }
        let i = x >> 5, delta = [237,153,73,30,12,7][i]*(x&31)
        if input < 0 { return [16384,8812,3906,1554,589,219][i]-delta }
        return [16384,23955,28861,31213,32178,32548][i]+delta
    }

    mutating func analyze(_ samples: [Int], rate: Int) -> (activity: Int, tilt: Int, quality: [Int]) {
        let first = split(samples,at: 0), second = split(first.low,at: 1), third = split(second.low,at: 2)
        var bands = [third.low,third.high,second.high,first.high]
        for i in bands[0].indices {
            let sample = bands[0][i] >> 1
            bands[0][i] = sample-highpass
            highpass = sample
        }
        let minimum = frames < 1000 ? 32767/((frames >> 4)+1) : 0
        frames = min(frames+1,1000)
        var squared = 0, tilt = 0, power = 0, ratios = [Int]()
        for b in bands.indices {
            let width = bands[b].count/4
            var energy = lastEnergy[b]
            for subframe in 0..<4 {
                let base = subframe*width
                let block = bands[b][base..<base+width].reduce(0) { partial, x in
                    let s = x >> 3
                    return partial+s*s
                }
                energy = min(Int(Int32.max),energy+(subframe == 3 ? block >> 1 : block))
                lastEnergy[b] = block
            }
            let biased = min(Int(Int32.max),energy+Self.bias[b])
            let inv = Int(Int32.max)/biased
            let coefficient: Int
            if biased > noise[b]*8 { coefficient = 128 }
            else if biased < noise[b] { coefficient = 1024 }
            else { coefficient = (((inv*noise[b]) >> 16)*2048) >> 16 }
            inverseNoise[b] += ((inv-inverseNoise[b])*max(coefficient,minimum)) >> 16
            noise[b] = min(0xffffff,Int(Int32.max)/inverseNoise[b])
            let speech = energy-noise[b]
            power += (b+1)*(speech >> 4)
            guard speech > 0 else { ratios.append(256); continue }
            let ratio = energy < 0x800000 ? (energy << 8)/(noise[b]+1) : energy/((noise[b] >> 8)+1)
            ratios.append(ratio)
            var snr = Self.logQ7(ratio)-1024
            squared += snr*snr
            if speech < (1 << 20) { snr = ((SILKConcealment.sqrtApprox(speech) << 6)*snr) >> 16 }
            tilt += ([30000,6000,-12000,-12000][b]*snr) >> 16
        }
        var activity = Self.sigmoid(((45000*3*SILKConcealment.sqrtApprox(squared/4)) >> 16)-128)
        if samples.count == 20*rate { power >>= 1 }
        if power <= 0 { activity >>= 1 }
        else if power < 16384 { activity = ((32768+SILKConcealment.sqrtApprox(power << 16))*activity) >> 16 }
        var smooth = (4096*((activity*activity) >> 16)) >> 16
        if samples.count == 10*rate { smooth >>= 1 }
        var quality = [Int]()
        for i in 0..<4 {
            averageRatio[i] += ((ratios[i]-averageRatio[i])*smooth) >> 16
            quality.append(Self.sigmoid((3*(Self.logQ7(averageRatio[i])-1024)-2048) >> 4))
        }
        return (min(255,activity >> 7),2*(Self.sigmoid(tilt)-16384),quality)
    }

    func state() -> [UInt32] {
        ([highpass,frames]+filter+lastEnergy+noise+inverseNoise+averageRatio).map { UInt32(truncatingIfNeeded: $0) }
    }
    mutating func restore(_ words: UnsafePointer<UInt32>) {
        let values = UnsafeBufferPointer(start: words,count: Self.storageWords).map { Int(Int32(bitPattern: $0)) }
        highpass = values[0]; frames = values[1]; filter = Array(values[2..<8])
        lastEnergy = Array(values[8..<12]); noise = Array(values[12..<16])
        inverseNoise = Array(values[16..<20]); averageRatio = Array(values[20..<24])
    }
}
