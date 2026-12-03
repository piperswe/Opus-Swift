// Port of src/repacketizer_demo.c, libopus 1.5.2. See LICENSE.
import Foundation
import Opus

private func diagnostic(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

private func run() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    guard args.count >= 2 else { throw OpusError.badArgument }
    var options = args.dropLast(2)[...]
    var merge = 1
    var split = false
    while let option = options.popFirst() {
        switch option {
        case "-merge":
            guard let text = options.popFirst(), let value = Int(text), (1...48).contains(value)
            else { throw OpusError.badArgument }
            merge = value
        case "-split": split = true
        default: throw OpusError.badArgument
        }
    }
    let input = try FileHandle(forReadingFrom: URL(fileURLWithPath: args[args.count - 2]))
    defer { try? input.close() }
    let destination = URL(fileURLWithPath: args.last!)
    if !FileManager.default.fileExists(atPath: destination.path) {
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
    let output = try FileHandle(forWritingTo: destination)
    defer { try? output.close() }
    try output.truncate(atOffset: 0)

    func read(_ count: Int) throws -> Data? {
        var bytes = Data()
        while bytes.count < count {
            guard let part = try input.read(upToCount: count - bytes.count), !part.isEmpty else { return nil }
            bytes += part
        }
        return bytes
    }
    while true {
        var rp = Repacketizer()
        var finalRange = Data(repeating: 0, count: 4)
        for _ in 0..<merge {
            guard let header = try read(8) else { return }
            let length = header.prefix(4).reduce(0) { $0 << 8 | Int($1) }
            guard length <= 1500 else { throw OpusError.invalidPacket }
            guard length > 0, let payload = try read(length) else { return }
            do { try rp.append(Array(payload)) }
            catch { diagnostic("opus_repacketizer_cat() failed: corrupted stream"); break }
            finalRange = header.suffix(4)
        }
        if rp.frameCount == 0 { continue }
        let groups = split ? (0..<rp.frameCount).map { $0..<$0 + 1 } : [0..<rp.frameCount]
        for group in groups {
            let bytes = try rp.packet(frames: group)
            var size = UInt32(bytes.count).bigEndian
            var record = withUnsafeBytes(of: &size) { Data($0) }
            record += group.upperBound == rp.frameCount ? finalRange : Data(repeating: 0, count: 4)
            record += bytes
            try output.write(contentsOf: record)
        }
    }
}

do { try run() }
catch {
    diagnostic("\(error)\nusage: repacketizer_demo [-merge N] [-split] input_file output_file")
    exit(1)
}
