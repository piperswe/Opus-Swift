// Port of the decoder bit allocation in celt/rate.c. Units are eighths of a bit.
protocol CELTAllocationStream {
    mutating func allocationBit(_ decision: Bool) -> Bool
    mutating func allocationUInt(_ proposed: Int, total: Int) -> Int
}
extension RangeDecoder: CELTAllocationStream {
    mutating func allocationBit(_ decision: Bool) -> Bool { decodeBit(logProbability: 1) }
    mutating func allocationUInt(_ proposed: Int, total: Int) -> Int { Int(decodeUInt(total: UInt32(total))) }
}
extension RangeEncoder: CELTAllocationStream {
    mutating func allocationBit(_ decision: Bool) -> Bool {
        encodeBit(decision,logProbability: 1)
        return decision
    }
    mutating func allocationUInt(_ proposed: Int, total: Int) -> Int {
        encodeUInt(UInt32(proposed),total: UInt32(total))
        return proposed
    }
}

struct CELTAllocation {
    var pulses = [Int](repeating: 0, count: 21)
    var fine = [Int](repeating: 0, count: 21)
    var priority = [Int](repeating: 0, count: 21)
    var coded: Int
    var balance = 0
    var intensity = 0
    var dual = false

    init(bands: Range<Int>, channels: Int, lm: Int, boosts: [Int], caps: [Int],
         trim: Int, budget: Int, decoder: inout some CELTAllocationStream, geometry: CELTGeometry = .standard, encoder: EncoderAllocation? = nil, dualStereo: Bool = false, signalBandwidth: Int = .max) {
        let edges = geometry.edges
        pulses = .init(repeating: 0,count: geometry.bands); fine = pulses; priority = pulses
        let logFraction = [0,8,13,16,19,21,23,24,26,27,28,29,30,31,32,32,33,34,34,35,36,36,37,37,38,38]
        let floor = channels * 8, end = bands.upperBound, start = bands.lowerBound
        coded = end
        var total = max(0, budget)
        let skipReserve = total >= 8 ? 8 : 0
        total -= skipReserve
        var intensityReserve = 0, dualReserve = 0
        if channels == 2 && logFraction[bands.count] <= total {
            intensityReserve = logFraction[bands.count]
            total -= intensityReserve
            dualReserve = total >= 8 ? 8 : 0
            total -= dualReserve
        }
        var thresholds = pulses, tilt = pulses, lower = pulses, delta = pulses
        var skipStart = start
        for j in bands {
            let width = edges[j+1] - edges[j]
            thresholds[j] = max(floor, 3 * width * (1 << lm) / 2)
            tilt[j] = (channels * width * (trim - 5 - lm) * (end - j - 1) * (8 << lm)) >> 6
            if width << lm == 1 { tilt[j] -= floor }
            if boosts[j] > 0 { skipStart = j }
        }
        func base(_ row: Int, _ j: Int) -> Int {
            let initial = row == 11 ? caps[j] :
                ((channels * (edges[j+1] - edges[j]) * geometry.allocation[geometry.bands * row + j]) << lm) >> 2
            return initial > 0 ? max(0, initial + tilt[j]) : 0
        }
        func usable(_ value: Int, _ j: Int, _ active: inout Bool) -> Int {
            active = active || value >= thresholds[j]
            return active ? min(value, caps[j]) : (value >= floor ? floor : 0)
        }
        var lo = 1, hi = 10
        while lo <= hi {
            let mid = (lo + hi) / 2
            var sum = 0, active = false
            for j in bands.reversed() { sum += usable(base(mid, j) + boosts[j], j, &active) }
            if sum > total { hi = mid - 1 } else { lo = mid + 1 }
        }
        for j in bands {
            lower[j] = base(lo-1, j) + (lo > 1 ? boosts[j] : 0)
            delta[j] = max(0, base(lo, j) + boosts[j] - lower[j])
        }
        lo = 0; hi = 64
        for _ in 0..<6 {
            let mid = (lo + hi) / 2
            var sum = 0, active = false
            for j in bands.reversed() { sum += usable(lower[j] + ((mid * delta[j]) >> 6), j, &active) }
            if sum > total { hi = mid } else { lo = mid }
        }
        var sum = 0, active = false
        for j in bands.reversed() {
            pulses[j] = usable(lower[j] + ((lo * delta[j]) >> 6), j, &active)
            sum += pulses[j]
        }
        while true {
            let j = coded - 1
            if j <= skipStart { total += skipReserve; break }
            let left = total - sum, span = edges[coded] - edges[start]
            let width = edges[j + 1] - edges[j]
            var bits = pulses[j] + left / span * width + max(0, left % span - edges[j] + edges[start])
            if bits >= max(thresholds[j], floor + 8) {
                let previous = encoder?.previousCoded ?? 0
                let depth = coded > 17 ? (j < previous ? 7 : 9) : 0
                let keep = coded <= start+2 || (j <= signalBandwidth && bits > ((depth*width) << (lm+3)) >> 4)
                if decoder.allocationBit(keep) { break }
                sum += 8
                bits -= 8
            }
            sum -= pulses[j] + intensityReserve
            if intensityReserve > 0 { intensityReserve = logFraction[j-start] }
            pulses[j] = bits >= floor ? floor : 0
            sum += intensityReserve + pulses[j]
            coded -= 1
        }
        if intensityReserve > 0 { intensity = start + decoder.allocationUInt(min(encoder?.intensity ?? coded,coded)-start,total: coded+1-start) }
        if intensity <= start { total += dualReserve; dualReserve = 0 }
        if dualReserve > 0 { dual = decoder.allocationBit(dualStereo) }

        let span = edges[coded] - edges[start]
        let perCoefficient = (total - sum) / span
        var remainder = (total - sum) % span
        for j in start..<coded {
            let width = edges[j+1] - edges[j]
            let extra = min(remainder, width)
            pulses[j] += perCoefficient * width + extra
            remainder -= extra
        }
        for j in start..<coded {
            let n = (edges[j+1]-edges[j]) << lm
            let available = pulses[j] + balance
            var excess: Int
            if n > 1 {
                excess = max(0, available - caps[j])
                pulses[j] = available - excess
                let den = channels * n + (channels == 2 && n > 2 && !dual && j < intensity ? 1 : 0)
                let nLogN = den * (geometry.logWidths[j] + 8 * lm)
                var offset = nLogN / 2 - den * 21
                if n == 2 { offset += 2 * den }
                if pulses[j] + offset < den * 16 { offset += nLogN / 4 }
                else if pulses[j] + offset < den * 24 { offset += nLogN / 8 }
                fine[j] = min(8, pulses[j] / floor, max(0, pulses[j] + offset + 4 * den) / (8 * den))
                priority[j] = fine[j] * den * 8 >= pulses[j] + offset ? 1 : 0
                pulses[j] -= floor * fine[j]
            } else {
                excess = max(0, available - floor)
                pulses[j] = available - excess
                priority[j] = 1
            }
            if excess > 0 {
                let extra = min(excess / floor, 8 - fine[j])
                fine[j] += extra
                priority[j] = extra * floor >= excess - balance ? 1 : 0
                excess -= extra * floor
            }
            balance = excess
        }
        for j in coded..<end {
            fine[j] = pulses[j] / floor
            pulses[j] = 0
            priority[j] = fine[j] < 1 ? 1 : 0
        }
    }
}
