import Foundation
import Opus
import OpusNeural

func abortDemo(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message+"\n").utf8))
    exit(1)
}

#if DeepPLC
struct Biquad {
    var first: Float = 0, second: Float = 0
    mutating func process(_ input: [Float], a: [Float], b: [Float]) -> [Float] {
        input.map { x in
            let y = x+first
            first = Float(Double(second)+(Double(b[0])*Double(x)-Double(a[0])*Double(y)))
            second = Float(Double(b[1])*Double(x)-Double(a[1])*Double(y))
            return y
        }
    }
}

func openOutput(_ path: String, kind: String) -> FileHandle {
    let descriptor = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o666)
    guard descriptor >= 0 else {
        abortDemo("Error opening output \(kind) file: \(path)")
    }
    return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
}

func readFrame(_ input: FileHandle) throws -> [Float]? {
    guard let data = try input.read(upToCount: 320), data.count == 320 else { return nil }
    return stride(from: 0,to: 320,by: 2).map {
        Float(Int16(bitPattern: UInt16(data[$0]) | UInt16(data[$0+1]) << 8))
    }
}

func run() throws {
    let args = CommandLine.arguments, mode = args.count > 1 ? args[1] : ""
    let training = ["-train","-btrain","-ptrain"].contains(mode)
    let pitch = mode == "-ptest" || mode == "-ptrain", burg = mode == "-btest" || mode == "-btrain"
    guard (training && args.count == 5) || (["-test","-btest","-ptest"].contains(mode) && args.count == 4) else {
        abortDemo("usage: \(args[0]) -train <speech> <features out> <pcm out>\n  or   \(args[0]) -test <speech> <features out>")
    }
    let offset = mode == "-ptrain" ? 1 : 0
    guard let input = FileHandle(forReadingAtPath: args[2+offset]) else {
        abortDemo("Error opening input .s16 16kHz speech input file: \(args[2+offset])")
    }
    let features = openOutput(args[3+offset],kind: "feature")
    let audio = training && !pitch ? openOutput(args[4],kind: "PCM") : nil
    var noise: FileHandle?, noiseSize = 0
    if offset == 1 {
        guard let n = FileHandle(forReadingAtPath: args[2]) else { abortDemo("Error opening noise file: \(args[2])") }
        noise = n; noiseSize = Int(try n.seekToEnd()); try n.seek(toOffset: 0)
    }
    let process = ProcessInfo.processInfo
    let seed = process.environment["OPUS_TRAINING_SEED"].flatMap(UInt32.init) ?? UInt32(process.processIdentifier)
    var generator = DemoRandom(seed: seed)
    var analysis = try LPCNetAnalysis(), highpass = Biquad(), response = Biquad()
    var a: [Float] = [0,0], b: [Float] = [0,0], noiseGain: Float = 0, gain: Float = 1, lastGain: Float = 1
    var emphasis: Float = 0, delay = [Int16](repeating: 0,count: 80)
    var count = 0, sinceGain = 0, repeated = false
    while true {
        var read = try readFrame(input)
        if read == nil {
            if !training { break }
            try input.seek(toOffset: 0)
            read = try readFrame(input)
            guard read != nil else { abortDemo("error reading") }
            repeated = true
        }
        if count >= 5_000_000 && repeated { break }
        var x = read!
        sinceGain += 1
        if training && sinceGain > 2821 {
            gain = Float(pow(10,Double(-30+generator.next()%40)/20))
            if generator.next() & 1 != 0 { gain = -gain }
            if generator.next()%20 == 0 { gain = Float(Double(gain)*0.01) }
            if !pitch && generator.next()%100 == 0 { gain = 0 }
            sinceGain = 0
            let coeffs = (0..<4).map { _ in Float(0.75*Double(Float(Double(generator.next())/Double(Int32.max)-0.5))) }
            a = Array(coeffs.prefix(2)); b = Array(coeffs.suffix(2))
            if let noise {
                let draw = Float(generator.next())/Float(Int32.max)
                let pos = max(0,min(Int(draw*Float(noiseSize))/4*4,noiseSize-500000))
                noiseGain = Float(pow(10,Double(-15+generator.next()%40)/20))
                if generator.next()%10 == 0 { noiseGain = 0 }
                try noise.seek(toOffset: UInt64(pos))
            }
        }
        if let noise, let frame = try readFrame(noise) { for i in x.indices { x[i] += frame[i]*noiseGain } }
        x = highpass.process(x,a: [-1.99599,0.99600],b: [-2,1])
        x = response.process(x,a: a,b: b)
        for i in x.indices {
            let f = Float(i)/160
            x[i] *= f*gain+(1-f)*lastGain
        }
        let burgFeatures = burg ? LPCNetAnalysis.burgCepstrum(x) : []
        let extracted = try analysis.analyze(x)
        if pitch {
            let bytes = analysis.pitchFeatures.map { UInt8(truncatingIfNeeded: Int(floor(0.5+127*$0))) }
            try features.write(contentsOf: Data(bytes))
        } else {
            let values = (burgFeatures+extracted).map { $0.bitPattern.littleEndian }
            try values.withUnsafeBytes { try features.write(contentsOf: Data($0)) }
        }
        if let audio {
            let preemphasized = x.map { value -> Int16 in
                let sample = value+emphasis
                emphasis = -0.85*value
                return Int16(min(32767,max(-32767,floor(0.5+Double(sample))))).littleEndian
            }
            let frame = delay+preemphasized.prefix(80)
            try frame.withUnsafeBytes { try audio.write(contentsOf: Data($0)) }
            delay = Array(preemphasized.suffix(80))
        }
        count += 1; lastGain = gain
    }
    try input.close(); try features.close(); try audio?.close(); try noise?.close()
}
do { try run() } catch { abortDemo("\(error)") }
#else
abortDemo("Build dump_data with --traits DeepPLC to enable speech feature extraction.")
#endif
