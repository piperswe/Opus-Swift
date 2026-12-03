// Multichannel masking from src/opus_multistream_encoder.c and celt/celt_encoder.c.
// Copyright 2012 Xiph.Org Foundation and contributors. See LICENSE.
struct SurroundAnalysis: Sendable {
    private static let positions = [
        [1,2,3], [1,3,1,3], [1,2,3,1,3], [1,2,3,1,3,0],
        [1,2,3,1,3,2,0], [1,2,3,1,3,1,3,0]
    ]
    private static let corrections: [Float] = [
        0.5,0.2924813,0.1609640,0.0849625,0.0437314,0.0221971,0.0111839,0.0056136,0.0028123,
        0,0,0,0,0,0,0,0
    ]
    #if FixedPoint
    private static let fixedCorrections = corrections.map { Int(($0*1024).rounded()) }
    #endif
    var overlap: [[CELTSignal]], emphasis: [CELTSignal]

    init(channels: Int) {
        overlap = .init(repeating: .init(repeating: 0,count: 120),count: channels)
        emphasis = .init(repeating: 0,count: channels)
    }

    private static func addLogEnergy(_ a: Float, _ b: Float) -> Float {
        let difference = abs(a-b), peak = max(a,b)
        guard difference < 8 else { return peak }
        #if FixedPoint
        let delta = Int(difference*1024), index = delta >> 9
        let fraction = (delta & 511) << 6
        let correction = fixedCorrections[index] + ((fraction*(fixedCorrections[index+1]-fixedCorrections[index])) >> 15)
        return peak+Float(correction)/1024
        #else
        let index = Int(2*difference), fraction = 2*difference-Float(index)
        return peak + corrections[index] + fraction*(corrections[index+1]-corrections[index])
        #endif
    }

    mutating func measure(_ pcm: [Float], rate: Int) -> [[Float]] {
        let channels = overlap.count, up = 48000/rate
        let n = pcm.count/channels*up, size = min(960,n)
        let lm = (size/120).trailingZeroBitCount
        let mode = CELTGeometry.standard, positions = Self.positions[channels-3]
        var energies = [[Float]]()
        var left = [Float](repeating: -28,count: 21), right = left
        for ch in 0..<channels {
            var input = overlap[ch]
            #if FixedPoint
            let coefficient = Int((mode.preemphasis[0]*32768).rounded())
            #endif
            for i in 0..<n {
                #if FixedPoint
                let sample = i.isMultiple(of: up) ? SILKFrameEncoder.sample(pcm[i/up*channels+ch]) : 0
                input.append((sample << 12)-emphasis[ch])
                emphasis[ch] = (coefficient*sample) >> 3
                #else
                let sample = i.isMultiple(of: up) ? pcm[i/up*channels+ch]*32768 : 0
                input.append(sample-emphasis[ch])
                emphasis[ch] = mode.preemphasis[0]*sample
                #endif
            }
            #if !FixedPoint
            if !(input.reduce(Float(0)) { $0+$1*$1 } < 1e18) {
                input = .init(repeating: 0,count: n+120)
                emphasis[ch] = 0
            }
            #endif
            var bands = [Float](repeating: -.infinity,count: 21)
            for start in stride(from: 0,to: n,by: size) {
                #if FixedPoint
                var bins = mode.forwardFixed(Array(input[start..<start+size+120]),level: lm)
                #else
                var bins = mode.forward(Array(input[start..<start+size+120]),level: lm)
                #endif
                if up != 1 {
                    for i in bins.indices { bins[i] = i < size/up ? bins[i]*CELTSignal(up) : 0 }
                }
                for band in bands.indices {
                    let span = (mode.edges[band] << lm)..<(mode.edges[band+1] << lm)
                    #if FixedPoint
                    let amplitude = CELTFixedMath.bandAmplitude(bins[span],logWidth: mode.logWidths[band],lm: lm)
                    bands[band] = max(bands[band],CELTFixedMath.bandLogAmplitude(amplitude,band: band))
                    #else
                    let energy = bins[span].reduce(Float(1e-27)) { $0+$1*$1 }
                    bands[band] = max(bands[band],energy.squareRoot())
                    #endif
                }
            }
            overlap[ch] = Array(input.suffix(120))
            #if !FixedPoint
            for i in bands.indices { bands[i] = CELTMath.log2(bands[i])-CELTFrameDecoder.means[i] }
            #endif
            for i in 1..<21 { bands[i] = max(bands[i],bands[i-1]-1) }
            for i in (0..<20).reversed() { bands[i] = max(bands[i],bands[i+1]-2) }
            for i in bands.indices {
                switch positions[ch] {
                case 1: left[i] = Self.addLogEnergy(left[i],bands[i])
                case 3: right[i] = Self.addLogEnergy(right[i],bands[i])
                case 2:
                    left[i] = Self.addLogEnergy(left[i],bands[i]-0.5)
                    right[i] = Self.addLogEnergy(right[i],bands[i]-0.5)
                default: break
                }
            }
            energies.append(bands)
        }
        #if FixedPoint
        let offset = Float(CELTFixedMath.log2(32768/(channels-1)) >> 1)/1024
        #else
        let offset = 0.5*CELTMath.log2(2/Float(channels-1))
        #endif
        for ch in 0..<channels {
            for i in 0..<21 {
                let mask: Float
                switch positions[ch] {
                case 1: mask = left[i]
                case 2: mask = min(left[i],right[i])
                case 3: mask = right[i]
                default: energies[ch][i] = 0; continue
                }
                energies[ch][i] -= mask+offset
            }
        }
        return energies
    }
}

struct CELTSurroundMask {
    var depth: Float = 0, trim: Float = 0
    var boosts = [Float](repeating: 0,count: 21)

    init(energy: [Float], channels: Int, previousBands: Int) {
        let edges = CELTGeometry.standard.edges, end = max(2,previousBands)
        var slope: Float = 0
        for ch in 0..<channels {
            for i in 0..<end {
                var mask = min(0.25,max(-2,energy[ch*21+i]))
                if mask > 0 {
                    #if FixedPoint
                    mask = Float(Int(mask*1024) >> 1)/1024
                    #else
                    mask *= 0.5
                    #endif
                }
                depth += mask*Float(edges[i+1]-edges[i])
                slope += mask*Float(1+2*i-end)
            }
        }
        #if FixedPoint
        let bias: Float = 205.0/1024
        depth = Float(Int(depth*1024)/(channels*edges[end]))/1024+bias
        let tilt = Int(slope*1024)*6/(channels*(end-1)*(end+1)*end)
        slope = Float(min(32,max(-32,tilt >> 1)))/1024
        #else
        let bias: Float = 0.2
        depth = depth/Float(channels*edges[end])+bias
        slope = min(0.031,max(-0.031,0.5*(slope*6/Float(channels*(end-1)*(end+1)*end))))
        #endif
        let middle = (0..<end).first { edges[$0+1] >= edges[end]/2 }!
        var boosted = 0
        for i in 0..<end {
            let unmasked = min(0,max(energy[i],energy[(channels-1)*21+i]))-(depth+slope*Float(i-middle))
            if unmasked > 0.25 { boosts[i] = unmasked-0.25; boosted += 1 }
        }
        if boosted >= 3 {
            depth += 0.25
            if depth > 0 {
                depth = 0; slope = 0
                boosts = .init(repeating: 0,count: 21)
            } else {
                for i in 0..<end { boosts[i] = max(0,boosts[i]-0.25) }
            }
        }
        depth += bias
        trim = 64*slope
    }
}
