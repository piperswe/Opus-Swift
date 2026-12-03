// Coarse band energy quantization and two-pass intra selection from celt/quant_bands.c.
import Foundation

struct CoarseEnergy {
    var coder: RangeEncoder
    var energies: [Float], error: [Float]
    var penalty = 0

    init(coder: RangeEncoder, old: [Float], target: [Float], bands: Range<Int>, bandCount: Int,
         channels c: Int, lm: Int, budget: Int, capacity: Int, intra: Bool, isLFE: Bool = false) {
        self.coder = coder
        self.energies = old
        self.error = target
        if self.coder.tell+3 <= budget { self.coder.encodeBit(intra,logProbability: 3) }
        let coef: Float = intra ? 0 : [29440,26112,21248,16384][lm]/32768
        let beta: Float = intra ? 4915/32768 : [30147,22282,12124,6554][lm]/32768
        let decay: Float = isLFE ? 3 : bands.count > 10 ? min(16,0.125*Float(capacity)) : 16
        #if FixedPoint
        var prediction = [0,0] // Q17 accumulator, kept between adjacent bands.
        #else
        var prediction: [Float] = [0,0]
        #endif
        for i in bands {
            for ch in 0..<c {
                let k = ch*bandCount+i
                #if FixedPoint
                let old = Int(energies[k]*1024), x = Int(target[k]*1024)
                let base = ((Int(coef*32768)*max(-9216,old)+128) >> 8)+prediction[ch]
                let delta = (x << 7)-base
                var q = (delta+65536) >> 17
                let bound = max(-28672,old-Int(decay*1024))
                if q < 0 && x < bound { q = min(0,q+((bound-x) >> 10)) }
                #else
                let priorBand = coef*max(-9,energies[k])
                let base = priorBand+prediction[ch]
                // Separate the subtractions to keep the release's rounding at fine-energy boundaries.
                let delta = target[k]-priorBand-prediction[ch]
                var q = Int(floor(delta+0.5))
                let bound = max(-28,energies[k])-decay
                if q < 0 && target[k] < bound { q = min(0,q+Int(bound-target[k])) }
                #endif
                let desired = q
                let left = budget-self.coder.tell
                let available = left-3*c*(bands.upperBound-i)
                if i != bands.lowerBound && available < 30 {
                    if available < 24 { q = min(1,q) }
                    if available < 16 { q = max(-1,q) }
                }
                if isLFE && i >= 2 { q = min(q,0) }
                if left >= 15 {
                    let j = (2*lm+(intra ? 1 : 0))*42+2*min(i,20)
                    self.coder.encodeLaplace(&q,zeroFrequency: CELTModeTables.energyModel[j] << 7,decay: CELTModeTables.energyModel[j+1] << 6)
                } else if left >= 2 {
                    q = min(1,max(-1,q))
                    self.coder.encodeSymbol(q < 0 ? 1 : 2*q,icdf: [2,1,0],bits: 2)
                } else if left >= 1 {
                    q = min(0,q); self.coder.encodeBit(q != 0,logProbability: 1)
                } else { q = -1 }
                if !isLFE { penalty += abs(q-desired) }
                #if FixedPoint
                let residual = ((delta+64) >> 7)-(q << 10)
                error[k] = Float(Int16(truncatingIfNeeded: residual))/1024
                let reconstructed = (max(-28 << 17,base+(q << 17))+64) >> 7
                energies[k] = Float(Int16(truncatingIfNeeded: reconstructed))/1024
                prediction[ch] += (q << 17)-Int(beta*32768)*(q << 2)
                #else
                error[k] = delta-Float(q)
                energies[k] = base+Float(q)
                prediction[ch] = prediction[ch]+Float(q)-beta*Float(q)
                #endif
            }
        }
    }
}
