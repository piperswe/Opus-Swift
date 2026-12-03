// Scalar encoder and decoder resamplers from silk/resampler*.c.
// Copyright 2006-2011 Skype Limited. See LICENSE.
struct SILKResampler {
    private static let third = [16102,-15162,-13,0,20,26,5,-31,-43,-4,65,90,7,-157,-248,-44,593,1583,2612,3271]
    private static let quarter = [22500,-15099,3,-14,-20,-15,2,25,37,25,-16,-71,-107,-79,50,292,623,982,1288,1464]
    private static let sixth = [27540,-15257,17,12,8,1,-10,-22,-30,-32,-22,3,44,100,168,243,317,381,429,455]
    var inputDelay: [Int] = []
    var iir = [Int](repeating: 0, count: 6)
    var fir: [Int] = []

    mutating func process(_ samples: [Int], from input: Int, to output: Int, encoding: Bool = false) -> [Int] {
        let rates = [8,12,16,24,48]
        let delay: Int
        if encoding {
            delay = [[6,0,3],[0,7,3],[0,1,10],[0,2,6],[18,10,12]][rates.firstIndex(of: input)!][(output-8)/4]
        } else {
            delay = [[4,0,2,0,0],[0,9,4,7,4],[0,3,12,7,7]][(input-8)/4][rates.firstIndex(of: output)!]
        }
        if inputDelay.count != delay { inputDelay = .init(repeating: 0, count: delay) }
        let buffered = inputDelay + samples
        inputDelay = Array(buffered.suffix(delay))
        if input == output { return Array(buffered.prefix(samples.count)) }
        var result = [Int]()
        var start = 0
        while start < samples.count {
            let stop = min(samples.count, start + (start == 0 ? input : 10*input))
            let block = buffered[start..<stop]
            if output > input {
                var doubled = [Int]()
                for sample in block {
                    for path in 0..<2 {
                        var value = sample << 10
                        for stage in 0..<3 {
                            let j = 3*path+stage
                            let coefficient = [1746,14986,39083,6854,25769,55542][j]
                            let change = Int((Int64(value-iir[j])*Int64(coefficient)) >> 16)
                            let next = iir[j]+change
                            iir[j] = value+change
                            value = next
                        }
                        doubled.append(Int(Int16(clamping: (value+512) >> 10)))
                    }
                }
                if output == input*2 { result += doubled }
                else {
                    if fir.isEmpty { fir = .init(repeating: 0,count: 8) }
                    let buffer = fir+doubled, table = SILKTables.resampler_frac_FIR_12
                    let step = ((input << 17)+output-1)/output
                    for phase in stride(from: 0,to: doubled.count << 16,by: step) {
                        let idx = phase >> 16, t = ((phase & 65535)*12) >> 16
                        var sum = Int64(0)
                        for j in 0..<4 {
                            sum += Int64(buffer[idx+j])*Int64(table[4*t+j])
                            sum += Int64(buffer[idx+7-j])*Int64(table[4*(11-t)+j])
                        }
                        result.append(Int(Int16(clamping: (sum+16384) >> 15)))
                    }
                    fir = Array(buffer.suffix(8))
                }
            } else {
                let half: Int, table: [Int]
                if output*4 == input*3 { half = 9; table = SILKTables.Resampler_3_4_COEFS }
                else if output*3 == input*2 { half = 9; table = SILKTables.Resampler_2_3_COEFS }
                else if output*2 == input { half = 12; table = SILKTables.Resampler_1_2_COEFS }
                else if output*3 == input { half = 18; table = Self.third }
                else if output*4 == input { half = 18; table = Self.quarter }
                else { half = 18; table = Self.sixth }
                let phases = (table.count-2)/half
                if fir.isEmpty { fir = .init(repeating: 0,count: half*2) }
                var buffer = fir
                for sample in block {
                    let filtered = iir[0]+sample*256
                    buffer.append(filtered)
                    iir[0] = iir[1]+Int((Int64(filtered)*4*Int64(table[0])) >> 16)
                    iir[1] = Int((Int64(filtered)*4*Int64(table[1])) >> 16)
                }
                let step = ((input << 16)+output-1)/output
                for phase in stride(from: 0,to: block.count << 16,by: step) {
                    let idx = phase >> 16, t = ((phase & 65535)*phases) >> 16
                    var sum = Int64(0)
                    for j in 0..<half {
                        let left = Int64(buffer[idx+j]), right = Int64(buffer[idx+half*2-1-j])
                        let a = Int64(table[2+t*half+j]), b = Int64(table[2+(phases-1-t)*half+j])
                        sum += phases == 1 ? ((left+right)*a) >> 16 : ((left*a) >> 16) + ((right*b) >> 16)
                    }
                    result.append(Int(Int16(clamping: (sum+32) >> 6)))
                }
                fir = Array(buffer.suffix(half*2))
            }
            start = stop
        }
        return result
    }
}

extension SILKResampler {
    static let encoderStorageWords = 2+18+6+36

    func encoderState() -> [UInt32] {
        var data = [UInt32(inputDelay.count),UInt32(fir.count)]
        for (buffer,capacity) in [(inputDelay,18),(iir,6),(fir,36)] {
            data += buffer.map { UInt32(truncatingIfNeeded: $0) }
            data += repeatElement(0,count: capacity-buffer.count)
        }
        return data
    }

    mutating func restoreEncoderState(_ words: UnsafePointer<UInt32>) {
        func read(_ index: Int, _ length: Int) -> [Int] {
            UnsafeBufferPointer(start: words+index,count: length).map { Int(Int32(bitPattern: $0)) }
        }
        inputDelay = read(2,Int(words[0]))
        iir = read(20,6)
        fir = read(26,Int(words[1]))
    }
}
