// Normalized lower bands and collapse masks shared by the decoder and the
// encoder's stereo angle search. See quant_all_bands in celt/bands.c.
struct BandFolding {
    var normalized: [[Float]]
    private var masks: [[Int]]
    private var offset = 0, update = true

    init(channels: Int, samples: Int, bands: Int) {
        normalized = .init(repeating: .init(repeating: 0,count: samples),count: channels)
        masks = .init(repeating: .init(repeating: 0,count: bands),count: channels)
    }

    mutating func source(band i: Int, first: Int, edges: [Int], m: Int, blocks: Int,
                         spread: CELTSpread, resolution: Int, dual: Bool, bits: Int) -> (index: Int?, fill: [Int]) {
        let start = edges[i]*m, width = (edges[i+1]-edges[i])*m
        if (start-width >= edges[first]*m || i == first+1) && (update || offset == 0) { offset = i }
        update = bits > width*8
        if first > 0 && i == first+1 {
            let firstWidth = (edges[i]-edges[first])*m
            for ch in 0..<(dual ? 2 : 1) {
                for j in 0..<max(0,width-firstWidth) { normalized[ch][start+j] = normalized[ch][start+firstWidth-width+j] }
            }
        }
        var fill = [Int](repeating: (1 << blocks)-1,count: normalized.count)
        guard offset > 0 && (spread != .aggressive || blocks > 1 || resolution < 0) else { return (nil,fill) }
        let k = max(edges[first]*m,m*edges[offset]-width)
        for ch in fill.indices {
            fill[ch] = 0
            for j in first..<i where edges[j]*m < k+width && edges[j+1]*m > k { fill[ch] |= masks[ch][j] }
        }
        return (k,fill)
    }

    mutating func write(_ samples: [Float], at start: Int, band: Int, channel: Int, mask: Int) {
        masks[channel][band] = mask
        #if FixedPoint
        let root = CELTFixedMath.squareRoot(samples.count << 22)
        let scaled = samples.map { Float(CELTFixedMath.q15(root,Int(($0*16384).rounded())))/1024 }
        #else
        let scale = Float(samples.count).squareRoot()
        let scaled = samples.map { $0*scale }
        #endif
        normalized[channel].replaceSubrange(start..<start+samples.count,with: scaled)
    }
    mutating func setMask(_ mask: Int, channel: Int, band: Int) { masks[channel][band] = mask }
    var collapseMasks: [[Int]] { masks }

    // Restore energy in empty short blocks using the decoder's per-frame seed.
    static func repair(_ spectrum: inout [Float], start: Int, width: Int, lm: Int, mask: Int,
                       depth: Int, energyDifference: Float, seed: inout UInt32) {
        #if FixedPoint
        let amp = CELTFixedMath.antiCollapseAmplitude(width: width, depth: depth,
                                                      energyDifference: Int(energyDifference*1024), lm: lm)
        #else
        let threshold = 0.5 * CELTMath.exp2(-0.125 * Float(depth))
        let amp = min(threshold, 2 * CELTMath.exp2(-energyDifference) * (lm == 3 ? 1.41421356 : 1)) / Float(width).squareRoot()
        #endif
        let m = 1 << lm
        for block in 0..<m where mask & (1 << block) == 0 {
            for j in stride(from: start+block, to: start+width, by: m) {
                seed = seed &* 1664525 &+ 1013904223
                spectrum[j] = seed & 0x8000 != 0 ? amp : -amp
            }
        }
        #if FixedPoint
        let input = spectrum[start..<start+width].map { Int(($0*16384).rounded()) }
        spectrum.replaceSubrange(start..<start+width,with: CELTFixedMath.normalize(input,gain: 1,epsilon: 1))
        #else
        let energy = spectrum[start..<start+width].reduce(Float(1e-15)) { $0+$1*$1 }
        let factor = 1 / energy.squareRoot()
        for j in start..<start+width { spectrum[j] *= factor }
        #endif
    }
}
