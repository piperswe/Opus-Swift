// The upstream command-line programs use the host C library's rand sequence.

package struct DemoRandom {
    #if canImport(Darwin)
    private var state: Int64
    package init(seed: UInt32) { state = Int64(seed) }
    package mutating func next() -> Int {
        if state == 0 { state = 123459876 }
        state = (16807*state) % 2147483647
        return Int(state)
    }
    #else
    private var words: [UInt32]
    private var front = 3, rear = 0

    package init(seed: UInt32) {
        var x = Int64(Int32(bitPattern: seed == 0 ? 1 : seed))
        words = [UInt32(truncatingIfNeeded: x)]
        for _ in 1..<31 {
            x = 16807*(x % 127773) - 2836*(x / 127773)
            if x < 0 { x += 2147483647 }
            words.append(UInt32(x))
        }
        for _ in 0..<310 { _ = next() }
    }

    package mutating func next() -> Int {
        let value = words[front] &+ words[rear]
        words[front] = value
        front = (front+1) % 31
        rear = (rear+1) % 31
        return Int(value >> 1)
    }
    #endif
}
