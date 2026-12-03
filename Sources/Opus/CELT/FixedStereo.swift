#if FixedPoint
// CELT mid/side and intensity stereo for normalized Q14 coefficients.
extension CELTFixedMath {
    static func stereoSplit(_ left: [Float], _ right: [Float]) -> ([Float], [Float]) {
        var mid = [Float](), side = [Float]()
        mid.reserveCapacity(left.count)
        side.reserveCapacity(left.count)
        for (l,r) in zip(left,right) {
            let x = Int((l*16384).rounded()), y = Int((r*16384).rounded())
            mid.append(Float(q15(23170,x+y))/16384)
            side.append(Float(q15(23170,y-x))/16384)
        }
        return (mid,side)
    }

    static func intensityMix(_ left: [Float], _ right: [Float], amplitudes: (Int,Int), inverted: Bool) -> [Float] {
        let shift = integerLog(max(1,amplitudes.0,amplitudes.1))-13
        let a = amplitudes.0 >> shift, b = amplitudes.1 >> shift
        let norm = 1+squareRoot(1+a*a+b*b)
        let leftWeight = (a << 14)/norm, rightWeight = (inverted ? -1 : 1)*((b << 14)/norm)
        return zip(left,right).map { l,r in
            let x = Int((l*16384).rounded()), y = Int((r*16384).rounded())
            return Float((leftWeight*x+rightWeight*y) >> 14)/16384
        }
    }

    static func stereoScore(_ left: [Float], _ right: [Float], decodedLeft: [Float], decodedRight: [Float],
                            amplitudes: (Int,Int)) -> Int {
        let floor = min(amplitudes.0,amplitudes.1)/3
        let shift = integerLog(1+max(amplitudes.0,amplitudes.1)+floor)-14
        func channelScore(_ original: [Float], _ decoded: [Float], amplitude: Int) -> Int {
            let dot = zip(original,decoded).reduce(0) {
                $0+Int(($1.0*16384).rounded())*Int(($1.1*16384).rounded())
            }
            return q15((amplitude+floor) >> shift,Int(Int32(truncatingIfNeeded: dot)))
        }
        return channelScore(left,decodedLeft,amplitude: amplitudes.0)+channelScore(right,decodedRight,amplitude: amplitudes.1)
    }
}
#endif
