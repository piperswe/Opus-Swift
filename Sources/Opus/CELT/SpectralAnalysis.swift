// Dynamic allocation and time-frequency resolution from celt/celt_encoder.c.
import Foundation

struct CELTSpectralAnalysis {
    var maximumDepth: Float = -31.9
    var totalBoost = 0
    var offsets: [Int]
    var importance: [Int]
    var spreadWeight: [Int]

    init(logEnergy: [Float], longEnergy: [Float], previous: [Float], geometry: CELTGeometry,
         channels: Int, bands: Range<Int>, lm: Int, capacity: Int, depth: Int,
         transient: Bool, vbr: Bool, constrained: Bool, leakage: [UInt8] = [], surround: CELTSurroundMask? = nil, isLFE: Bool = false) {
        let end = bands.upperBound, count = geometry.bands
        offsets = .init(repeating: 0,count: end)
        importance = .init(repeating: 13,count: end)
        spreadWeight = .init(repeating: 32,count: end)
        guard end >= 3 else { return }
        #if FixedPoint
        typealias Level = Int
        let unit = 1024
        func level(_ value: Float) -> Level { Int((value*1024).rounded()) }
        func stored(_ value: Level) -> Level { Int(Int16(truncatingIfNeeded: value)) }
        var peak = -32666
        #else
        typealias Level = Float
        let unit: Float = 1
        func level(_ value: Float) -> Level { value }
        func stored(_ value: Level) -> Level { value }
        var peak: Float = -31.9
        #endif
        var noise = [Level](), signal = [Level]()
        for i in 0..<end {
            #if FixedPoint
            let floor = 64*geometry.logWidths[i]+512+(9-depth)*unit
                - level(CELTFrameDecoder.means[i])+6*(i+5)*(i+5)
            #else
            let floor = Float(geometry.logWidths[i])/16+0.5+Float(9-depth)
                - CELTFrameDecoder.means[i]+0.0062*Float((i+5)*(i+5))
            #endif
            noise.append(floor)
            var strength = stored(level(logEnergy[i])-floor)
            if channels == 2 { strength = stored(max(strength,level(logEnergy[count+i])-floor)) }
            signal.append(strength)
        }
        for ch in 0..<channels {
            for i in 0..<end { peak = stored(max(peak,level(logEnergy[ch*count+i])-noise[i])) }
        }
        maximumDepth = Float(peak)/Float(unit)
        var mask = signal
        for i in 1..<end { mask[i] = max(mask[i],mask[i-1]-2*unit) }
        for i in (0..<end-1).reversed() { mask[i] = max(mask[i],mask[i+1]-3*unit) }
        let floor = max(0,peak-12*unit)
        for i in 0..<end {
            let smr = stored(signal[i]-max(mask[i],floor))
            #if FixedPoint
            let shift = -((max(-5*unit,min(0,smr))+512) >> 10)
            #else
            let shift = min(5,max(0,-Int(Foundation.floor(0.5+smr))))
            #endif
            spreadWeight[i] = 32 >> shift
        }
        guard !isLFE, capacity >= 30+5*lm else { return }
        var follower = [Level](repeating: 0,count: count*channels), last = 0
        for ch in 0..<channels {
            let base = ch*count
            var energy = longEnergy[base..<base+end].map(level)
            if lm == 0 { for i in 0..<min(8,end) { energy[i] = max(energy[i],level(previous[base+i])) } }
            follower[base] = energy[0]
            for i in 1..<end {
                if energy[i] > energy[i-1]+unit/2 { last = i }
                follower[base+i] = min(follower[base+i-1]+3*unit/2,energy[i])
            }
            for i in (0..<last).reversed() {
                follower[base+i] = min(follower[base+i],follower[base+i+1]+2*unit,energy[i])
            }
            for i in 0..<end {
                let range: Range<Int>
                if i < 2 { range = 0..<3 }
                else if i >= end-2 { range = end-3..<end }
                else { range = i-2..<i+3 }
                let median = energy[range].sorted()[range.count/2]
                follower[base+i] = max(follower[base+i], median-unit, noise[i])
            }
        }
        var total = 0, capped = false
        let cap = (2*capacity/3)*64
        for i in bands {
            var excess: Level
            if channels == 2 {
                let right = max(follower[count+i], follower[i]-4*unit)
                let left = max(follower[i], right-4*unit)
                let sum = max(0,level(logEnergy[i])-left)+max(0,level(logEnergy[count+i])-right)
                excess = stored(sum/2)
            } else { excess = stored(max(0,level(logEnergy[i])-follower[i])) }
            if let surround { excess = max(excess,level(surround.boosts[i])) }
            #if FixedPoint
            importance[i] = (13*CELTFixedMath.exp2(min(excess,4*unit))+32768) >> 16
            #else
            importance[i] = Int(0.5+13*CELTMath.exp2(min(excess,4)))
            #endif
            if capped { continue }
            if (!vbr || constrained) && !transient { excess /= 2 }
            if i < 8 { excess = stored(excess*2) }
            if i >= 12 { excess /= 2 }
            if i < leakage.count { excess = stored(excess+Level(leakage[i])*unit/64) }
            excess = min(4*unit,excess)
            let width = channels*(geometry.edges[i+1]-geometry.edges[i]) << lm
            let quantum = min(8*width,max(48,width))
            #if FixedPoint
            let boostQ10 = width < 6 ? excess : (width > 48 ? 8*excess : excess*width/6)
            let boost = boostQ10 >> 10
            #else
            let boost = width < 6 ? Int(excess) : (width > 48 ? Int(8*excess) : Int(excess*Float(width)/6))
            #endif
            if (!vbr || (constrained && !transient)) && (total+boost*quantum)/64 > 2*capacity/3 {
                offsets[i] = cap-total
                total = cap
                capped = true
            } else {
                offsets[i] = boost
                total += boost*quantum
            }
        }
        totalBoost = total
    }

    static func haar(_ data: inout [Float], step: Int, units: Float = 16384) {
        for base in stride(from: 0,to: data.count-2*step+1,by: 2*step) {
            for k in 0..<step {
                #if FixedPoint
                let a = Int((data[base+k]*units).rounded()), b = Int((data[base+step+k]*units).rounded())
                data[base+k] = Float(Int16(truncatingIfNeeded: CELTFixedMath.p15(23170,a+b)))/units
                data[base+step+k] = Float(Int16(truncatingIfNeeded: CELTFixedMath.p15(23170,a-b)))/units
                #else
                let a = data[base+k]*0.70710678, b = data[base+step+k]*0.70710678
                data[base+k] = a+b
                data[base+step+k] = a-b
                #endif
            }
        }
    }

    func resolution(_ spectrum: [Float], geometry: CELTGeometry, end: Int, lm: Int, transient: Bool,
                    estimate: Float, capacity: Int) -> (select: Int, bands: [Int]) {
        #if FixedPoint
        let estimateQ14 = Int((estimate*16384).rounded())
        let bias = (1311 * max(-4096,8192-estimateQ14)) >> 14
        func score(_ data: [Float], level: Int) -> Int {
            let sum = data.reduce(0) { $0+abs(Int(($1*16384).rounded())) }
            return sum+CELTFixedMath.q15(level*bias,sum)
        }
        #else
        let bias = 0.04*max(-0.25,0.5-estimate)
        func score(_ data: [Float], level: Int) -> Float {
            let sum = data.reduce(Float(0)) { $0+abs($1) }
            return sum+Float(level)*bias*sum
        }
        #endif
        var metrics = [Int]()
        for i in 0..<end {
            let width = geometry.edges[i+1]-geometry.edges[i]
            var data = Array(spectrum[(geometry.edges[i] << lm)..<(geometry.edges[i+1] << lm)])
            var best = score(data,level: transient ? lm : 0), selected = 0
            if transient && width > 1 {
                var finer = data
                Self.haar(&finer,step: 1 << lm)
                let cost = score(finer,level: lm+1)
                if cost < best { best = cost; selected = -1 }
            }
            for level in 0..<(lm+(transient || width == 1 ? 0 : 1)) {
                Self.haar(&data,step: 1 << level)
                let cost = score(data,level: transient ? lm-level-1 : level+1)
                if cost < best { best = cost; selected = level+1 }
            }
            var metric = selected*(transient ? 2 : -2)
            if width == 1 && (metric == 0 || metric == -2*lm) { metric -= 1 }
            metrics.append(metric)
        }
        let lambda = max(80,20480/capacity+2)
        func path(select: Int) -> (cost: Int, bands: [Int]) {
            let base = 8*lm+(transient ? 4 : 0)+2*select
            func penalty(_ band: Int,_ state: Int) -> Int {
                importance[band]*abs(metrics[band]-2*CELTModeTables.tfSelect[base+state])
            }
            var zero = penalty(0,0), one = penalty(0,1)+(transient ? 0 : lambda)
            var fromZero = [0], fromOne = [0]
            for i in 1..<end {
                fromZero.append(zero < one+lambda ? 0 : 1)
                fromOne.append(zero+lambda < one ? 0 : 1)
                (zero,one) = (min(zero,one+lambda)+penalty(i,0),min(zero+lambda,one)+penalty(i,1))
            }
            var states = [Int](repeating: 0,count: end)
            states[end-1] = zero < one ? 0 : 1
            for i in (1..<end).reversed() { states[i-1] = states[i] == 0 ? fromZero[i] : fromOne[i] }
            return (min(zero,one),states)
        }
        let first = path(select: 0)
        if transient {
            let second = path(select: 1)
            if second.cost < first.cost { return (1,second.bands) }
        }
        return (0,first.bands)
    }
}
