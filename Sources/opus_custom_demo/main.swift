// Port of celt/opus_custom_demo.c. See LICENSE.
import Foundation
import Opus
import OpusNeural
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

private func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message+"\n").utf8))
    exit(1)
}

#if CustomModes
private func run() throws {
    let args = CommandLine.arguments
    guard (7...9).contains(args.count) else {
        fail("Usage: test_opus_custom <rate> <channels> <frame size>  <bytes per packet> [<complexity> [packet loss rate]] <input> <output>")
    }
    let rate = Int(atoi(args[1])), channels = Int(atoi(args[2])), frame = Int(atoi(args[3]))
    guard let mode = try? OpusCustomMode(sampleRate: rate,frameSize: frame) else { fail("failed to create a mode") }
    let bytes = Int(atoi(args[4]))
    guard (0...1275).contains(bytes) else { fail("bytes per packet must be between 0 and 1275") }
    let inputPath = args[args.count-2], outputPath = args[args.count-1]
    guard let input = fopen(inputPath,"rb") else { fail("Could not open input file \(inputPath)") }
    defer { fclose(input) }
    guard let output = fopen(outputPath,"wb+") else { fail("Could not open output file \(outputPath)") }
    defer { fclose(output) }
    guard var encoder = try? OpusCustomEncoder(mode: mode,channels: channels) else {
        fail("Failed to create the encoder: \(OpusError.badArgument)")
    }
    var decoder = try OpusCustomDecoder(mode: mode,channels: channels)
    if args.count >= 8 { try? encoder.setComplexity(Int(atoi(args[5]))) }
    let loss = args.count == 9 ? Int(atoi(args[6])) : 0
    var generator = DemoRandom(seed: 1), skip = mode.lookahead*channels
    let samples = frame*channels
    var pcm = [Int16](repeating: 0,count: samples)
    while pcm.withUnsafeMutableBytes({ fread($0.baseAddress,2,samples,input) }) == samples {
        let packet = try encoder.encode(pcm,bytes: bytes)
        let lost = args.count == 9 && generator.next()%1000 < loss
        let audio = try decoder.decodeInt16(lost ? nil : packet,frameSize: frame)
        audio.withUnsafeBufferPointer { buffer in
            _ = fwrite(buffer.baseAddress!+skip,2,buffer.count-skip,output)
        }
        skip = 0
    }
}

do { try run() }
catch { fail(String(describing: error)) }
#else
fail("Build opus_custom_demo with --traits CustomModes to use custom CELT modes.")
#endif
