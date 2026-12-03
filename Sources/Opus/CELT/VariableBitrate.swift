// Rate model and reservoir from celt/celt_encoder.c.
// Copyright 2007–2011 Xiph.Org Foundation and contributors. See LICENSE.
struct CELTVariableBitrate: Sendable {
    var reservoir = 0, drift = 0, frames = 0
    var average: Float = 0

    mutating func measure(_ energies: [Float], bands: Range<Int>, stride: Int, channels: Int,
                          transient: Bool, lm: Int) -> Float {
        #if FixedPoint
        var follow = -10240, sum = 0
        let offset = transient ? lm*512 : 0
        for i in bands {
            follow = max(follow-1024,Int((energies[i]*1024).rounded())-offset)
            if channels == 2 { follow = max(follow,Int((energies[stride+i]*1024).rounded())-offset) }
            sum += follow
        }
        let difference = Int(Int16(truncatingIfNeeded: sum/bands.count-Int(average*1024)))
        let change = min(3072,max(-1536,difference))
        average += Float(CELTFixedMath.q15(655,change))/1024
        return Float(change)/1024
        #else
        var follow: Float = -10, sum: Float = 0
        let offset = transient ? Float(lm)*0.5 : 0
        for i in bands {
            follow = max(follow-1,energies[i]-offset)
            if channels == 2 { follow = max(follow,energies[stride+i]-offset) }
            sum += follow
        }
        let change = min(3,max(-1.5,sum/Float(bands.count)-average))
        average += 0.02*change
        return change
        #endif
    }

    func target(rate: Int, equivalent: Int, lm: Int, channels: Int, geometry: CELTGeometry,
                allocation: EncoderAllocation, constrained: Bool, boost: Int, depth: Float,
                transient: Float, temporal: Float, pitchChanged: Bool, analysis: TonalityAnalysis.Spectrum?,
                surround: Float? = nil, isLFE: Bool = false) -> Int {
        let base = rate-(40*channels+20)*8 + (constrained ? ((-drift) >> (geometry.maxLM-lm)) : 0)
        let bands = allocation.previousCoded == 0 ? geometry.bands : allocation.previousCoded
        let stereoBands = min(allocation.intensity,bands)
        let side = channels == 2 ? geometry.edges[stereoBands] << lm : 0
        let bins = (geometry.edges[bands] << lm)+side
        var target = base
        if let analysis, analysis.activity < 0.4 { target -= Int(Float(bins*8)*(0.4-analysis.activity)) }
        if channels == 2 {
            let degrees = side-stereoBands
            #if FixedPoint
            let fraction = 26214*degrees/bins
            let saving = min(256,Int((allocation.stereoSaving*256).rounded()))-26
            target -= min(CELTFixedMath.q15(fraction,target), (saving*degrees*8) >> 8)
            #else
            let fraction = 0.8*Float(degrees)/Float(bins)
            target -= Int(min(fraction*Float(target),(min(1,allocation.stereoSaving)-0.1)*Float(degrees*8)))
            #endif
        }
        target += boost-(19 << lm)
        #if FixedPoint
        let estimate = Int((transient*16384).rounded())
        target += 2*CELTFixedMath.q15(estimate-721,target)
        #else
        target += Int((transient-0.044)*Float(target))
        #endif
        if let analysis, !isLFE {
            let tonal = max(0,analysis.tone-0.15)-0.12
            target += Int(Float(bins*8)*1.2*tonal)
            if pitchChanged { target += Int(Float(bins*8)*0.8) }
        }
        let fullBins = channels*(geometry.edges[geometry.bands-2] << lm)*8
        #if FixedPoint
        if let surround, !isLFE {
            let mask = Int((surround*1024).rounded())
            target = max(target/4,target+((mask*bins*8) >> 10))
        }
        let floor = (fullBins*Int((depth*1024).rounded())) >> 10
        target = min(target,max(floor,target >> 2))
        if constrained && (surround == nil || isLFE) {
            target = base+CELTFixedMath.q15(21955,target-base)
        }
        if surround == nil && estimate < 3277 {
            let amount = CELTFixedMath.q15(3329,max(0,min(32000,96000-equivalent)))
            let factor = (Int((temporal*1024).rounded())*amount) >> 10
            target += CELTFixedMath.q15(factor,target)
        }
        #else
        if let surround { target = max(target/4,target+Int(surround*Float(bins*8))) }
        let floor = Int(Float(fullBins)*depth)
        target = min(target,max(floor,target >> 2))
        if constrained && surround == nil { target = base+Int(0.67*Float(target-base)) }
        if surround == nil && !isLFE && transient < 0.2 {
            let amount = Float(max(0,min(32000,96000-equivalent)))*0.0000031
            target += Int(temporal*amount*Float(target))
        }
        #endif
        return min(2*base,target)
    }

    mutating func bytes(target: Int, rate: Int, minimum: Int, maximum: Int, lmDiff: Int,
                        constrained: Bool, silent: Bool = false) -> Int {
        var bytes = min(maximum,max(minimum,(target+32) >> 6))
        if silent { bytes = min(2,maximum) }
        #if FixedPoint
        let alpha: Int
        if frames < 970 { frames += 1; alpha = CELTFixedMath.reciprocal((frames+20) << 16) }
        else { alpha = 33 }
        #else
        let alpha: Float
        if frames < 970 { frames += 1; alpha = 1/Float(frames+20) } else { alpha = 0.001 }
        #endif
        if constrained {
            reservoir += bytes*64-rate
            let delta = silent ? 0 : target-rate
            #if FixedPoint
            drift += CELTFixedMath.q15(alpha,delta << lmDiff)
            #else
            drift += Int(alpha*Float(delta << lmDiff))
            #endif
            if reservoir < 0 {
                if !silent { bytes -= reservoir/64 }
                reservoir = 0
            }
        }
        return min(maximum,bytes)
    }
}
