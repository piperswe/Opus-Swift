// From silk/control_audio_bandwidth.c, LP_variable_cutoff.c and biquad_alt.c.
// Copyright 2006-2011, Skype Limited. See LICENSE.
struct SILKBandwidthTransition: Sendable {
    private static let taps = [
        [250767114,501534038,250767114,506393414,239854379],
        [209867381,419732057,209867381,411067935,169683996],
        [170987846,341967853,170987846,306733530,116694253],
        [131531482,263046905,131531482,185807084,77959395],
        [89306658,178584282,89306658,35497197,57401098],
    ]
    var position = 0, direction = 0
    var memory = [0,0]

    mutating func configure(current: Int, desired: Int, minimum: Int, maximum: Int,
                            allowed: Bool, commit: Bool) -> (rate: Int, ready: Bool) {
        guard current != 0 else { return (min(maximum,desired),false) }
        guard (minimum...maximum).contains(current) else { return (maximum,false) }
        if position >= 256 { direction = 0 }
        guard allowed || commit else { return (current,false) }
        if current > desired {
            if direction == 0 { position = 256; memory = [0,0] }
            if commit { direction = 0; return (current == 16 ? 12 : 8,false) }
            if position == 0 { return (current,true) }
            direction = -2
        } else if current < desired {
            if commit {
                position = 0; memory = [0,0]; direction = 1
                return (current == 8 ? 12 : 16,false)
            }
            if direction == 0 { return (current,true) }
            direction = 1
        } else if direction < 0 { direction = 1 }
        return (current,false)
    }

    mutating func filter(_ samples: [Int]) -> [Int] {
        guard direction != 0 else { return samples }
        let fraction = (256-position)*1024, index = fraction >> 16, part = fraction & 65535
        let taps = zip(Self.taps[index],Self.taps[min(4,index+1)]).map { $0+((($1-$0)*part) >> 16) }
        position = min(256,max(0,position+direction))
        let a = -taps[3], b = -taps[4]
        return samples.map { x in
            let y = (memory[0]+((taps[0]*x) >> 16)) << 2
            memory[0] = memory[1]+((((y*(a & 16383)) >> 16)+8192) >> 14)
                + ((y*(a >> 14)) >> 16) + ((taps[1]*x) >> 16)
            memory[1] = ((((y*(b & 16383)) >> 16)+8192) >> 14)
                + ((y*(b >> 14)) >> 16) + ((taps[2]*x) >> 16)
            return Int(Int16(clamping: (y+16383) >> 14))
        }
    }
}
