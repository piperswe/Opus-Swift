// CELT spectral tilt, stereo and spreading decisions from celt_encoder.c and bands.c.
import Foundation

struct EncoderAllocation {
    var intensity = 0, previousCoded = 0, tonalAverage = 256
    var stereoSaving: Float = 0
    var spread = CELTSpread.normal

    mutating func chooseIntensity(equivalentRate: Int, bands: Range<Int>) {
        let thresholds = [1,2,3,4,5,6,7,8,16,24,36,44,50,56,62,67,72,79,88,106,134]
        let hysteresis = [1,1,1,1,1,1,1,2,2,2,2,2,2,2,3,3,4,5,6,8,8]
        let rate = equivalentRate/1000, old = min(21,intensity)
        var index = thresholds.firstIndex { rate < $0 } ?? 21
        if index > old && rate < thresholds[old]+hysteresis[old] { index = old }
        if index < old && rate > thresholds[old-1]-hysteresis[old-1] { index = old }
        intensity = max(bands.lowerBound,min(bands.upperBound,index))
    }

    func dualStereo(_ spectrum: [[Float]], geometry: CELTGeometry, lm: Int) -> Bool {
        guard spectrum.count == 2 && lm > 0 else { return false }
        let count = geometry.edges[min(13,geometry.bands)] << lm
        var lr: Float = 1e-15, ms: Float = 1e-15
        for i in 0..<count {
            let l = spectrum[0][i], r = spectrum[1][i]
            lr += abs(l)+abs(r); ms += abs(l+r)+abs(l-r)
        }
        return Float(2*count+(lm <= 1 ? 5 : 13))*0.707107*ms > Float(2*count)*lr
    }

    mutating func trim(_ spectrum: [[Float]], logEnergy: [Float], bands: Range<Int>, geometry: CELTGeometry,
              equivalentRate: Int, lm: Int, tfEstimate: Float, toneSlope: Float? = nil, surround: Float = 0) -> Int {
        guard bands.lowerBound == 0, bands.count > 1 else { stereoSaving = 0; return 5 }
        var value: Float = equivalentRate < 64000 ? 4 : (equivalentRate < 80000 ? 4+Float((equivalentRate-64000) >> 10)/16 : 5)
        if spectrum.count == 2 {
            var sum: Float = 0
            for i in 0..<min(8,bands.count) {
                let range = (geometry.edges[i] << lm)..<(geometry.edges[i+1] << lm)
                sum += range.reduce(0) { $0+spectrum[0][$1]*spectrum[1][$1] }
            }
            let corr = min(1,abs(sum*0.125))
            let logXC = CELTMath.log2(1.001-corr*corr)
            var minimum = corr
            if intensity > 8 {
                for i in 8..<intensity {
                    let range = (geometry.edges[i] << lm)..<(geometry.edges[i+1] << lm)
                    let partial = range.reduce(Float(0)) { $0+spectrum[0][$1]*spectrum[1][$1] }
                    minimum = min(minimum,abs(partial))
                }
            }
            stereoSaving = min(stereoSaving+0.25,-0.5*max(0.5*logXC,CELTMath.log2(1.001-minimum*minimum)))
            value += max(-4,0.75*logXC)
        }
        var difference: Float = 0
        for ch in spectrum.indices {
            for i in 0..<bands.count-1 {
                difference += logEnergy[ch*geometry.bands+i]*Float(2+2*i-bands.count)
            }
        }
        difference /= Float(spectrum.count*(bands.count-1))
        value -= min(2,max(-2,(difference+1)/6))
        value -= surround
        value -= 2*tfEstimate
        if let toneSlope { value -= max(-2,min(2,2*(toneSlope+0.05))) }
        return max(0,min(10,Int(floor(0.5+value))))
    }

    mutating func chooseSpread(_ spectrum: [[Float]], complexity: Int, capacity: Int, geometry: CELTGeometry,
                               bands: Range<Int>, lm: Int, transient: Bool, weights: [Int], prefilter: inout CELTPrefilter, updatePitch: Bool) {
        if complexity == 0 { spread = .none; prefilter.tapDecision = 0; return }
        if bands.lowerBound > 0 { spread = transient ? .normal : .aggressive; return }
        if transient || complexity < 3 || capacity < 10*spectrum.count { spread = .normal; return }
        var sum = 0, count = 0, high = 0
        for ch in spectrum {
            for i in bands {
                let start = geometry.edges[i] << lm, stop = geometry.edges[i+1] << lm, width = stop-start
                guard width > 8 else { continue }
                var counts = [0,0,0]
                for k in start..<stop {
                    let power = ch[k]*ch[k]*Float(width)
                    if power < 0.25 { counts[0] += 1 }
                    if power < 0.0625 { counts[1] += 1 }
                    if power < 0.015625 { counts[2] += 1 }
                }
                if i > geometry.bands-4 { high += 32*(counts[0]+counts[1])/width }
                sum += weights[i]*counts.filter { 2*$0 >= width }.count
                count += weights[i]
            }
        }
        if updatePitch {
            if high > 0 { high /= spectrum.count*(4-geometry.bands+bands.upperBound) }
            prefilter.highFrequencyAverage = (prefilter.highFrequencyAverage+high)/2
            high = prefilter.highFrequencyAverage + (prefilter.tapDecision == 2 ? 4 : (prefilter.tapDecision == 0 ? -4 : 0))
            prefilter.tapDecision = high > 22 ? 2 : (high > 18 ? 1 : 0)
        }
        guard count > 0 else { spread = .none; return }
        tonalAverage = ((sum << 8)/count+tonalAverage) >> 1
        let score = (3*tonalAverage+((3-spread.rawValue) << 7)+66) >> 2
        spread = score < 80 ? .aggressive : (score < 256 ? .normal : (score < 384 ? .light : .none))
    }

    mutating func update(coded: Int) {
        previousCoded = previousCoded == 0 ? coded : min(previousCoded+1,max(previousCoded-1,coded))
    }
}
