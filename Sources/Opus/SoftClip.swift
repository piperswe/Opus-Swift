// Derived from src/opus.c. Copyright Xiph.Org Foundation and contributors. See LICENSE.

/// Persistent per-channel quadratic clipping coefficients for consecutive interleaved PCM buffers.
public struct SoftClipper: Sendable {
    private var memory: [Float]

    public init(channels: Int) throws {
        guard channels >= 1 else { throw OpusError.badArgument }
        memory = Array(repeating: 0, count: channels)
    }

    public mutating func process(_ samples: inout [Float]) throws {
        try samples.withUnsafeMutableBufferPointer { buffer in
            try memory.withUnsafeMutableBufferPointer { try Self.process(buffer, memory: $0) }
        }
    }

    public static func process(_ samples: UnsafeMutableBufferPointer<Float>,
                               memory: UnsafeMutableBufferPointer<Float>) throws {
        let channels = memory.count
        guard channels > 0, samples.count.isMultiple(of: channels) else { throw OpusError.badArgument }
        let length = samples.count / channels
        guard length > 0 else { return }
        for i in samples.indices { samples[i] = max(-2, min(2, samples[i])) }
        for channel in 0..<channels {
            var coefficient = memory[channel]
            func index(_ frame: Int) -> Int { frame * channels + channel }
            func apply(_ i: Int) {
                let x = samples[index(i)]
                samples[index(i)] = x + coefficient * x * x
            }
            for i in 0..<length {
                if samples[index(i)] * coefficient >= 0 { break }
                apply(i)
            }
            var cursor = 0
            let initial = samples[channel]
            while cursor < length {
                var clipped = cursor
                while clipped < length && abs(samples[index(clipped)]) <= 1 { clipped += 1 }
                guard clipped < length else { coefficient = 0; break }
                let signSample = samples[index(clipped)]
                var start = clipped, end = clipped, peak = clipped
                var maximum = abs(signSample)
                while start > 0 && signSample * samples[index(start - 1)] >= 0 { start -= 1 }
                while end < length && signSample * samples[index(end)] >= 0 {
                    let amplitude = abs(samples[index(end)])
                    if amplitude > maximum { maximum = amplitude; peak = end }
                    end += 1
                }
                coefficient = (maximum - 1) / (maximum * maximum)
                coefficient += coefficient * 2.4e-7
                if signSample > 0 { coefficient = -coefficient }
                for i in start..<end { apply(i) }
                if start == 0 && signSample * initial >= 0 && peak >= 2 {
                    var offset = initial - samples[channel]
                    let delta = offset / Float(peak)
                    for i in cursor..<peak {
                        offset -= delta
                        samples[index(i)] = max(-1, min(1, samples[index(i)] + offset))
                    }
                }
                cursor = end
            }
            memory[channel] = coefficient
        }
    }
}

extension SoftClipper {
    var coefficients: [Float] { memory }
    init(coefficients: [Float]) { memory = coefficients }
}
