// Port of src/repacketizer_demo.c. Copyright 2011 Xiph.Org Foundation. See LICENSE.
import Foundation
import Opus
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

private struct Diagnostic: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

private func report(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

private func run() throws {
    let args = CommandLine.arguments
    let usage = "usage: \(args[0]) [options] input_file output_file"
    guard args.count >= 3 else { throw Diagnostic(usage) }
    var merge = 1, split = false, index = 1
    while index < args.count-2 {
        switch args[index] {
        case "-merge":
            index += 1
            merge = Int(atoi(args[index]))
            guard merge >= 1 else { throw Diagnostic("-merge parameter must be at least 1.") }
            guard merge <= 48 else { throw Diagnostic("-merge parameter must be less than 48.") }
        case "-split": split = true
        default: throw Diagnostic("Unknown option: \(args[index])\n"+usage)
        }
        index += 1
    }
    let source = args[args.count-2], destination = args[args.count-1]
    guard let input = fopen(source,"rb") else { throw Diagnostic("Error opening input file: \(source)") }
    defer { fclose(input) }
    guard let output = fopen(destination,"wb") else { throw Diagnostic("Error opening output file: \(destination)") }
    defer { fclose(output) }

    func read(_ count: Int, failure: String) throws -> [UInt8]? {
        var bytes = [UInt8](repeating: 0,count: count)
        guard count > 0 else { throw Diagnostic(failure) }
        if bytes.withUnsafeMutableBytes({ fread($0.baseAddress,1,count,input) }) == count { return bytes }
        if feof(input) != 0 { return nil }
        throw Diagnostic(failure)
    }

    while true {
        var rp = Repacketizer(), finalRange = [UInt8]()
        for _ in 0..<merge {
            guard let size = try read(4,failure: "Error reading payload length.") else { return }
            let length = size.reduce(0) { $0 << 8 | Int($1) }
            guard length <= 1500 else { throw Diagnostic("Invalid payload length") }
            guard let range = try read(4,failure: "Error reading."),
                  let payload = try read(length,failure: "Error reading packet of \(length) bytes.") else { return }
            do { try rp.append(payload) }
            catch { report("opus_repacketizer_cat() failed: \(error)"); break }
            finalRange = range
        }
        let groups = split ? (0..<rp.frameCount).map { $0..<$0+1 } : [0..<rp.frameCount]
        for group in groups {
            let packet: [UInt8]
            do {
                packet = try rp.packet(frames: group)
                guard packet.count <= 32000 else { throw OpusError.bufferTooSmall }
            } catch {
                report("opus_repacketizer_out() failed: \(error)")
                continue
            }
            var size = UInt32(packet.count).bigEndian
            var record = withUnsafeBytes(of: &size) { Array($0) }
            record += group.upperBound == rp.frameCount ? finalRange : [0,0,0,0]
            record += packet
            let written = record.withUnsafeBytes { fwrite($0.baseAddress,1,$0.count,output) }
            guard written == record.count else { throw Diagnostic("Error writing.") }
        }
    }
}

do { try run() }
catch let error as Diagnostic { report(error.message); exit(1) }
catch { report(String(describing: error)); exit(1) }
