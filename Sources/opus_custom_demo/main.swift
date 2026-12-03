import Foundation
import Opus
import OpusNeural

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message+"\n").utf8)); exit(1)
}
#if CustomModes
let args = CommandLine.arguments
guard (7...9).contains(args.count), let rate = Int(args[1]), let channels = Int(args[2]),
      let frame = Int(args[3]), let bytes = Int(args[4]) else {
    fail("Usage: test_opus_custom <rate> <channels> <frame size> <bytes per packet> [<complexity> [packet loss rate]] <input> <output>")
}
guard let mode = try? OpusCustomMode(sampleRate: rate,frameSize: frame) else { fail("failed to create a mode") }
guard (0...1275).contains(bytes) else { fail("bytes per packet must be between 0 and 1275") }
let inputPath = args[args.count-2], outputPath = args[args.count-1]
guard let input = FileHandle(forReadingAtPath: inputPath) else { fail("Could not open input file \(inputPath)") }
guard FileManager.default.createFile(atPath: outputPath,contents: nil), let output = FileHandle(forWritingAtPath: outputPath)
else { fail("Could not open output file \(outputPath)") }
do {
    var enc = try OpusCustomEncoder(mode: mode,channels: channels), dec = try OpusCustomDecoder(mode: mode,channels: channels)
    if args.count >= 8, let value = Int(args[5]) { try enc.setComplexity(value) }
    let loss = args.count == 9 ? Int(args[6]) ?? 0 : 0
    var generator = DemoRandom(seed: 1), skip = mode.lookahead*channels
    while let data = try input.read(upToCount: frame*channels*2), data.count == frame*channels*2 {
        let pcm = stride(from: 0,to: data.count,by: 2).map { Int16(bitPattern: UInt16(data[$0]) | UInt16(data[$0+1]) << 8) }
        let packet = try enc.encode(pcm,bytes: bytes)
        let lost = args.count == 9 && generator.next()%1000 < loss
        let decoded = try dec.decodeInt16(lost ? nil : packet,frameSize: frame)
        let audio = decoded.dropFirst(skip).map(\.littleEndian); skip = 0
        try audio.withUnsafeBytes { try output.write(contentsOf: Data($0)) }
    }
    try input.close(); try output.close()
} catch { fail("\(error)") }
#else
fail("Build opus_custom_demo with --traits CustomModes to use custom CELT modes.")
#endif
