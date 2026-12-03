// Column-major Q15 matrices from src/mapping_matrix.c (Google Inc., 2017).
enum ProjectionMatrix {
    static func multiply(_ pcm: [Float], coefficients: [Int16], stride: Int,
                         inputs: Int, outputs: Int) -> [Float] {
        let frames = pcm.count / inputs
        var result = [Float](repeating: 0, count: frames * outputs)
        for frame in 0..<frames {
            for row in 0..<outputs {
                var sum: Float = 0
                for column in 0..<inputs {
                    sum += Float(coefficients[column * stride + row]) * pcm[frame * inputs + column]
                }
                result[frame * outputs + row] = sum / 32768
            }
        }
        return result
    }

    static func multiply(_ pcm: [Int16], coefficients: [Int16], stride: Int,
                         inputs: Int, outputs: Int) -> [Int16] {
        let frames = pcm.count / inputs
        var result = [Int16](repeating: 0, count: frames * outputs)
        for frame in 0..<frames {
            for column in 0..<inputs {
                let sample = Int32(pcm[frame * inputs + column])
                for row in 0..<outputs {
                    let product = Int32(coefficients[column * stride + row]) * sample
                    result[frame * outputs + row] &+= Int16(truncatingIfNeeded: (product + 16384) >> 15)
                }
            }
        }
        return result
    }
}
