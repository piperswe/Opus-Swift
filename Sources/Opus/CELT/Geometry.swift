// CELT mode parameters shared by the standard Opus codec and custom modes.
import Foundation

#if FixedPoint
typealias CELTEncoderSignal = Int   // Q12
#else
typealias CELTEncoderSignal = Float
#endif

struct CELTGeometry: Sendable {
    var rate: Int, shortSize: Int, maxLM: Int, effective: Int
    var edges: [Int], logWidths: [Int], allocation: [Int], caps: [Int], cacheIndex: [Int], cacheBits: [Int]
    var window: [Float], transforms: [CELTMDCT], preemphasis: [Float]
    init(rate: Int, shortSize: Int, maxLM: Int, effective: Int, edges: [Int], logWidths: [Int],
         allocation: [Int], caps: [Int], cacheIndex: [Int], cacheBits: [Int], window: [Float],
         transforms: [CELTMDCT], preemphasis: [Float]) {
        self.rate = rate
        self.shortSize = shortSize
        self.maxLM = maxLM
        self.effective = effective
        self.edges = edges
        self.logWidths = logWidths
        self.allocation = allocation
        self.caps = caps
        self.cacheIndex = cacheIndex
        self.cacheBits = cacheBits
        self.window = window
        self.transforms = transforms
        self.preemphasis = preemphasis
        #if FixedPoint
        fixedTransforms = transforms.map { try! FixedMDCT(size: $0.size, standard: rate == 48000 && shortSize == 120 && maxLM == 3) }
        fixedWindow = (0..<window.count).map {
            let s = sin(0.5*Double.pi*(Double($0)+0.5)/Double(window.count))
            return min(32767,Int(floor(0.5+32768*sin(0.5*Double.pi*s*s))))
        }
        #endif
    }
    #if FixedPoint
    private let fixedTransforms: [FixedMDCT]
    let fixedWindow: [Int]
    func forwardFixed(_ input: [Int], level: Int) -> [Int] {
        fixedTransforms[level].forward(input,window: fixedWindow)
    }

    static func signalQ12(_ x: Float) -> Int {
        Int(max(Double(Int32.min),min(Double(Int32.max),(Double(x)*4096).rounded())))
    }
    #endif
    static func signalWord(_ sample: CELTEncoderSignal) -> UInt32 {
        #if FixedPoint
        return UInt32(bitPattern: Int32(sample))
        #else
        return sample.bitPattern
        #endif
    }

    static func encoderSignal(_ word: UInt32) -> CELTEncoderSignal {
        #if FixedPoint
        return Int(Int32(bitPattern: word))
        #else
        return Float(bitPattern: word)
        #endif
    }

    func combFraction(at phase: Int) -> Float {
        guard phase < window.count else { return 1 }
        #if FixedPoint
        let w = fixedWindow[phase]
        return Float((w*w) >> 15)/32768
        #else
        return window[phase]*window[phase]
        #endif
    }
    func forward(_ input: [Float], level: Int) -> [Float] {
        #if FixedPoint
        return forwardFixed(input.map(Self.signalQ12),level: level).map { Float($0)/4096 }
        #else
        return transforms[level].forward(input,window: window)
        #endif
    }
    func backward(_ input: [Float], level: Int, previous: [Float]) -> [Float] {
        #if FixedPoint
        return fixedTransforms[level].backward(input.map(Self.signalQ12),window: fixedWindow,previous: previous.map(Self.signalQ12)).map { Float($0)/4096 }
        #else
        return transforms[level].backward(input,window: window,previous: previous)
        #endif
    }
    var bands: Int { edges.count-1 }
    static let standard = CELTGeometry(rate: 48000,shortSize: 120,maxLM: 3,effective: 21,edges: CELTModeTables.edges,
        logWidths: CELTModeTables.logWidths,allocation: CELTModeTables.allocation,caps: CELTModeTables.caps,
        cacheIndex: CELTModeTables.cacheIndex,cacheBits: CELTModeTables.cacheBits,window: CELTModeTables.window,
        transforms: [240,480,960,1920].map { try! CELTMDCT(size: $0, standard: true) },preemphasis: [0.8500061,0,1,1])
}

#if CustomModes
extension CELTGeometry {
    static func custom(rate: Int, frameSize: Int) throws -> Self {
        if rate == 48000 && [120,240,480,960].contains(frameSize) { return .standard }
        guard (8000...96000).contains(rate),(40...1024).contains(frameSize),frameSize.isMultiple(of: 2),
              frameSize*1000 >= rate else { throw OpusError.badArgument }
        let lm = (1...3).reversed().first { frameSize*(600 >> $0) >= rate && frameSize.isMultiple(of: 2 << $0) } ?? 0
        let short = frameSize >> lm, overlap = short/4*4
        guard short*300 <= rate else { throw OpusError.badArgument }
        let transforms = try (0...lm).map { try CELTMDCT(size: (2*short) << $0) }
        let edges = customEdges(rate: rate,short: short), bands = edges.count-1
        guard bands > 0 && bands <= 25, (edges[bands]-edges[bands-1]) << lm <= 208 else { throw OpusError.badArgument }
        let effective = edges.lastIndex(where: { $0 <= short })!
        let logs = (0..<bands).map { fractionalLog(UInt32(edges[$0+1]-edges[$0])) }
        let allocation: [Int]
        if rate == 400*short { allocation = CELTModeTables.allocation }
        else {
            let base = CELTModeTables.edges
            allocation = (0..<11*bands).map { cell in
                let hz = edges[cell%bands]*rate/short, row = cell/bands*21
                guard let k = (1..<21).first(where: { 400*base[$0] > hz }) else { return CELTModeTables.allocation[row+20] }
                let a = 400*base[k]-hz, b = hz-400*base[k-1]
                return (a*CELTModeTables.allocation[row+k-1]+b*CELTModeTables.allocation[row+k])/(a+b)
            }
        }
        let cache = pulseCache(edges: edges,logs: logs,lm: lm)
        let window = (0..<overlap).map { i -> Float in
            let s = sin(0.5*Double.pi*(Double(i)+0.5)/Double(overlap))
            return Float(sin(0.5*Double.pi*s*s))
        }
        let coefficients: [Float]
        switch rate {
        case ..<12000: coefficients = [0.3500061035,-0.1799926758,0.2719968125,3.6765136719]
        case ..<24000: coefficients = [0.6000061035,-0.1799926758,0.4424998650,2.2598876953]
        case ..<40000: coefficients = [0.7799987793,-0.1000061035,0.7499771125,1.3333740234]
        default: coefficients = standard.preemphasis
        }
        return Self(rate: rate,shortSize: short,maxLM: lm,effective: effective,edges: edges,logWidths: logs,
                    allocation: allocation,caps: cache.caps,cacheIndex: cache.index,cacheBits: cache.bits,
                    window: window,transforms: transforms,preemphasis: coefficients)
    }

    private static func customEdges(rate: Int, short: Int) -> [Int] {
        if rate == 400*short { return CELTModeTables.edges }
        let bark = [0,100,200,300,400,510,630,770,920,1080,1270,1480,1720,2000,2320,2700,
                    3150,3700,4400,5300,6400,7700,9500,12000,15500,20000]
        let res = (rate+short)/(2*short)
        let n = (1..<25).first { bark[$0+1]*2 >= rate } ?? 25
        let lin = (0..<n).first { bark[$0+1]-bark[$0] >= res } ?? n
        let low = (bark[lin]+res/2)/res, count = low+n-lin
        var edges = Array(0...count), offset = low > 0 ? (low-1)*res-bark[lin-1] : 0
        for i in 0..<n-lin {
            let target = bark[lin+i]
            edges[low+i] = (target+offset/2+res)/(2*res)*2
            offset = edges[low+i]*res-target
        }
        for i in 0..<count { edges[i] = max(i,edges[i]) }
        edges[count] = min(short,(bark[n]+res)/(2*res)*2)
        for i in 1..<count-1 where edges[i+1]-edges[i] < edges[i]-edges[i-1] {
            edges[i] -= (2*edges[i]-edges[i-1]-edges[i+1])/2
        }
        var result = [0]
        for edge in edges.dropFirst() where edge > result.last! { result.append(edge) }
        return result
    }

    private static func fractionalLog(_ value: UInt32) -> Int {
        let length = 32-value.leadingZeroBitCount
        if value.nonzeroBitCount == 1 { return (length-1)*8 }
        var v = length>16 ? ((UInt64(value)-1) >> (length-16))+1 : UInt64(value) << (16-length)
        var log = (length-1)*8
        for shift in (0...3).reversed() {
            let b = v >> 16
            log += Int(b) << shift
            v = (v+b) >> b
            v = (v*v+32767) >> 15
        }
        return log+(v > 32768 ? 1 : 0)
    }

    private static func pulseCache(edges: [Int], logs: [Int], lm: Int) -> (index: [Int],bits: [Int],caps: [Int]) {
        let bands = logs.count, maxN = [32767,32767,32767,1476,283,109,60,40,29,24,20,18,16,14,13]
        let maxK = [32767,32767,32767,32767,1172,238,95,53,36,27,22,18,16,15,13]
        var known = [Int:Int](), index = [Int](), bits = [Int]()
        for level in 0...lm+1 {
            for j in logs.indices {
                let n = (edges[j+1]-edges[j])*(1 << level)/2
                if n == 0 { index.append(-1); continue }
                if let base = known[n] { index.append(base); continue }
                let base = bits.count
                index.append(base); known[n] = base
                var costs = [Int]()
                for i in 1...40 {
                    let k = i<8 ? i : (8+(i&7)) << ((i >> 3)-1)
                    guard n < 14 ? k <= maxK[n] : k < 14 && n <= maxN[k] else { break }
                    let count = n == 1 ? UInt32(2) : PulseCodebook(dimensions: n,pulses: k).count
                    costs.append(fractionalLog(count)-1)
                }
                bits += [costs.count]+costs
            }
        }
        var caps = [Int]()
        for level in 0...lm {
            for channels in 1...2 {
                for j in logs.indices {
                    var n = edges[j+1]-edges[j], base = 0, cost: Int
                    let span = n << level
                    if span == 1 { cost = channels*9*8 }
                    else {
                        if n > 2 { n >>= 1; base = -1 }
                        else if n == 1 { base = min(level,1); n <<= base }
                        let at = index[(base+1)*bands+j]
                        cost = bits[at+bits[at]]+1
                        for k in 0..<level-base {
                            cost *= 2
                            let offset = ((logs[j]+(base+k)*8) >> 1)-4
                            let num = 459*((2*n-1)*offset+cost), den = (2*n-1)*512-459
                            cost += min(57,(num+den/2)/den); n *= 2
                        }
                        if channels == 2 {
                            cost *= 2
                            let offset = ((logs[j]+level*8) >> 1)-(n==2 ? 16 : 4)
                            let dof = 2*n-1-(n==2 ? 1 : 0), factor = n==2 ? 512 : 487
                            let den = dof*512-factor
                            cost += min(n==2 ? 64 : 61,(factor*(cost+dof*offset)+den/2)/den)
                        }
                        let dof = channels*n+(channels == 2 && n>2 ? 1 : 0)
                        let offset = ((logs[j]+level*8) >> 1)-21+(n == 2 ? 2 : 0)
                        let den = (dof-1)*8
                        cost += channels*8*min(8,(cost+dof*offset+den/2)/den)
                    }
                    caps.append(4*cost/(channels*span)-64)
                }
            }
        }
        return (index,bits,caps)
    }
}
#endif
