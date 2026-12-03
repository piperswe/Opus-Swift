// Reporting for the raw packet and PCM loops in libopus 1.5.2, src/opus_demo.c.
import Foundation

func report(_ line: String) {
    FileHandle.standardError.write(Data((line+"\n").utf8))
}

struct BitrateStatistics {
    let sampleRate: Int
    let skipFirst: Bool
    private var count = 0, totalSamples = 0
    private var bits: Double = 0, squaredBits: Double = 0, maximum: Double = 0
    private var activeBits: Double = 0, activeFrames = 0

    init(sampleRate: Int, inBandFEC: Bool) {
        self.sampleRate = sampleRate
        skipFirst = inBandFEC
    }

    mutating func record(bytes: Int, samples: Int, active: Bool = false) {
        let size = Double(8*bytes)
        if count > 0 || !skipFirst {
            bits += size
            maximum = max(maximum,size)
            squaredBits += size*size
            if active { activeBits += size; activeFrames += 1 }
        }
        totalSamples += samples
        count += 1
    }

    func finish(encoderFrameSize: Int? = nil) {
        let frames = count-(skipFirst ? 1 : 0)
        let frameSize = encoderFrameSize ?? (count == 0 ? 0 : totalSamples/count)
        guard frames > 0, totalSamples > 0, frameSize > 0 else {
            report("bitrate statistics are undefined")
            return
        }
        let scale = 0.001*Double(sampleRate)
        report(String(format: "average bitrate:             %7.3f kb/s",scale*bits/Double(totalSamples)))
        report(String(format: "maximum bitrate:             %7.3f kb/s",scale*maximum/Double(frameSize)))
        if encoderFrameSize != nil {
            report(String(format: "active bitrate:              %7.3f kb/s",scale*activeBits/(1e-15+Double(frameSize)*Double(activeFrames))))
        }
        let variance = max(0,squaredBits/Double(frames)-bits*bits/(Double(frames)*Double(frames)))
        report(String(format: "bitrate standard deviation:  %7.3f kb/s",scale*sqrt(variance)/Double(frameSize)))
    }
}
