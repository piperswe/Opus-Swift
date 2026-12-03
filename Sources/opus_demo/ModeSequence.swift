// Frame schedules from the mode tests in src/opus_demo.c. The reference
// expresses these sizes directly in samples.
import Opus

struct ModeSetting {
    let mode: OpusMode, bandwidth: OpusBandwidth, size: Int, channels: Int

    static func schedule(_ option: String) -> [ModeSetting]? {
        let mode: OpusMode, sizes: [Int], bands: [OpusBandwidth], counts: [Int]
        switch option {
        case "-silk8k_test", "-silk12k_test", "-silk16k_test":
            mode = .silk; sizes = [2880,1920,960,480]; counts = [1,2]
            bands = [option == "-silk8k_test" ? .narrow : (option == "-silk12k_test" ? .medium : .wide)]
        case "-hybrid24k_test", "-hybrid48k_test":
            mode = .hybrid; sizes = [960,480]; counts = [1,2]
            bands = [option == "-hybrid24k_test" ? .superwide : .full]
        case "-celt_test":
            mode = .celt; sizes = [960,480,240,120]; counts = [1,2]; bands = [.full,.superwide,.wide,.narrow]
        case "-celt_hq_test":
            mode = .celt; sizes = [960,480,240,120]; counts = [2]; bands = [.full]
        default: return nil
        }
        return counts.flatMap { ch in sizes.flatMap { n in bands.map { .init(mode: mode,bandwidth: $0,size: n,channels: ch) } } }
    }
}
