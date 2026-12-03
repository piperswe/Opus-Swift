#if FixedPoint
import Foundation
import XCTest
@testable import Opus

final class FixedFilterTests: XCTestCase {
    func testShortBlockAntiCollapse() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fixed-anti-collapse",withExtension: "txt",subdirectory: "Fixtures"))
        let hashes = try String(contentsOf: url,encoding: .utf8).split(separator: "\n").map { try XCTUnwrap(UInt32($0)) }
        let geometry = CELTGeometry.standard
        var seed: UInt32 = 42, row = 0
        for lm in 2...3 {
            let blocks = 1 << lm, fullMask = (1 << blocks)-1
            for frame in 0..<64 {
                let channels = 1+frame%2, size = geometry.shortSize*blocks
                var spectrum = (0..<channels).map { _ in
                    (0..<size).map { _ -> Float in
                        seed = seed &* 1664525 &+ 1013904223
                        return Float(Int32(bitPattern: seed) >> 21)/16384
                    }
                }
                var noise = seed
                for i in 0..<geometry.bands {
                    let start = geometry.edges[i]*blocks, width = geometry.edges[i+1]*blocks-start
                    let energy = 7168-43*i
                    let previous = (0..<2).map { energy-(frame*803+i*347+$0*621)%20000 }
                    let prior = [previous[0]+1234,previous[1]-1000]
                    for ch in 0..<channels {
                        let mask = (frame*137+i*11+ch*53) & fullMask
                        if mask == fullMask { continue }
                        let a = channels == 1 ? previous.max()! : previous[ch]
                        let b = channels == 1 ? prior.max()! : prior[ch]
                        let depth = (1+width*((frame+i)%72))/width
                        BandFolding.repair(&spectrum[ch],start: start,width: width,lm: lm,mask: mask,
                                           depth: depth,energyDifference: Float(max(0,energy-min(a,b)))/1024,seed: &noise)
                    }
                }
                let hash = spectrum.joined().reduce(UInt32(2166136261)) {
                    ($0 ^ UInt32(UInt16(truncatingIfNeeded: Int($1*16384)))) &* 16777619
                }
                XCTAssertEqual(hash,hashes[row],"lm \(lm), frame \(frame)")
                row += 1
            }
        }
        XCTAssertEqual(row,hashes.count)
    }

    #if CustomModes
    func testAnalysisAndSynthesisEmphasis() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fixed-emphasis",withExtension: "txt",subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url,encoding: .utf8).split(separator: "\n")
        var row = 0
        for rate in [8000,16000,32000,48000] {
            let geometry = try CELTGeometry.custom(rate: rate,frameSize: rate/100)
            var seed: UInt32 = 42
            func draw() -> UInt32 { seed = 1664525 &* seed &+ 1013904223; return seed }
            for channels in 1...2 {
                var pre = CELTEmphasis(), post = CELTEmphasis()
                for frame in 0..<24 {
                    let step = frame%3+1
                    let input = (0..<(240*channels/step)).map { _ in Int(Int16(truncatingIfNeeded: draw() >> 16)) }
                    var output = [Int16](repeating: 0,count: input.count)
                    var hash: UInt32 = 2166136261
                    for ch in 0..<channels {
                        for i in 0..<240 {
                            let x = i.isMultiple(of: step) ? input[i/step*channels+ch] : 0
                            let y = pre.preemphasize(x,coefficients: geometry.preemphasis,channel: ch)
                            hash = (hash ^ UInt32(truncatingIfNeeded: y)) &* 16777619
                            let sample = post.deemphasize(Int(Int32(bitPattern: draw()) >> 4),coefficients: geometry.preemphasis,channel: ch)
                            if i.isMultiple(of: step) { output[i/step*channels+ch] = sample }
                        }
                    }
                    for x in output { hash = (hash ^ UInt32(UInt16(bitPattern: x))) &* 16777619 }
                    let state = (pre.words+post.words).map { String(Int32(bitPattern: $0)) }
                    XCTAssertEqual(([String(hash)]+state).joined(separator: " "),String(rows[row]),"rate \(rate), channels \(channels), frame \(frame)")
                    row += 1
                }
            }
        }
        XCTAssertEqual(row,rows.count)
    }
    #endif

    func testScalarPrefilterAndPostfilter() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fixed-comb",withExtension: "txt",subdirectory: "Fixtures"))
        let hashes = try String(contentsOf: url,encoding: .utf8).split(separator: "\n").map { try XCTUnwrap(UInt32($0)) }
        let geometry = CELTGeometry.standard
        var row = 0
        for feedback in [false,true] {
            for sign in [-1,1] {
                var seed: UInt32 = 42
                for frame in 0..<48 {
                    let input = (0..<1264).map { _ -> Int in
                        seed = 1664525 &* seed &+ 1013904223
                        return Int(Int32(bitPattern: seed) >> 3)
                    }
                    var output = input
                    let a = CombFilter(period: 17+frame%11,gain: Float(frame%9)*0.09375,tap: frame%3)
                    let b = frame.isMultiple(of: 4) ? a : CombFilter(period: 32+frame%47,gain: Float((frame+3)%9)*0.09375,tap: (frame+1)%3)
                    for i in 1024..<1264 {
                        let fraction = Int(geometry.combFraction(at: i-1024)*32768)
                        output[i] = a.fixedSample(to: b,at: i,fraction: fraction,sign: sign) { feedback ? output[$0] : input[$0] }
                    }
                    let hash = output.suffix(240).reduce(UInt32(2166136261)) { ($0 ^ UInt32(truncatingIfNeeded: $1)) &* 16777619 }
                    XCTAssertEqual(hash,hashes[row],"feedback \(feedback), sign \(sign), frame \(frame)")
                    row += 1
                }
            }
        }
        XCTAssertEqual(row,hashes.count)
    }
}
#endif
