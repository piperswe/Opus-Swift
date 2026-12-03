#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Buffered stdio matches the release demo's record reads on files and pipes.
final class DemoFile {
    private let file: UnsafeMutablePointer<FILE>

    init(reading path: String) throws {
        guard let stream = fopen(path, "rb") else { throw DemoError("Could not open input file \(path)") }
        file = stream
    }

    init(writing path: String) throws {
        guard let stream = fopen(path, "wb+") else { throw DemoError("Could not open output file \(path)") }
        file = stream
    }

    deinit { fclose(file) }

    func sizeForModeSchedule() -> Int {
        guard fseek(file, 0, SEEK_END) == 0 else { return -1 }
        let size = ftell(file)
        fseek(file, 0, SEEK_SET)
        return size
    }

    func read(_ count: Int) -> [UInt8] {
        guard count > 0 else { return [] }
        var bytes = [UInt8](repeating: 0, count: count)
        let read = bytes.withUnsafeMutableBytes { fread($0.baseAddress, 1, count, file) }
        bytes.removeLast(count-read)
        return bytes
    }

    func readWord() -> UInt32? {
        let bytes = read(4)
        guard bytes.count == 4 else { return nil }
        return bytes.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }

    func write<T>(_ values: [T]) throws {
        let success = values.withUnsafeBytes { bytes in
            bytes.isEmpty || fwrite(bytes.baseAddress, 1, bytes.count, file) == bytes.count
        }
        guard success else { throw DemoError("Error writing.") }
    }
}
