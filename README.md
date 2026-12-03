# Opus for Swift

This package implements a floating-point Opus decoder and encoder in Swift. It reads and writes Opus packets, interleaved PCM, and the length-prefixed packet files used by the libopus demo. The SwiftPM library has no package dependencies and builds offline with Swift 6.1 or newer.

The port is **incomplete**. The default decoder has passed all 12 RFC 8251 vectors in mono and stereo at 8, 12, 16, 24 and 48 kHz, with the final entropy ranges checked, on macOS arm64 and Linux x86-64. The encoder matches all 48 packets and final entropy ranges on the deterministic 48 kHz stereo VBR corpus, including transitions through SILK, hybrid, CELT and back to SILK. Three stereo CBR corpora cover 20 kbit/s VoIP, 32 kbit/s audio and 96 kbit/s restricted low delay, with all 147 packets and ranges matching the scalar release. The constrained-VBR comparison checks another 147 packets at the same rates. The same three settings match across 282 packets with delayed decisions. A 480-packet surround corpus covers 3–8 channels, four frame durations, CBR and VBR. Separate 16 kHz wideband noise and periodic-signal corpora match across 384 SILK packets covering mono and stereo, VBR and CBR, and complexities 0 and 10. Two 192-packet corpora exercise in-band FEC at 25% expected loss, including midstream changes from 20 through 120 ms. Separate long-duration demo comparisons cover 2,824 packets across all three applications. The fixed-point CELT encoder matches all 19,512 packets and entropy ranges in the 48 kHz scalar comparison on macOS and Linux. At 48 kHz the fixed-point decoder also reproduces the release PCM sample for sample in 32 CELT packet-loss scenarios on macOS.

The fixed-point SILK encoder reproduces all 768 packets and final ranges in the 16 kHz forced-speech corpus on macOS, including mono and stereo, in-band FEC and changing packet durations. Independent fixtures cover pitch analysis, long-term prediction, Burg spectral analysis, and noise shaping. The fixed-point encoder also matches all 48 forced mode transitions and 12,144 VoIP packets and final ranges on macOS across four API rates, mono and stereo, three complexities, CBR and VBR. The fixed-point surround encoder reproduces all bytes and final ranges in 480 packets for layouts with three through eight channels. Work continues on feature configurations and the remaining upstream test cases.

## Using the library

Add this package as a SwiftPM dependency and select the `Opus` library product. The encoder and decoder are value types. Keep one instance per stream and retain it across packets.

```swift
import Opus

var encoder = try OpusEncoder(sampleRate: 48000, channels: 2, bitrate: 96000)
var decoder = try OpusDecoder(sampleRate: 48000, channels: 2)

// One 20 ms frame of interleaved stereo samples.
let pcm = [Int16](repeating: 0, count: 960 * 2)
let packet = try encoder.encode(pcm)
let decoded = try decoder.decodeInt16(packet)
let rangeMatches = encoder.finalRange == decoder.finalRange
```

The single-stream codec also accepts floating-point PCM and caller-owned buffers. The decoder supports SILK, CELT, hybrid, mode transitions, packet loss concealment, and in-band FEC. To recover a missing frame, call `recoverInt16(samples:from:)` with the missing duration per channel and the following packet, then decode that packet normally. Omit the packet for loss concealment. `OpusPacket` inspects framing, durations, and redundancy. `Repacketizer` splits, merges and pads packets.

`MultistreamDecoder` uses a channel mapping supplied by the caller. `ProjectionDecoder` accepts a little-endian Q15 demixing matrix. `MultistreamEncoder` and `ProjectionEncoder` accept the application setting and expose the layout needed by their decoders. The encoder defaults to the restricted-low-delay application. Pass `application: .voice` or `.audio` to enable SILK and hybrid mode selection. The encoder accepts 2.5, 5, 10, 20, 40, 60, 80, 100 and 120 ms of PCM per packet. See `Tests/OpusTests` for examples with nonsilent input, recovery, multichannel routing and buffer slices.

## Custom modes and fixed-point arithmetic

Enable `CustomModes` to use `OpusCustomMode`, `OpusCustomEncoder` and `OpusCustomDecoder`. Both peers must agree on the mode. The compatibility tests cross-decode 15 frames at ten sample-rate and frame-size combinations from 8 to 96 kHz in mono and stereo. Enable `FixedPoint` to use integer CELT and SILK arithmetic. The tests compare the forward and inverse FFTs and MDCTs at all four standard transform sizes against the fixed-point release.

## Optional speech models

SwiftPM traits bundle their model weights for offline use. `DeepPLC` enables causal LPCNet feature prediction and FARGAN synthesis for lost speech. `DRED` and `OSCE` both enable `DeepPLC`. Set decoder complexity to 5 for neural loss concealment, 6 for LACE enhancement and 7 or above for NoLACE. The speech enhancement models operate on 20 ms wideband SILK frames. With DRED enabled, use `setRedundancyDuration(_:)` and `setExpectedLossPercent(_:)` on the encoder. Parse a received packet with `OpusRedundancy.parse`, then pass that redundancy and its sample offset to `recoverFloat` on the decoder. The Native package forwards the same traits.

```sh
swift test -c release --traits DRED,OSCE
swift build --package-path Native -c release --traits DRED,OSCE
```

## C callers and tools

The separate package in `Native/` builds the dynamic library `OpusC`. Its include directory contains the original six release headers. The implemented C entry points use Swift codec state in caller-owned or library-allocated storage, with C glue for variadic controls. The compatibility check links all 96 functions declared by those headers against the custom-mode builds and checks their version strings. Use the C client's own library to query state sizes. The C compatibility checks exercise copying live state with `memcpy`, advancing each copy, and destroying the original.

```sh
swift build -c release
swift build -c release --package-path Native
swift run -c release opus_demo -e restricted-lowdelay 48000 2 96000 -cbr input.pcm packets.bit
swift run -c release opus_demo -d 48000 2 packets.bit output.pcm
```

PCM files contain interleaved signed 16-bit little-endian samples. Demo bitstreams use two big-endian 32-bit words per packet, the byte count and the final entropy range, followed by the payload. The package also builds `opus_compare` and `repacketizer_demo`. Enable the `LossGen` trait to use `opus_demo -sim_loss PERCENT` for simulated packet loss. The speech tools are `lossgen_demo`, `fargan_demo`, `dump_data`, and `dump_weights_blob`. Enable `DeepPLC` for speech analysis and synthesis, and `OSCE` to include LACE and NoLACE weights in a dumped model. Enable `CustomModes` for `opus_custom_demo`. The main demo supports encode, decode, loopback, loss traces, and decoder complexity. The three `dump_data` training modes use the process ID as their random seed. Set `OPUS_TRAINING_SEED` to replay an augmentation sequence on the same platform. Ogg Opus containers are outside libopus.

## Verification

```sh
swift test -c release
OPUS_FULL_TESTS=1 swift test -c release
Tests/Reference/verify.sh
```

The first two commands use bundled fixtures and run offline. The second enables the long seeded loops. The last command expects macOS with Xcode simulator SDKs, Docker with Linux amd64 support, a C compiler, make, Python 3, and network access for the pinned inputs and Linux build utilities. To supply cached archives, pass the release tarball and RFC 8251 vector tarball in that order. A checksum mismatch, missing vector, encoder difference or unavailable configuration fails verification.

See [test coverage and reference provenance](Tests/Reference/COVERAGE.md) for the upstream cases, corpus generation and independent verification commands. The reference is the [Xiph Opus 1.5.2 release](https://github.com/xiph/opus/releases/tag/v1.5.2). The reference source is used for verification only. See [LICENSE](LICENSE) and the [upstream source notices](NOTICES).
