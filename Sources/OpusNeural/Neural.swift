// Scalar neural inference derived from libopus dnn/nnet.c, vec.h,
// nnet_arch.h and parse_lpcnet_weights.c. Copyright Amazon and Mozilla. See LICENSE.
import Foundation

package enum ModelError: Error { case invalidRecord, invalidLayer(String) }

package struct NeuralWeights: Sendable {
    private struct Record: Sendable { let type: Int, bytes: [UInt8] }
    private var records: [String: Record] = [:]

    package init(_ data: Data) throws {
        var offset = 0
        func word(_ i: Int) -> Int {
            Int(UInt32(data[i]) | UInt32(data[i+1]) << 8 | UInt32(data[i+2]) << 16 | UInt32(data[i+3]) << 24)
        }
        while offset < data.count {
            guard data.count-offset >= 64, data[offset..<offset+4].elementsEqual("DNNw".utf8),
                  word(offset+4) == 0, data[offset+63] == 0 else { throw ModelError.invalidRecord }
            let type = word(offset+8), size = word(offset+12), padded = word(offset+16)
            let name = String(decoding: data[offset+20..<offset+64].prefix { $0 != 0 },as: UTF8.self)
            offset += 64
            guard !name.isEmpty, size > 0, size <= padded, padded <= data.count-offset, records[name] == nil
            else { throw ModelError.invalidRecord }
            records[name] = Record(type: type, bytes: Array(data[offset..<offset+size]))
            offset += padded
        }
    }

    private func words(_ name: String, type: Int) throws -> [UInt32]? {
        guard let record = records[name] else { return nil }
        let b = record.bytes
        guard record.type == type, b.count.isMultiple(of: 4) else { throw ModelError.invalidLayer(name) }
        return stride(from: 0,to: b.count,by: 4).map {
            let lower = UInt32(b[$0]) | UInt32(b[$0+1]) << 8
            let upper = UInt32(b[$0+2]) | UInt32(b[$0+3]) << 8
            return lower | upper << 16
        }
    }

    package func floatArray(_ name: String, count: Int) throws -> [Float] {
        guard let values = try words(name,type: 0), values.count == count else { throw ModelError.invalidLayer(name) }
        return values.map(Float.init(bitPattern:))
    }

    package func layer(_ name: String, inputs: Int, outputs: Int) throws -> NeuralLayer {
        let bias = try words(name+"_bias",type: 0)?.map(Float.init(bitPattern:)) ?? [Float](repeating: 0,count: outputs)
        let floats = try words(name+"_weights_float",type: 0)?.map(Float.init(bitPattern:))
        let ints = records[name+"_weights_int8"]?.bytes.map(Int8.init(bitPattern:))
        let scales = try words(name+"_scale",type: 0)?.map(Float.init(bitPattern:))
        let diagonal = try words(name+"_weights_diag",type: 0)?.map(Float.init(bitPattern:))
        let indices = try words(name+"_weights_idx",type: 1)?.map(Int.init)
        guard bias.count == outputs, floats != nil || ints != nil, diagonal == nil || diagonal?.count == 3*inputs,
              ints == nil || scales?.count == outputs else { throw ModelError.invalidLayer(name) }
        var blocks = [[Int]]()
        var count = inputs*outputs
        if let indices {
            guard outputs.isMultiple(of: 8) else { throw ModelError.invalidLayer(name) }
            var index = 0
            count = 0
            for _ in 0..<outputs/8 {
                guard index < indices.count else { throw ModelError.invalidLayer(name) }
                let length = indices[index]
                index += 1
                guard length <= indices.count-index else { throw ModelError.invalidLayer(name) }
                let positions = Array(indices[index..<index+length])
                guard positions.allSatisfy({ $0.isMultiple(of: 4) && $0 <= inputs-4 }) else { throw ModelError.invalidLayer(name) }
                blocks.append(positions)
                count += 32*length
                index += length
            }
            guard index == indices.count else { throw ModelError.invalidLayer(name) }
        } else if ints != nil {
            guard inputs.isMultiple(of: 4), outputs.isMultiple(of: 8) else { throw ModelError.invalidLayer(name) }
            blocks = Array(repeating: Array(stride(from: 0,to: inputs,by: 4)),count: outputs/8)
        }
        guard (floats?.count ?? ints?.count) == count else { throw ModelError.invalidLayer(name) }
        return NeuralLayer(inputs: inputs, outputs: outputs, bias: bias, floats: floats, ints: ints,
                           scales: scales, diagonal: diagonal, blocks: blocks)
    }
}

package struct NeuralLayer: Sendable {
    package let inputs: Int, outputs: Int
    fileprivate let bias: [Float], floats: [Float]?, ints: [Int8]?, scales: [Float]?, diagonal: [Float]?
    fileprivate let blocks: [[Int]]

    package func callAsFunction(_ input: [Float]) -> [Float] {
        precondition(input.count == inputs)
        var output = [Float](repeating: 0,count: outputs)
        if blocks.isEmpty, let floats {
            for col in input.indices {
                for row in output.indices { output[row] += floats[col*outputs+row]*input[col] }
            }
        } else {
            let x = ints == nil ? input : input.map { Float(Int8(truncatingIfNeeded: Int(floor(0.5 + 127*$0)))) }
            var offset = 0
            for (group, positions) in blocks.enumerated() {
                for col in positions {
                    for r in 0..<8 {
                        var sum: Float = 0
                        for k in 0..<4 {
                            let w = floats?[offset] ?? Float(ints![offset])
                            sum += w*x[col+k]
                            offset += 1
                        }
                        output[group*8+r] += sum
                    }
                }
            }
            if let scales, ints != nil {
                for row in output.indices { output[row] *= scales[row] }
            }
        }
        for i in output.indices { output[i] += bias[i] }
        if let diagonal {
            for i in output.indices { output[i] += diagonal[i]*input[i % inputs] }
        }
        return output
    }

    package func gated(_ values: [Float]) -> [Float] {
        zip(values,self(values)).map { $0*Self.sigmoid($1) }
    }

    package func convolve(_ input: [Float], memory: inout [Float]) -> [Float] {
        let full = memory+input
        let result = self(full).map(Self.tanh)
        memory = Array(full.dropFirst(input.count))
        return result
    }

    package static func tanh(_ x: Float) -> Float {
        let square = x*x
        let num = (0.60863042*square + 96.39235687)*square + 952.52801514
        let den = (11.88600922*square + 413.36801147)*square + 952.72399902
        return min(1,max(-1,num*x/den))
    }

    package static func sigmoid(_ x: Float) -> Float { 0.5+0.5*tanh(0.5*x) }
}

package struct NeuralGRU: Sendable {
    private let inputLayer: NeuralLayer, recurrence: NeuralLayer
    package init(weights: NeuralWeights, name: String, inputs: Int, size: Int) throws {
        inputLayer = try weights.layer(name+"_input",inputs: inputs,outputs: 3*size)
        recurrence = try weights.layer(name+"_recurrent",inputs: size,outputs: 3*size)
    }

    package func update(_ state: inout [Float], input: [Float]) {
        let a = inputLayer(input), b = recurrence(state), n = state.count
        for i in state.indices {
            let z = NeuralLayer.sigmoid(a[i]+b[i])
            let r = NeuralLayer.sigmoid(a[n+i]+b[n+i])
            let h = NeuralLayer.tanh(a[2*n+i]+b[2*n+i]*r)
            state[i] = z*state[i]+(1-z)*h
        }
    }
}
