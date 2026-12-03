// PCM gain and stereo width transitions from src/opus_encoder.c.
// Copyright 2010–2011 Xiph.Org Foundation and Skype Limited. See LICENSE.
struct CELTInputFade: Sendable {
    var previousGain: Float = 1
    var previousWidth = 16384

    static func width(equivalentRate rate: Int) -> Int {
        if rate > 32000 { return 16384 }
        if rate < 16000 { return 0 }
        return 16384 - 2048*(32000-rate)/(rate-14000)
    }

    mutating func apply(_ input: [Float], channels: Int, sampleRate: Int,
                        highBandRate: Int?, width: Int) -> [Float] {
        #if FixedPoint
        let gain = highBandRate.map { 32767-(CELTFixedMath.exp2(-$0) >> 1) } ?? 32767
        let oldGain = min(32767, Int(previousGain*32768))
        let applyGain = gain < 32767 || oldGain < 32767
        let applyWidth = channels == 2 && (width < 16384 || previousWidth < 16384)
        let initialSide = 32767-min(32767, 2*previousWidth), finalSide = 32767-min(32767, 2*width)
        previousGain = Float(gain)/32768
        if channels == 2 { previousWidth = width }
        guard applyWidth || applyGain else { return input }
        let window = CELTGeometry.standard.fixedWindow, step = 48000/sampleRate
        var samples = input.map(SILKFrameEncoder.sample)
        for frame in 0..<samples.count/channels {
            let position = frame*step
            var amplitude = gain, side = finalSide
            if position < window.count {
                let blend = (window[position]*window[position]) >> 15
                amplitude = (blend*gain+(32767-blend)*oldGain) >> 15
                side = (blend*finalSide+(32767-blend)*initialSide) >> 15
            }
            let start = frame*channels
            if applyGain {
                for ch in 0..<channels { samples[start+ch] = (amplitude*samples[start+ch]) >> 15 }
            }
            if applyWidth {
                let difference = (((samples[start]-samples[start+1]) >> 1)*side) >> 15
                samples[start] -= difference
                samples[start+1] += difference
            }
        }
        return samples.map { Float($0)/32768 }
        #else
        let gain = highBandRate.map { 1 - CELTMath.exp2(-Float($0)/1024) } ?? 1
        let applyGain = gain < 1 || previousGain < 1
        let applyWidth = channels == 2 && (width < 16384 || previousWidth < 16384)
        defer {
            previousGain = gain
            if channels == 2 { previousWidth = width }
        }
        guard applyGain || applyWidth else { return input }
        let initialSide = 1-Float(previousWidth)/16384, finalSide = 1-Float(width)/16384
        let step = 48000/sampleRate
        let window = CELTModeTables.window
        var result = input
        for frame in 0..<input.count/channels {
            let position = frame*step
            var amplitude = gain, side = finalSide
            if position < window.count {
                let blend = window[position]*window[position]
                amplitude = blend*gain + (1-blend)*previousGain
                side = blend*finalSide + (1-blend)*initialSide
            }
            let start = frame*channels
            if applyGain {
                result[start] *= amplitude
                if channels == 2 { result[start+1] *= amplitude }
            }
            if applyWidth {
                let difference = (result[start]-result[start+1])*0.5*side
                result[start] -= difference
                result[start+1] += difference
            }
        }
        return result
        #endif
    }
}
