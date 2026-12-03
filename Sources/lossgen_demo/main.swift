// dnn/lossgen.c and lossgen_demo.c. The release uses the platform C random
// sequence so that running the two executables on the same host is comparable.
import Foundation
import OpusNeural
import OpusLossGen
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

let args = CommandLine.arguments
guard args.count == 3 else {
    FileHandle.standardError.write(Data("usage: \(args[0]) <percent_loss> <nb packets>\n".utf8))
    exit(1)
}
let count = atol(args[2]), probability = Float(atof(args[1]))*0.01
do {
    var generator = try LossGenerator()
    if count > 0 {
        var random = DemoRandom(seed: 1)
        for _ in 0..<count { print(generator.sample(probability: probability, random: &random)) }
    }
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
