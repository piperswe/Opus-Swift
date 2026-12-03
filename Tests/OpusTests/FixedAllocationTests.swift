#if FixedPoint
import Foundation
import XCTest
@testable import Opus

final class FixedAllocationTests: XCTestCase {
    func testStereoTrimAndSpreadingDecisions() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fixed-stereo-allocation", withExtension: "txt", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        var seed: UInt32 = 42
        func draw() -> UInt32 {
            seed = seed &* 1664525 &+ 1013904223
            return seed
        }
        var allocation = EncoderAllocation(), prefilter = CELTPrefilter()
        for frame in 0..<512 {
            let lm = frame%4, channels = 1+frame/4%2, end = 13+frame%9
            let weights = (0..<21).map { _ in 1 << Int(draw()%6) }
            let energies = (0..<42).map { _ in Float(Int(draw()%25000)-17000)/1024 }
            var spectrum = [[Float]]()
            for ch in 0..<channels {
                var bins = [Float]()
                for i in 0..<(120 << lm) {
                    let x = (Int(draw() >> 17)-16384) >> (frame/8%6)
                    if ch == 1 && frame%3 != 0 {
                        bins.append(frame%3 == 1 ? spectrum[0][i] : -spectrum[0][i])
                    } else { bins.append(Float(x)/16384) }
                }
                spectrum.append(bins)
            }
            allocation.intensity = frame*7%(end+1)
            let dual = allocation.dualStereo(spectrum, geometry: .standard, lm: lm)
            let trim = allocation.trim(spectrum, logEnergy: energies, bands: 0..<end, geometry: .standard,
                equivalentRate: 32000+frame*313%96000, lm: lm, tfEstimate: Float(frame*157%16385)/16384,
                toneSlope: frame%3 == 0 ? nil : Float(frame%128-64)/128, surround: Float(frame*67%2049-1024)/1024)
            allocation.chooseSpread(spectrum, complexity: 10, capacity: 100, geometry: .standard,
                bands: 0..<end, lm: lm, transient: false, weights: weights, prefilter: &prefilter, updatePitch: frame%3 == 1)
            let state = [dual ? 1 : 0, trim, Int(allocation.stereoSaving*256), allocation.spread.rawValue,
                         allocation.tonalAverage, prefilter.highFrequencyAverage, prefilter.tapDecision]
            XCTAssertEqual(state, rows[frame].split(separator: " ").compactMap { Int($0) }, "frame \(frame)")
        }
        XCTAssertEqual(rows.count, 512)
    }

    func testVariableBitrateTargetsAndReservoir() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fixed-vbr", withExtension: "txt", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        var control = CELTVariableBitrate()
        for frame in 0..<1536 {
            let lm = frame%4, channels = 1+frame/4%2
            let rate = 500+frame*751%43000, equivalent = 12000+frame*311%128000
            let constrained = frame/8%2 != 0
            var history = EncoderAllocation()
            history.previousCoded = frame%22
            history.intensity = frame*7%22
            history.stereoSaving = Float(frame*47%385)/256
            var analysis = TonalityAnalysis.Spectrum()
            analysis.tone = Float(frame%128)/128
            analysis.activity = Float(frame%32)/32
            let target = control.target(rate: rate, equivalent: equivalent, lm: lm, channels: channels,
                geometry: .standard, allocation: history, constrained: constrained, boost: frame*23%1000,
                depth: Float(frame*41%30720-5120)/1024, transient: Float(frame*157%16385)/16384,
                temporal: Float(frame*193%4609-1536)/1024, pitchChanged: frame%7 == 0,
                analysis: frame%3 == 0 ? nil : analysis,
                surround: frame%5 == 0 ? Float(frame*33%2049-1024)/1024 : nil, isLFE: frame%17 == 0)
            let bytes = control.bytes(target: target, rate: rate, minimum: 2+frame%19, maximum: 1275 >> (3-lm),
                                      lmDiff: 3-lm, constrained: constrained, silent: frame%41 == 0)
            XCTAssertEqual("\(target) \(bytes) \(control.drift) \(control.reservoir)", String(rows[frame]), "frame \(frame)")
        }
        XCTAssertEqual(rows.count, 1536)
    }

    func testDynamicAllocation() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fixed-dynalloc", withExtension: "txt", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        let geometry = CELTGeometry.standard
        var seed: UInt32 = 42
        func draw(_ modulus: UInt32) -> Int {
            seed = seed &* 1664525 &+ 1013904223
            return Int(seed % modulus)
        }
        func energy() -> Float { Float(draw(25000)-17000)/1024 }
        for lm in 0...3 {
            for frame in 0..<128 {
                let channels = 1+frame%2, end = 17+frame%5, start = frame%7 == 0 ? 14 : 0
                var target = [Float](), long = [Float](), previous = [Float]()
                for _ in 0..<42 {
                    target.append(energy())
                    long.append(energy())
                    previous.append(energy())
                }
                var surround = CELTSurroundMask(energy: Array(repeating: 0, count: 42), channels: channels, previousBands: 21)
                var leak = [UInt8]()
                for i in 0..<21 {
                    surround.boosts[i] = frame%4 == 0 ? Float(draw(3000))/1024 : 0
                    if i < 19 { leak.append(UInt8(draw(128))) }
                }
                let result = CELTSpectralAnalysis(logEnergy: target, longEnergy: long, previous: previous,
                    geometry: geometry, channels: channels, bands: start..<end, lm: lm,
                    capacity: 15+frame*23%220, depth: 8+frame%17, transient: (frame/2)%2 == 1,
                    vbr: (frame/4)%2 == 1, constrained: (frame/8)%2 == 1, leakage: frame%3 == 0 ? [] : leak,
                    surround: surround, isLFE: frame%13 == 0)
                var hash: UInt32 = 2166136261
                for i in start..<end {
                    hash = (hash ^ UInt32(truncatingIfNeeded: result.offsets[i])) &* 16777619
                    hash = (hash ^ UInt32(result.importance[i])) &* 16777619
                }
                for weight in result.spreadWeight { hash = (hash ^ UInt32(weight)) &* 16777619 }
                XCTAssertEqual("\(Int(result.maximumDepth*1024)) \(result.totalBoost) \(hash)",
                               String(rows[lm*128+frame]), "lm \(lm), frame \(frame)")
            }
        }
        XCTAssertEqual(rows.count, 512)
    }
}
#endif
