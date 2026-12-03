// Model order and file layout follow dnn/write_lpcnet_weights.c.
import Foundation
import OpusDeepPLCWeights
import OpusDREDWeights
#if OSCE
import OpusOSCEWeights
#endif

do {
    var blob = try DeepPLCWeights.load()
    blob.append(try DREDWeights.load())
    #if OSCE
    blob.append(try OSCEWeights.load())
    #endif
    try blob.write(to: URL(fileURLWithPath: "weights_blob.bin"))
} catch {
    FileHandle.standardError.write(Data("Could not write weights_blob.bin: \(error)\n".utf8))
    exit(1)
}
