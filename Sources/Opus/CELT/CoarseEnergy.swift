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
        var prediction: [Float] = [0,0]
        for i in bands {
            for ch in 0..<c {
                let k = ch*bandCount+i
                let base = coef*max(-9,energies[k])+prediction[ch]
                let delta = target[k]-base
                var q = Int(floor(delta+0.5))
                let bound = max(-28,energies[k])-decay
                if q < 0 && target[k] < bound { q = min(0,q+Int(bound-target[k])) }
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
                    q = max(-1,min(0,q)); self.coder.encodeBit(q != 0,logProbability: 1)
                } else { q = -1 }
                if !isLFE { penalty += abs(q-desired) }
                error[k] = delta-Float(q)
                energies[k] = base+Float(q)
                prediction[ch] += Float(q)-beta*Float(q)
            }
        }
    }
}
