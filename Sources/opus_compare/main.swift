// Port of src/opus_compare.c, copyright 2011–2012 Xiph.Org Foundation and Mozilla.
// Written by Jean-Marc Valin and Timothy B. Terriberry. See LICENSE.
import Foundation

private let bands = [0,2,4,6,8,10,12,14,16,20,24,28,32,40,48,56,68,80,96,120,156,200]

private struct ComparisonError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

private func openPCM(_ path: String) throws -> UnsafeMutablePointer<FILE> {
    guard let file = fopen(path, "rb") else { throw ComparisonError("Error opening '\(path)'.") }
    return file
}

private func pcm(_ file: UnsafeMutablePointer<FILE>, channels: Int) -> [Float] {
    let frameBytes = 2 * channels
    var buffer = [UInt8](repeating: 0, count: 4096)
    var samples = [Float]()
    while true {
        let frames = buffer.withUnsafeMutableBytes {
            fread($0.baseAddress, frameBytes, $0.count / frameBytes, file)
        }
        if frames == 0 { return samples }
        for i in stride(from: 0, to: frames * frameBytes, by: 2) {
            let bits = UInt16(buffer[i]) | UInt16(buffer[i + 1]) << 8
            samples.append(Float(Int16(bitPattern: bits)))
        }
    }
}

/// A windowed direct DFT preserves the accumulation order of the reference metric.
private struct Spectrum {
    let size: Int
    let step: Int
    let scale: Float
    let window: [Float]
    let cosine: [Float]
    let sine: [Float]

    init(downsample: Int) {
        let n = 480 / downsample
        size = n
        step = 120 / downsample
        scale = Float(downsample)
        let tau = 2 * Float(3.14159265)
        window = (0..<n).map { 0.5 - 0.5 * Float(cos(Double(tau / Float(n - 1) * Float($0)))) }
        cosine = (0..<n).map { Float(cos(Double(tau / Float(n) * Float($0)))) }
        sine = (0..<n).map { Float(sin(Double(tau / Float(n) * Float($0)))) }
    }

    func powers(_ input: [Float], frame: Int, channels: Int, bins: Int) -> [Float] {
        var powers = [Float](repeating: 0, count: bins * channels)
        for channel in 0..<channels {
            let samples = (0..<size).map { window[$0] * input[(frame * step + $0) * channels + channel] }
            for bin in 0..<bins {
                var phase = 0
                var real: Float = 0
                var imag: Float = 0
                for sample in samples {
                    real += cosine[phase] * sample
                    imag -= sine[phase] * sample
                    phase += bin
                    if phase >= size { phase -= size }
                }
                real *= scale
                imag *= scale
                powers[bin * channels + channel] = real * real + imag * imag + 100000
            }
        }
        return powers
    }
}

private func compare(reference: [Float], decoded: [Float], channels: Int, rate: Int) throws -> Double {
    let downsample = 48000 / rate
    let bandCount = [8000:13, 12000:15, 16000:17, 24000:19, 48000:21][rate]!
    let bins = bands[bandCount]
    let limit = bins - (rate == 48000 || rate == 12000 ? 0 : 3)
    let length = reference.count / channels
    let decodedLength = decoded.count / channels * downsample
    guard length == decodedLength else {
        throw ComparisonError("Sample counts do not match (\(length)!=\(decodedLength)).")
    }
    guard length >= 480 else { throw ComparisonError("Insufficient sample data (\(length)<480).") }
    let frames = 1 + (length - 480) / 120
    let fullSpectrum = Spectrum(downsample: 1)
    let lowerSpectrum = Spectrum(downsample: downsample)
    var previousBands = [Float](repeating: 0, count: 21 * channels)
    var previousX = [Float](repeating: 0, count: bins * channels)
    var previousY = previousX
    var error = 0.0

    for frame in 0..<frames {
        let x = fullSpectrum.powers(reference, frame: frame, channels: channels, bins: 200)
        let y = lowerSpectrum.powers(decoded, frame: frame, channels: channels, bins: bins)
        var energy = [Float](repeating: 0, count: 21 * channels)
        for b in 0..<21 {
            for c in 0..<channels {
                let index = b * channels + c
                for k in bands[b]..<bands[b + 1] { energy[index] += x[k * channels + c] }
                energy[index] /= Float(bands[b + 1] - bands[b])
                if b > 0 { energy[index] += 0.1 * energy[index - channels] }
            }
        }
        for i in (0..<20 * channels).reversed() { energy[i] += 0.03 * energy[i + channels] }
        for i in energy.indices { energy[i] += 0.5 * previousBands[i] }
        if channels == 2 {
            for i in stride(from: 0, to: energy.count, by: 2) {
                let left = energy[i]
                energy[i] += 0.01 * energy[i + 1]
                energy[i + 1] += 0.01 * left
            }
        }
        previousBands = energy
        var frameError = 0.0
        for b in 0..<bandCount {
            var bandError = 0.0
            for k in bands[b]..<min(bands[b + 1], limit) {
                for c in 0..<channels {
                    let index = k * channels + c
                    let mask = 0.1 * energy[b * channels + c]
                    let a = x[index] + mask
                    let d = y[index] + mask
                    let ratio = Double((d + previousY[index]) / (a + previousX[index]))
                    var divergence = Float(ratio - log(ratio) - 1)
                    if (79...81).contains(k) { divergence *= 0.1 }
                    if k == 80 { divergence *= 0.1 }
                    bandError += Double(divergence)
                    previousX[index] = a
                    previousY[index] = d
                }
            }
            bandError /= Double((bands[b + 1] - bands[b]) * channels)
            frameError += bandError * bandError
        }
        frameError /= 21
        frameError *= frameError
        error += frameError * frameError
    }
    return pow(error / Double(frames), 1.0 / 16)
}

private func run() throws -> Bool {
    var arguments = CommandLine.arguments.dropFirst()
    let usage = ComparisonError("Usage: \(CommandLine.arguments[0]) [-s] [-r rate2] <file1.sw> <file2.sw>")
    guard (2...5).contains(arguments.count) else { throw usage }
    var channels = 1
    var rate = 48000
    if arguments.first == "-s" { channels = 2; arguments = arguments.dropFirst() }
    if arguments.first == "-r" {
        arguments = arguments.dropFirst()
        guard let arg = arguments.first else { throw usage }
        rate = Int(atoi(arg))
        guard [8000,12000,16000,24000,48000].contains(rate) else {
            throw ComparisonError("Sampling rate must be 8000, 12000, 16000, 24000, or 48000")
        }
        arguments = arguments.dropFirst()
    }
    guard let first = arguments.first, let second = arguments.dropFirst().first else { throw usage }
    let input = try openPCM(first)
    defer { fclose(input) }
    let output = try openPCM(second)
    defer { fclose(output) }
    var reference = pcm(input, channels: 2)
    if channels == 1 {
        reference = stride(from: 0, to: reference.count, by: 2).map { 0.5 * (reference[$0] + reference[$0 + 1]) }
    }
    let error = try compare(reference: reference, decoded: pcm(output, channels: channels),
                            channels: channels, rate: rate)
    let quality = Float(100 * (1 - 0.5 * log(1 + error) / log(1.13)))
    let message = quality < 0
        ? String(format: "Test vector FAILS\nInternal weighted error is %f\n", error)
        : String(format: "Test vector PASSES\nOpus quality metric: %.1f %% (internal weighted error is %f)\n", quality, error)
    FileHandle.standardError.write(Data(message.utf8))
    return quality >= 0
}

do { exit(try run() ? 0 : 1) }
catch { FileHandle.standardError.write(Data("\(error)\n".utf8)); exit(1) }
