// Application, mode and bandwidth thresholds from src/opus_encoder.c.
// Copyright 2011 Xiph.Org Foundation and contributors. See LICENSE.
struct EncoderRate {
    var frameRate: Int
    var bitrate: Int
    var vbr: Bool
    var complexity: Int
    var loss: Int

    func equivalent(channels: Int, mode: OpusMode? = nil) -> Int {
        var rate = bitrate - max(0, frameRate-50)*(40*channels+20)
        if !vbr { rate -= rate/12 }
        rate = rate*(90+complexity)/100
        switch mode {
        case .silk, .hybrid:
            if complexity < 2 { rate = rate*4/5 }
            rate -= rate*loss/(6*loss+10)
        case .celt:
            if complexity < 5 { rate = rate*9/10 }
        case nil:
            rate -= rate*loss/(12*loss+20)
        }
        return rate
    }

    func channels(_ input: Int, voice: Int, previous: Int) -> Int {
        guard input == 2 else { return 1 }
        let threshold = 17000 + ((voice*voice*2000) >> 14) + (previous == 2 ? -1000 : 1000)
        return equivalent(channels: input) > threshold ? 2 : 1
    }

    func bandwidth(equivalent: Int, voice: Int, previous: OpusBandwidth?) -> OpusBandwidth {
        let music = [9000, 9000, 11000, 12000], speech = [9000, 9000, 13500, 14000]
        let hysteresis = [700, 700, 1000, 2000]
        for i in (0..<4).reversed() {
            let band = OpusBandwidth(rawValue: OpusBandwidth.medium.rawValue+Int32(i))!
            var threshold = music[i] + ((voice*voice*(speech[i]-music[i])) >> 14)
            if let previous { threshold += previous.rawValue >= band.rawValue ? -hysteresis[i] : hysteresis[i] }
            if equivalent >= threshold { return band == .medium ? .wide : band }
        }
        return .narrow
    }

    func redundancyBytes(capacity: Int, channels: Int) -> Int {
        let overhead = 40*channels+20
        let target = 3*(bitrate+overhead*(200-frameRate))/2/1600
        let available = capacity*8-2*overhead
        let cap = (available*240/(240+48000/frameRate)+overhead)/8
        let bytes = min(target, cap)
        return bytes > 4+8*channels ? min(257, bytes) : 0
    }

    static func hybridSpeechRate(total: Int, channels: Int, bandwidth: OpusBandwidth, vbr: Bool, fec: Bool) -> Int {
        let totalRates = [0, 12000, 16000, 20000, 24000, 32000, 64000]
        let speech = fec ? [0, 11000, 15000, 18000, 21000, 28000, 50000] : [0, 10000, 13500, 16000, 18000, 22000, 38000]
        let rate = total/channels
        var result: Int
        if let i = (1..<totalRates.count).first(where: { totalRates[$0] > rate }) {
            let low = totalRates[i-1], high = totalRates[i]
            result = (speech[i-1]*(high-rate)+speech[i]*(rate-low))/(high-low)
        } else {
            result = speech[6]+(rate-totalRates[6])/2
        }
        if !vbr { result += 100 }
        if bandwidth == .superwide { result += 300 }
        return result*channels - (channels == 2 && rate >= 12000 ? 1000 : 0)
    }
}

struct StereoWidth {
    #if FixedPoint
    private var xx = 0, xy = 0, yy = 0, smoothed = 0, peak = 0
    var words: [UInt32] { [xx, xy, yy, smoothed, peak].map { UInt32(truncatingIfNeeded: $0) } }
    init() {}
    init(restoring words: UnsafePointer<UInt32>) {
        xx = Int(words[0]); xy = Int(words[1]); yy = Int(words[2])
        smoothed = Int(words[3]); peak = Int(words[4])
    }

    mutating func measure(_ pcm: [Float], frameRate: Int) -> Float {
        var left = 0, cross = 0, right = 0
        for i in stride(from: 0, to: pcm.count-7, by: 8) {
            var a = 0, b = 0, c = 0
            for j in stride(from: i, to: i+8, by: 2) {
                let x = SILKFrameEncoder.sample(pcm[j]), y = SILKFrameEncoder.sample(pcm[j+1])
                a += (x*x) >> 2
                b += (x*y) >> 2
                c += (y*y) >> 2
            }
            left += a >> 10
            cross += b >> 10
            right += c >> 10
        }
        let alpha = 32767-25*32767/max(50, frameRate)
        xx = max(0, xx+((alpha*(left-xx)) >> 15))
        xy = max(0, xy+((alpha*(cross-xy)) >> 15))
        yy = max(0, yy+((alpha*(right-yy)) >> 15))
        if max(xx, yy) > 210 {
            let l = CELTFixedMath.squareRoot(xx), r = CELTFixedMath.squareRoot(yy)
            xy = min(xy, l*r)
            let correlation = CELTFixedPitch.fractionalDivide(xy, 1+l*r) >> 16
            let ql = CELTFixedMath.squareRoot(l), qr = CELTFixedMath.squareRoot(r)
            let difference = 32767*abs(ql-qr)/(1+ql+qr)
            let width = (CELTFixedMath.squareRoot((1 << 30)-correlation*correlation)*difference) >> 15
            smoothed += (width-smoothed)/frameRate
            peak = max(peak-655/frameRate, smoothed)
        }
        return Float(min(32767, 20*peak))/32768
    }
    #else
    var xx: Float = 0, xy: Float = 0, yy: Float = 0
    var smoothed: Float = 0, peak: Float = 0

    var words: [UInt32] { [xx, xy, yy, smoothed, peak].map(\.bitPattern) }
    init() {}
    init(restoring words: UnsafePointer<UInt32>) {
        xx = Float(bitPattern: words[0]); xy = Float(bitPattern: words[1]); yy = Float(bitPattern: words[2])
        smoothed = Float(bitPattern: words[3]); peak = Float(bitPattern: words[4])
    }

    mutating func measure(_ pcm: [Float], frameRate: Int) -> Float {
        var left: Float = 0, cross: Float = 0, right: Float = 0
        for i in stride(from: 0, to: pcm.count-7, by: 8) {
            var a: Float = 0, b: Float = 0, c: Float = 0
            for j in stride(from: i, to: i+8, by: 2) {
                let x = pcm[j], y = pcm[j+1]
                a += x*x
                b += x*y
                c += y*y
            }
            left += a
            cross += b
            right += c
        }
        if !(left < 1e9 && right < 1e9) { left = 0; right = 0; cross = 0 }
        let alpha = 1 - 25/Float(max(50, frameRate))
        xx = max(0, xx+alpha*(left-xx))
        xy = max(0, xy+alpha*(cross-xy))
        yy = max(0, yy+alpha*(right-yy))
        if max(xx, yy) > 0.0008 {
            let l = xx.squareRoot(), r = yy.squareRoot()
            xy = min(xy, l*r)
            let correlation = xy/(1e-15+l*r)
            let levelDifference = abs(l.squareRoot()-r.squareRoot())/(1e-15+l.squareRoot()+r.squareRoot())
            let width = (1-correlation*correlation).squareRoot()*levelDifference
            smoothed += (width-smoothed)/Float(frameRate)
            peak = max(peak-0.02/Float(frameRate), smoothed)
        }
        return min(1, 20*peak)
    }
    #endif
}
