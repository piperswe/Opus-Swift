import Foundation
import XCTest
@testable import Opus

final class TonalityTests: XCTestCase {
    #if FixedPoint
    private let fixture = "fixed-tonality"
    #else
    private let fixture = "tonality"
    #endif

    func testOverlappingAnalysisWindows() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: fixture+"-lookahead",withExtension: "txt",subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url,encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(rows.count,140)
        var seed: UInt32 = 42, pcm = [Float]()
        for i in 0..<(240*960*2) {
            seed = seed &* 1664525 &+ 1013904223
            let noise = Int(Int16(truncatingIfNeeded: seed >> 16))
            let tone = (i/2%149-74)*240
            let sample = (i/(960*2*9))%2 == 1 ? noise : tone+noise/8
            pcm.append(Float(sample)/32768)
        }
        var analysis = TonalityAnalysis()
        for (frame,row) in rows.enumerated() {
            let fields = row.split(separator: " ")
            let count = try XCTUnwrap(Int(fields[1]))
            let start = frame*960*2, window = Array(pcm[start..<start+count*2])
            let actual = try XCTUnwrap(analysis.analyze(window,channels: 2,sampleRate: 48000,lsb: 16,frameSize: 960))
            XCTAssertEqual(actual.bandwidth,Int(fields[2]))
            for (value,expected) in zip([actual.music,actual.minimum,actual.maximum,actual.spectrum.tone], fields[3...]) {
                XCTAssertEqual(value,try XCTUnwrap(Float(expected)),accuracy: 0.00005,"frame \(frame)")
            }
            if frame == 69 {
                let state = analysis.save()
                XCTAssertEqual(state.count,TonalityAnalysis.storageWords)
                analysis = state.withUnsafeBufferPointer { TonalityAnalysis(restoring: $0.baseAddress!) }
            }
        }
    }

    func testScalarMusicProbabilityAndBandwidth() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: fixture, withExtension: "txt", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(rows.count, 600)
        var analysis = TonalityAnalysis(), seed: UInt32 = 42, offset = 0
        for (j, row) in rows.enumerated() {
            let frame = j%100
            if frame == 0 { analysis = TonalityAnalysis(); seed = 42; offset = 0 }
            let fields = row.split(separator: " ")
            let rate = try XCTUnwrap(Int(fields[0])), channels = try XCTUnwrap(Int(fields[1]))
            let n = try XCTUnwrap(Int(fields[2])), bandwidth = try XCTUnwrap(Int(fields[3]))
            let input = (0..<n*channels).map { i -> Float in
                seed = seed &* 1664525 &+ 1013904223
                let saw = ((offset+i/channels)%149-74)*270
                let noise = Int(Int16(truncatingIfNeeded: seed >> 16))
                let sample = frame%31 < 5 ? 0 : (frame%31 < 13 ? noise : saw+(noise >> 3))
                return Float(sample)/32768
            }
            offset += n
            let actual = analysis.analyze(input, channels: channels, sampleRate: rate, lsb: 16)
            let context = "\(rate) Hz, \(channels) channels, frame \(frame)"
            XCTAssertEqual(actual?.bandwidth ?? -1, bandwidth, context)
            if let actual {
                let spectral = actual.spectrum
                let values = [spectral.tone, spectral.slope, spectral.activity, spectral.pitchRatio]
                for (value,field) in zip(values,fields[7..<11]) {
                    XCTAssertEqual(value,try XCTUnwrap(Float(field)),accuracy: 0.00005,context)
                }
                XCTAssertEqual(spectral.leakage,fields.dropFirst(11).compactMap { UInt8($0) },context)
                for (value, field) in zip([actual.music,actual.minimum,actual.maximum], fields.dropFirst(4)) {
                    let expected = try XCTUnwrap(Float(field))
                    XCTAssertEqual(value, expected, accuracy: 0.00005, context)
                    XCTAssertEqual(Int((100*(1-value)).rounded()), Int((100*(1-expected)).rounded()), context)
                }
            }
        }
    }
}
