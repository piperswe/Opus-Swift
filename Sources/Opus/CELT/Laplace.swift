// Port of celt/laplace.c, Xiph.Org Foundation and Mozilla. See LICENSE.
private func firstFrequency(_ zero: Int, _ decay: Int) -> Int {
    ((32768 - 32 - zero) * (16384 - decay)) >> 15
}

extension RangeEncoder {
    mutating func encodeLaplace(_ value: inout Int, zeroFrequency: Int, decay: Int) {
        var low = 0
        var frequency = zeroFrequency
        if value != 0 {
            let negative = value < 0
            let magnitude = abs(value)
            low = frequency
            frequency = firstFrequency(frequency, decay)
            var i = 1
            while frequency > 0 && i < magnitude {
                frequency *= 2
                low += frequency + 2
                frequency = (frequency * decay) >> 15
                i += 1
            }
            if frequency == 0 {
                let maxSteps = (32768 - low + (negative ? 1 : 0)) / 2
                let steps = min(magnitude - i, maxSteps - 1)
                low += 2 * steps + (negative ? 0 : 1)
                frequency = 1
                value = (negative ? -1 : 1) * (i + steps)
            } else {
                frequency += 1
                if !negative { low += frequency }
            }
        }
        encode(UInt32(low), UInt32(low + frequency), total: 32768)
    }
}

extension RangeDecoder {
    mutating func decodeLaplace(zeroFrequency: Int, decay: Int) -> Int {
        let symbol = Int(decode(total: 32768))
        var low = 0
        var frequency = zeroFrequency
        var value = 0
        if symbol >= frequency {
            value = 1
            low = frequency
            frequency = firstFrequency(frequency, decay) + 1
            while frequency > 1 && symbol >= low + 2 * frequency {
                low += 2 * frequency
                frequency = (((2 * frequency - 2) * decay) >> 15) + 1
                value += 1
            }
            if frequency == 1 {
                let steps = (symbol - low) / 2
                value += steps
                low += 2 * steps
            }
            if symbol < low + frequency { value = -value }
            else { low += frequency }
        }
        update(UInt32(low), UInt32(min(low + frequency, 32768)), total: 32768)
        return value
    }
}
