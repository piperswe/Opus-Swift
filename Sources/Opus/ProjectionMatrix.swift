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

    #if FixedPoint
    // The input matrix discards eight product bits before summing. Its final
    // conversion to opus_int16 wraps when the mixed signal exceeds full scale.
    static func mixEncoderInput(_ pcm: [Int16], coefficients: [Int16], stride: Int, channels: Int) -> [Float] {
        var result = [Float](repeating: 0,count: pcm.count)
        for start in Swift.stride(from: 0,to: pcm.count,by: channels) {
            for row in 0..<channels {
                var sum = 0
                for column in 0..<channels {
                    sum += (Int(coefficients[column*stride+row])*Int(pcm[start+column])) >> 8
                }
                result[start+row] = Float(Int16(truncatingIfNeeded: (sum+64) >> 7))/32768
            }
        }
        return result
    }
    #endif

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
