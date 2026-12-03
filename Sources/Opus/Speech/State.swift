#if DeepPLC
/// Fixed-size arrays in a C codec snapshot. Model constants are shared and
/// reconstructed from the package resources. Only mutable history goes here.
struct SpeechStateArchive {
    var output = [UInt32]()
    let input: UnsafeBufferPointer<UInt32>?
    var cursor = 0
    init(reading input: UnsafeBufferPointer<UInt32>? = nil) { self.input = input }

    mutating func integers(_ value: inout Int) {
        if let input { value = Int(Int32(bitPattern: input[cursor])); cursor += 1 }
        else { output.append(UInt32(truncatingIfNeeded: value)) }
    }
    mutating func boolean(_ value: inout Bool) {
        var i = value ? 1 : 0
        integers(&i); value = i != 0
    }
    mutating func float(_ value: inout Float) {
        if let input { value = Float(bitPattern: input[cursor]); cursor += 1 }
        else { output.append(value.bitPattern) }
    }
    mutating func array(_ values: inout [Float]) {
        if let input {
            let count = values.count
            values = input[cursor..<cursor+count].map(Float.init(bitPattern:))
            cursor += count
        } else { output += values.map(\.bitPattern) }
    }
    mutating func matrix(_ rows: inout [[Float]]) {
        for i in rows.indices { array(&rows[i]) }
    }
}

extension DeepConcealment {
    static let storageWords: Int = {
        var prototype = try! initial.get(), archive = SpeechStateArchive()
        prototype.archive(&archive)
        return archive.output.count
    }()
    mutating func archive(_ archive: inout SpeechStateArchive) {
        archive.boolean(&gap); archive.boolean(&blending)
        archive.integers(&losses); archive.integers(&analysisPosition); archive.integers(&predictionPosition)
        archive.array(&pcm); archive.matrix(&context); archive.matrix(&state)
        for i in backups.indices { archive.matrix(&backups[i]) }
        var count = future.count
        archive.integers(&count); archive.integers(&skip)
        var buffer = future.flatMap { $0 }
        buffer += repeatElement(0,count: 2000-buffer.count)
        archive.array(&buffer)
        if archive.input != nil { future = (0..<count).map { Array(buffer[20*$0..<20*($0+1)]) } }
        analysis.archive(&archive); synthesizer.archive(&archive)
    }
}
#endif
