// Usage text and option diagnostics from src/opus_demo.c.
import Foundation

struct DemoError: Error, CustomStringConvertible {
    var description: String
    init(_ message: String) { description = message }
}

enum DemoArguments {
    static var usage: String {
        let program = CommandLine.arguments[0]
        var text = """
        Usage: \(program) [-e] <application> <sampling rate (Hz)> <channels (1/2)> <bits per second>  [options] <input> <output>
               \(program) -d <sampling rate (Hz)> <channels (1/2)> [options] <input> <output>

        application: voip | audio | restricted-lowdelay
        options:
        -e                   : only runs the encoder (output the bit-stream)
        -d                   : only runs the decoder (reads the bit-stream as input)
        -cbr                 : enable constant bitrate; default: variable bitrate
        -cvbr                : enable constrained variable bitrate; default: unconstrained
        -delayed-decision    : use look-ahead for speech/music detection (experts only); default: disabled
        -bandwidth <NB|MB|WB|SWB|FB> : audio bandwidth (from narrowband to fullband); default: sampling rate
        -framesize <2.5|5|10|20|40|60|80|100|120> : frame size in ms; default: 20\u{20}
        -max_payload <bytes> : maximum payload size in bytes, default: 1024
        -complexity <comp>   : encoder complexity, 0 (lowest) ... 10 (highest); default: 10
        -dec_complexity <comp> : decoder complexity, 0 (lowest) ... 10 (highest); default: 0
        -inbandfec           : enable SILK inband FEC
        -forcemono           : force mono encoding, even for stereo input
        -dtx                 : enable SILK DTX
        -loss <perc>         : optimize for loss percentage and simulate packet loss, in percent (0-100); default: 0
        """
        #if LossGen
        text += "\n-sim_loss <perc>     : simulate realistic (bursty) packet loss from percentage, using generative model"
        #endif
        return text + "\n" + """
        -lossfile <file>     : simulate packet loss, reading loss from file
        -dred <frames>       : add Deep REDundancy (in units of 10-ms frames)
        """
    }

    static func unknown(_ key: String) -> DemoError {
        print("Error: unrecognized setting: \(key)\n")
        return DemoError(usage)
    }

    static func validate(rate: Int, channels: Int) throws {
        guard [8000,12000,16000,24000,48000].contains(rate) else {
            throw DemoError("Supported sampling rates are 8000, 12000, 16000, 24000 and 48000.")
        }
        guard (1...2).contains(channels) else { throw DemoError("Opus_demo supports only 1 or 2 channels.") }
    }
}
