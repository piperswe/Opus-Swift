import Foundation
import Opus

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message+"\n").utf8))
    exit(1)
}

#if DeepPLC
let args = CommandLine.arguments
guard args.count == 4, ["-features","-fargan-synthesis","-addlpc"].contains(args[1]) else {
    fail("""
    usage: lpcnet_demo -features <input.pcm> <features.f32>
           lpcnet_demo -fargan-synthesis <features.f32> <output.pcm>
           lpcnet_demo -addlpc <features_without_lpc.f32> <features_with_lpc.lpc>

      plc_options:
           causal:       normal (causal) PLC
           codec:        normal (causal) PLC without cross-fade (will glitch)
    """)
}
guard let input = FileHandle(forReadingAtPath: args[2]) else { fail("Can't open \(args[2])") }
let descriptor = open(args[3], O_WRONLY | O_CREAT | O_TRUNC, 0o666)
guard descriptor >= 0 else { fail("Can't open \(args[3])") }
let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
do {
    var analysis = try LPCNetAnalysis(), synth = try FarganSynthesizer(), previous = [[Float]]()
    let mode = args[1], bytes = mode == "-features" ? 320 : 144
    while let data = try input.read(upToCount: bytes), data.count == bytes {
        var result = Data()
        func appendFloat(_ f: Float) { withUnsafeBytes(of: f.bitPattern.littleEndian) { result.append(contentsOf: $0) } }
        if mode == "-features" {
            let pcm = stride(from: 0,to: bytes,by: 2).map { Int16(bitPattern: UInt16(data[$0]) | UInt16(data[$0+1]) << 8) }
            for value in try analysis.features(pcm) { appendFloat(value) }
        } else {
            let features = stride(from: 0,to: bytes,by: 4).map { i in
                data[i..<i+4].reversed().reduce(UInt32.zero) { ($0 << 8) | UInt32($1) }
            }.map(Float.init(bitPattern:))
            let frame = Array(features.prefix(20))
            if mode == "-addlpc" {
                for value in try frame+LPCNetAnalysis.linearPrediction(cepstrum: frame) { appendFloat(value) }
            } else if previous.count < 5 {
                previous.append(frame)
                if previous.count == 5 { try synth.prime(pcm: .init(repeating: 0,count: 320),features: previous) }
            } else {
                for value in try synth.synthesize(frame) {
                    let sample = Int16(floor(0.5+min(32767,max(-32767,32768*value))))
                    withUnsafeBytes(of: sample.littleEndian) { result.append(contentsOf: $0) }
                }
            }
        }
        try output.write(contentsOf: result)
    }
    try input.close(); try output.close()
} catch { fail("\(error)") }
#else
fail("Build fargan_demo with --traits DeepPLC to enable speech analysis and synthesis.")
#endif
