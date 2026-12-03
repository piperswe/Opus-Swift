// Port of silk/A2NLSF.c. Copyright 2006–2011 Skype Limited. See LICENSE.
extension SILKLinearPrediction {
    /// Convert Q16 whitening coefficients to alternating roots on the Q15 frequency grid.
    static func spectralFrequencies(_ coefficients: [Int]) -> [Int] {
        let order = coefficients.count, half = order/2
        let cosine = SILKTables.LSFCosTab_FIX_Q12
        var a = coefficients
        func polynomial(odd: Bool) -> [Int] {
            var p = [Int](repeating: 65536, count: half+1)
            for i in 0..<half {
                p[i] = -a[half-i-1] + (odd ? a[half+i] : -a[half+i])
            }
            for i in (1...half).reversed() { p[i-1] += odd ? p[i] : -p[i] }
            for k in 2...half {
                for n in ((k+1)..<(half+1)).reversed() { p[n-2] -= p[n] }
                p[k-2] -= 2*p[k]
            }
            return p
        }
        func value(_ polynomial: [Int], _ x: Int) -> Int {
            polynomial.dropLast().reversed().reduce(polynomial[half]) {
                Int(Int32(truncatingIfNeeded: $1 + (($0*x) >> 12)))
            }
        }
        for attempt in 0...16 {
            if attempt > 0 {
                let delta = -(1 << attempt)
                var chirp = 65536+delta
                for i in a.indices {
                    a[i] = (chirp*a[i]) >> 16
                    chirp += (Int(Int32(truncatingIfNeeded: chirp*delta))+32768) >> 16
                }
            }
            let polynomials = [polynomial(odd: false), polynomial(odd: true)]
            var roots = [Int]()
            var xlo = cosine[0], ylo = value(polynomials[0], xlo)
            if ylo < 0 {
                roots.append(0)
                ylo = value(polynomials[1], xlo)
            }
            var interval = 1, threshold = 0
            while interval < cosine.count {
                let p = polynomials[roots.count & 1]
                var xhi = cosine[interval], yhi = value(p, xhi)
                if (ylo <= 0 && yhi >= threshold) || (ylo >= 0 && yhi <= -threshold) {
                    threshold = yhi == 0 ? 1 : 0
                    var fraction = -256
                    for m in 0..<3 {
                        let xmid = (xlo+xhi+1) >> 1, ymid = value(p, xmid)
                        if (ylo <= 0 && ymid >= 0) || (ylo >= 0 && ymid <= 0) {
                            xhi = xmid
                            yhi = ymid
                        } else {
                            xlo = xmid
                            ylo = ymid
                            fraction += 128 >> m
                        }
                    }
                    let denominator = ylo-yhi
                    if abs(ylo) < 65536 {
                        if denominator != 0 { fraction += (32*ylo + (denominator >> 1))/denominator }
                    } else { fraction += ylo/(denominator >> 5) }
                    roots.append(min(32767, interval*256+fraction))
                    if roots.count == order { return roots }
                    xlo = cosine[interval-1]
                    ylo = (1 - (roots.count & 2)) << 12
                } else {
                    interval += 1
                    xlo = xhi
                    ylo = yhi
                    threshold = 0
                }
            }
        }
        let step = 32768/(order+1)
        return (1...order).map { $0*step }
    }
}
