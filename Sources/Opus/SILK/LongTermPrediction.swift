// Five-tap prediction from silk/float/find_LTP_FLP.c, quant_LTP_gains.c and VQ_WMat_EC.c.
// Copyright 2006-2011 Skype Limited. See LICENSE.
enum SILKLongTermPrediction {
    struct Result {
        var periodicity = 0
        var indices = [Int]()
        var coefficients = [[Float]]()
        var gainDB: Float = 0
        var sumLogGain = 0
    }

    private static let books = [SILKTables.LTP_gain_vq_0,SILKTables.LTP_gain_vq_1,SILKTables.LTP_gain_vq_2]
    private static let costs = [
        [15,131,138,138,155,155,173,173],
        [69,93,115,118,131,138,141,138,150,150,155,150,155,160,166,160],
        [131,128,134,141,141,141,145,145,145,150,155,155,155,155,160,160,
         160,160,166,166,173,173,182,192,182,192,192,192,205,192,205,224],
    ]
    private static let gains = [
        [46,2,90,87,93,91,82,98],
        [109,120,118,12,113,115,117,119,99,59,87,111,63,111,112,80],
        [126,124,125,124,129,121,126,23,132,127,127,127,126,127,122,133,
         130,134,101,118,119,145,126,86,124,120,123,119,170,173,107,109],
    ]

    private struct Statistics {
        var matrix: [Int]
        var vector: [Int]
    }

    private static func statistics(_ signal: [Float], start: Int, length: Int, lag: Int) -> Statistics {
        let first = start-lag+2
        var matrix = [Float](repeating: 0,count: 25), vector = [Float](repeating: 0,count: 5)
        for d in 0..<5 {
            vector[d] = Float(SILKLinearPrediction.innerProduct(signal,first-d,start,length))
            var product = SILKLinearPrediction.innerProduct(signal,first,first-d,length)
            for j in 0..<5-d {
                if j > 0 {
                    let a = first-j, b = a+length
                    product += Double(signal[a]*signal[a-d]-signal[b]*signal[b-d])
                }
                matrix[5*j+j+d] = Float(product)
                matrix[5*(j+d)+j] = Float(product)
            }
        }
        let energy = Float(SILKLinearPrediction.innerProduct(signal,start,start,length+5))
        let scale = 1/max(energy,0.015*(matrix[0]+matrix[24])+1)
        func quantize(_ x: Float) -> Int { Int((x*scale*131072).rounded(.toNearestOrEven)) }
        return Statistics(matrix: matrix.map(quantize), vector: vector.map(quantize))
    }

    #if FixedPoint
    // silk_corrMatrix_FIX starts its diagonal with pairwise scaled energy. Each
    // successive column removes the outgoing sample and adds the incoming one.
    private static func fixedStatistics(_ signal: [Int], start: Int, length: Int, lag: Int) -> Statistics {
        let first = start-lag+2
        let target = SILKConcealment.power(Array(signal[start..<start+length+5]))
        let basis = SILKConcealment.power(Array(signal[first-4..<first+length]))
        let commonShift = max(target.shift, basis.shift)
        let targetEnergy = target.value >> (commonShift-target.shift)
        let basisEnergy = basis.value >> (commonShift-basis.shift)
        let scale = max(targetEnergy, 1+((basisEnergy*1966) >> 16))
        func product(_ a: Int, _ b: Int, _ shift: Int) -> Int {
            (signal[a]*signal[b]) >> shift
        }
        var diagonal = basis.value
        for i in first-4..<first { diagonal -= product(i, i, basis.shift) }
        var matrix = [Int](repeating: 0, count: 25), vector = [Int](repeating: 0, count: 5)
        for d in 0..<5 {
            var sum = 0
            for i in 0..<length { sum += product(first-d+i, start+i, commonShift) }
            vector[d] = (sum << 17)/scale
            if d == 0 {
                sum = diagonal
            } else {
                sum = 0
                for i in 0..<length { sum += product(first+i, first+i-d, basis.shift) }
            }
            for j in 0..<5-d {
                if j > 0 {
                    let a = first-j, b = a+length
                    sum += product(a, a-d, basis.shift)-product(b, b-d, basis.shift)
                }
                let scaled = ((sum >> (commonShift-basis.shift)) << 17)/scale
                matrix[5*j+j+d] = scaled
                matrix[5*(j+d)+j] = scaled
            }
        }
        return Statistics(matrix: matrix, vector: vector)
    }

    static func scaleIndex(gainQ7: Int, loss: Int, snrQ7: Int) -> Int {
        let strength = gainQ7*loss
        return (strength > SILKLinearPrediction.linearGain(3796-snrQ7) ? 1 : 0)
             + (strength > SILKLinearPrediction.linearGain(4796-snrQ7) ? 1 : 0)
    }

    static func analyzeFixed(_ residual: [Int], rate: Int, lags: [Int], previousLogGain: Int) -> Result {
        let length = 5*rate
        let stats = lags.enumerated().map { fixedStatistics(residual, start: 20*rate+$0.offset*length, length: length, lag: $0.element) }
        return quantize(stats, length: length, previousLogGain: previousLogGain)
    }
    #endif

    private static func saturatingCost(_ a: Int, _ b: Int) -> Int {
        let sum = Int32(truncatingIfNeeded: a+b)
        return sum < 0 ? Int(Int32.max) : Int(sum)
    }

    private static func choose(_ stats: Statistics, book: Int, length: Int, maxGain: Int) -> (index: Int, energy: Int, cost: Int) {
        var best = (index: 0, energy: Int(Int32.max), cost: Int(Int32.max))
        for index in costs[book].indices {
            let coefficients = books[book][index*5..<index*5+5]
            var energy = 32801
            for j in 0..<5 {
                var product = -(stats.vector[j] << 7)
                for i in j+1..<5 { product += stats.matrix[j*5+i]*coefficients[index*5+i] }
                let c = coefficients[index*5+j]
                let weighted = Int(Int32(truncatingIfNeeded: 2*product+stats.matrix[j*5+j]*c))
                energy += (weighted*c) >> 16
            }
            if energy >= 0 {
                let penalized = energy+(max(0,gains[book][index]-maxGain) << 11)
                let cost = length*(SILKVoiceActivity.logQ7(penalized)-1920)+4*costs[book][index]
                if cost <= best.cost { best = (index,penalized,cost) }
            }
        }
        return best
    }

    static func analyze(_ residual: [Float], rate: Int, lags: [Int], previousLogGain: Int) -> Result {
        let length = 5*rate
        let stats = lags.enumerated().map { statistics(residual, start: 20*rate+$0.offset*length, length: length, lag: $0.element) }
        return quantize(stats, length: length, previousLogGain: previousLogGain)
    }

    private static func quantize(_ stats: [Statistics], length: Int, previousLogGain: Int) -> Result {
        var result = Result(), bestCost = Int(Int32.max), totalEnergy = 0
        for book in books.indices {
            var sum = previousLogGain, cost = 0, indices = [Int]()
            totalEnergy = 0
            for frame in stats {
                let best = choose(frame,book: book,length: length,maxGain: SILKLinearPrediction.linearGain(6229-sum)-51)
                indices.append(best.index)
                totalEnergy = saturatingCost(totalEnergy,best.energy)
                cost = saturatingCost(cost,best.cost)
                sum = max(0,sum+SILKVoiceActivity.logQ7(51+gains[book][best.index])-896)
            }
            if cost <= bestCost {
                bestCost = cost
                result.periodicity = book
                result.indices = indices
                result.sumLogGain = sum
            }
        }
        // The release derives the reported prediction gain from the final codebook's energy.
        result.gainDB = Float(-3*(SILKVoiceActivity.logQ7(totalEnergy/stats.count)-1920))/128
        result.coefficients = result.indices.map { i in books[result.periodicity][5*i..<5*i+5].map { Float($0)/128 } }
        return result
    }

    static func filtered(_ signal: [Float], rate: Int, order: Int, lags: [Int], gains: [Float], coefficients: [[Float]]) -> [Float] {
        let length = 5*rate
        var result = [Float]()
        result.reserveCapacity((order+length)*lags.count)
        for k in lags.indices {
            let start = 20*rate+k*length-order, scale = 1/gains[k]
            for i in start..<start+order+length {
                var sample = signal[i]
                for j in 0..<5 { sample -= coefficients[k][j]*signal[i-lags[k]+2-j] }
                result.append(sample*scale)
            }
        }
        return result
    }
}
