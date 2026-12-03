# Opus for Swift

This package implements a floating-point Opus decoder and encoder in Swift. It reads and writes Opus packets, interleaved PCM, and the length-prefixed packet files used by the libopus demo. The SwiftPM library has no package dependencies and builds offline with Swift 6.1 or newer.

Full verification of the current release candidate is in progress. All 821,261 packets and final entropy ranges in the expanded default and DRED encoder corpora match the scalar release on macOS arm64 and pinned Linux x86-64. The default decoder has passed all 12 RFC 8251 vectors in mono and stereo at 8, 12, 16, 24 and 48 kHz, with the final entropy ranges checked, on macOS arm64 and Linux x86-64. The encoder matches all 48 packets and final entropy ranges on the deterministic 48 kHz stereo VBR corpus, including transitions through SILK, hybrid, CELT and back to SILK. Three stereo CBR corpora cover 20 kbit/s VoIP, 32 kbit/s audio and 96 kbit/s restricted low delay, with all 147 packets and ranges matching the scalar release. The constrained-VBR comparison checks another 147 packets at the same rates. The same three settings match across 282 packets with delayed decisions. A 480-packet surround corpus covers 3–8 channels, four frame durations, CBR and VBR. Separate 16 kHz wideband noise and periodic-signal corpora match across 384 SILK packets covering mono and stereo, VBR and CBR, and complexities 0 and 10. Two 192-packet corpora exercise in-band FEC at 25% expected loss, including midstream changes from 20 through 120 ms. Separate long-duration demo comparisons cover 2,824 packets across all three applications. The fixed-point CELT encoder matches all 19,512 packets and entropy ranges in the 48 kHz scalar comparison on macOS and Linux. At 48 kHz the fixed-point decoder also reproduces the release PCM sample for sample in 32 CELT packet-loss scenarios on macOS and Linux.

The fixed-point SILK encoder reproduces all 768 packets and final ranges in the 16 kHz forced-speech corpus on macOS and Linux, including mono and stereo, in-band FEC and changing packet durations. Independent fixtures cover pitch analysis, long-term prediction, Burg spectral analysis, and noise shaping. The fixed-point encoder also matches all 48 forced mode transitions and 12,144 VoIP packets and final ranges on macOS and Linux across four API rates, mono and stereo, three complexities, CBR and VBR. The fixed-point surround encoder reproduces all bytes and final ranges in 480 packets for layouts with three through eight channels.

## Milestones

### Acceptance checklist

- [x] Match the 8 kHz mono floating-point custom-mode packets and require exact packet and final-range comparisons for all 300 packets across ten custom modes in each arithmetic configuration. [0cebc18](https://github.com/piperswe/Opus-Swift/commit/0cebc184f7b74a53ed61ca6bb7121ad69feee373)
- [x] Match the minimum two-byte custom packet and compare 300 successive capacity changes per arithmetic configuration against the release. [fec9ae8](https://github.com/piperswe/Opus-Swift/commit/fec9ae8baf34580532b2ae76f7ae6701afa017a7)
- [x] Expose caller-provided custom-mode packet and PCM buffers and verify both sample types, sliced input, short output, retry, and packet loss. [8e2a88b](https://github.com/piperswe/Opus-Swift/commit/8e2a88ba6d3f4812b99685b8588141ea5f64bc9d)
- [x] Verify 480 surround packets, 240 projection packets, 300 custom packets, 960 custom-control packets, custom demo loopbacks and 42 repacketizer CLI cases in each arithmetic configuration on pinned Linux x86-64 ([tested revision](https://github.com/piperswe/Opus-Swift/commit/0cebc18)).
- [x] Preserve both input channels through CELT analysis when encoding mono, and reproduce all 61 packets and final ranges through the stereo-to-mono-to-stereo transition in both arithmetic configurations. [ccff6a5](https://github.com/piperswe/Opus-Swift/commit/ccff6a5775df5e68654e3398992ef7f7ef99859e)
- [x] Replay the upstream randomized CELT and SILK primitive tests with the host random sequence, including fixed-point transform accuracy and both 409,600-stream entropy loops. [bae2b69](https://github.com/piperswe/Opus-Swift/commit/bae2b6985adc2795ce108f54269840bad94049e5)
- [x] Replay the 100-million-packet upstream extension loop and check the rectangular projection input matrix and feature-specific decoder and encoder controls. [999ae81](https://github.com/piperswe/Opus-Swift/commit/999ae81ab0115ddd40894e4cdfc96fc24f4ea6f0)
- [x] Run the full verification command end to end on the December 3 baseline. At `999ae81`, it passed all 480 decoder-vector comparisons across macOS arm64 and Linux x86-64, both arithmetic configurations, and 5,000,000 training frames in each of three modes on each host. [Verification command at the tested revision](https://github.com/piperswe/Opus-Swift/blob/999ae81ab0115ddd40894e4cdfc96fc24f4ea6f0/Tests/Reference/verify.sh)
- [x] Run all 128 release tests with fixed-point, custom modes and every neural trait together on macOS arm64 and pinned Linux x86-64. The Linux build also links the combined `OpusC` library. [Reference configuration notes](Tests/Reference/COVERAGE.md#fixed-point-and-neural-reference-configurations)
- [x] Preserve unknown voice activity in the DRED encoder. A 16 kHz mono reference stream produces 12 packets without redundancy at complexity 0, then recovers the same redundancy durations as Opus 1.5.2 after switching to complexity 10. [Swift regression test](Tests/OpusTests/DREDTests.swift)
- [x] Allow SILK to switch bandwidth when the bitrate leaves no room for redundant CELT audio. All 220 stereo packets match in floating- and fixed-point builds, including the first narrowband packet at frame 137. [Reference client](Tests/Reference/speech-corpus.c)
- [x] Match the DRED analysis input for long stereo frames. All 120 redundancy payloads from alternating 40 and 60 ms frames match the release across five sample rates and both channel counts. [Reference fixture](Tests/Reference/dred-encoder-fixture.c)
- [x] Preserve DRED encoder history when its duration is set to zero and restored. All 48 packets and final ranges match the release through both pause and resume, including a live C state copy while DRED is disabled. [Reference client](Tests/Reference/dred-duration.c)
- [x] Clear the DRED duration and recurrent history when resetting a live encoder. The 64-packet C-client fixture checks reset on caller-owned storage and re-enables DRED eight packets later. [Reference client](Tests/Reference/dred-duration.c)
- [x] Replay all 200 seed-42 encoder configurations from the standalone upstream settings loop in both default and DRED builds. Full tests verify each configuration against a fingerprint captured from C. [Fixture generation and coverage](Tests/Reference/COVERAGE.md#top-level-api-and-feature-cases)
- [x] Regenerate identical settings fixtures on macOS arm64 and pinned Linux x86-64, including recovery decisions for all 200 DRED configurations. [Scalar reference driver](Tests/Reference/encoder-settings.py)
- [x] Advance CELT encoder history through silent frames. All 7,686 packets and final ranges in the first three DRED settings match, including the previously differing packet at sample 5960. A separate 300-packet silence-to-noise corpus matches in both arithmetic configurations. [Reference coverage](Tests/Reference/COVERAGE.md#top-level-api-and-feature-cases)
- [x] Honor the reduced-dependency control in SILK and preserve the previous CELT prediction setting in transition redundancy. All 11,102 packets and final ranges from the first five DRED settings match. A separate 192-packet speech corpus checks the control in each arithmetic configuration. [Reference coverage](Tests/Reference/COVERAGE.md#top-level-api-and-feature-cases)
- [x] Compare every packet and final range across all 200 expanded DRED settings. On macOS arm64, 370,802 of 399,055 records match the scalar release, including all records in 147 configurations. [Reproduction command and results](Tests/Reference/COVERAGE.md#expanded-encoder-packet-comparison)
- [x] Apply the CELT per-channel bitrate limit and prefill SILK for each internal frame when switching from CELT to a long speech packet. All 131,824 records in the first 46 expanded DRED configurations match the scalar release. A separate 96-packet test checks 2.5 ms CELT transitions to 80, 100 and 120 ms SILK in both arithmetic configurations. [Reference coverage](Tests/Reference/COVERAGE.md#expanded-encoder-packet-comparison)
- [x] Use the detected signal bandwidth in CELT bit allocation and carry the coded stereo intensity into the next frame. On macOS arm64, 399,047 of 399,055 expanded DRED records match the scalar release. A 61-packet mono/stereo transition matches in both arithmetic configurations. [Reference results](Tests/Reference/COVERAGE.md#expanded-encoder-packet-comparison)
- [x] Apply the SILK prefill fade to the CELT transition history and clear predictor energy for bands omitted from a packet. All expanded DRED frames match in configurations 50 and 136. A separate 32-packet bandwidth change matches both scalar arithmetic builds. [Reference results](Tests/Reference/COVERAGE.md#expanded-encoder-packet-comparison)
- [x] Match all 399,055 packets and final entropy ranges in all 200 expanded DRED configurations against the scalar release on macOS arm64 and pinned Linux x86-64. A separate 80-packet SILK rate-change fixture passes in both arithmetic builds. [Reference results](Tests/Reference/COVERAGE.md#expanded-encoder-packet-comparison)
- [x] Match all 422,206 packets and entropy ranges in the 200 expanded default-build settings on macOS arm64 and pinned Linux x86-64. SILK clears pending forward error correction after a prediction reset, and CELT matches the release rounding at fine-energy boundaries. [Reference comparison](Tests/Reference/COVERAGE.md#expanded-encoder-packet-comparison)
- [x] Map all 16 upstream test programs and all seven encoder regression cases to their Swift counterparts. [Case-level coverage map](Tests/Reference/COVERAGE.md#upstream-cases)
- [x] Replay the seed-42 decoder test in upstream order across all ten decoders. Full tests check the selected modes, decoder indices, final-range checksums and packet lengths against the default and neural reference runs. [Decoder case mapping](Tests/Reference/COVERAGE.md#top-level-api-and-feature-cases)
- [x] Replay the upstream encoder’s no-fuzz sequence with one PCM buffer and continuous encoder, decoder and random-generator state. Swift matches the C checkpoints after music generation, forced modes, dual mono and all 9,616 frame-size transitions. [Encoder test mapping](Tests/Reference/COVERAGE.md#upstream-cases)
- [x] Replay the seed-42 encoder program with payload bit errors, all 9,704 frame-size changes and the following 200 control configurations in upstream order. Default, fixed-point, DRED and combined-feature Swift runs pass. The floating-point DRED run also matches the recovery draw counts for every configuration. [Case mapping and fixture hashes](Tests/Reference/COVERAGE.md#top-level-api-and-feature-cases)
- [x] Accept two input differences in the Swift test suite. The padding test covers size boundaries, and the surround rate-change regression uses deterministic three-channel PCM. The pinned C suite runs both original inputs. [Case details](Tests/Reference/COVERAGE.md#upstream-cases)
- [x] Resolve the published package from GitHub into a fresh SwiftPM release client with DRED and OSCE enabled. The client encoded and decoded sixteen 20 ms mono speech packets at 16 kHz and matched every final entropy range. [Tested revision](https://github.com/piperswe/Opus-Swift/commit/2f3168d781ee6c4e2331d3046a2096cf8fd9d9f2)
- [x] Build a downstream C executable with SwiftPM using the `OpusC` product from `Native/` at `66fbe47`. On macOS arm64 and Linux x86-64, the executable loaded the dynamic library and matched the scalar release across 144 stereo packets and final ranges, including speech with DRED. The client exercised caller-owned storage, library allocation and live encoder copies. [C client](Tests/Reference/encoder-client.c)
- [x] Compile the stereo-intensity and SILK bandwidth-change fixtures with the pinned Linux Swift toolchain. All 101 default release tests pass there, including both packet comparisons. [Encoder tests](Tests/OpusTests/EncoderTests.swift)
- [x] Compile and run the floating-point neural feature suite on pinned Linux x86-64. All 115 tests pass, including the 64-packet DRED duration and reset comparison. The floating-point CI job now runs this configuration on each code change. [DRED tests](Tests/OpusTests/DREDTests.swift)
- [x] Pass both hosted Linux x86-64 conformance jobs at `66fbe47`. Each checked 120 decoder-vector cases and compared encoder packets and final entropy ranges with the pinned scalar release. The floating-point job also passed the 115-test neural configuration. [Floating-point job](https://github.com/piperswe/Opus-Swift/actions/runs/47209880075/job/144624115225) · [Fixed-point job](https://github.com/piperswe/Opus-Swift/actions/runs/47209880075/job/144624114668)
- [x] Pass the hosted Apple release tests, downstream client build, optional feature tests, and builds for the iOS, tvOS, watchOS and visionOS simulators at `66fbe47`. [Apple job](https://github.com/piperswe/Opus-Swift/actions/runs/47209880075/job/144624115079)
- [x] Match the release’s `opus_compare` arguments, file diagnostics and piped PCM handling. All 16 CLI cases and 30 quality-score comparisons pass on macOS arm64 and pinned Linux x86-64. [Reference comparison](Tests/Reference/check-compare.py)
- [x] Match multistream and projection recovery for short FEC buffers and oversized PCM buffers. The C client copies live decoders, destroys the originals and checks both PCM types at all five sample rates. [Reference client](Tests/Reference/multistream-client.c)
- [x] Verify all six public C headers against the release archive and all four offline neural model files against regenerated weights. [Resource sizes and checksums](Tests/Reference/COVERAGE.md#bundled-release-assets)
- [x] Preserve output symlinks, hard links and named pipes in `fargan_demo` and `dump_data`. All six inference modes produce the same bytes from piped input as from a regular file. [Speech tool file tests](Tests/Reference/check-speech-files.py)
- [ ] Run the complete acceptance command on the release candidate, including macOS and Linux, all 120 decoder-vector cases per arithmetic configuration, simulator builds, the downstream client, C callers, feature configurations and CLI comparisons.

### Published milestones

Each checked item links to the commit that introduced it. The reference fixtures and platform results are documented in the [verification coverage map](Tests/Reference/COVERAGE.md).

<details>
<summary>Package, reference build, decoder and encoder foundations</summary>

- [x] Port Opus 1.5.2 decoding, encoding, tools and reference checks to Swift. [2fd41f4](https://github.com/piperswe/Opus-Swift/commit/2fd41f4c96cd4bf2caee78ade508ccb9d46d0e76)
- [x] Exercise encoder mode transitions and multistream controls in Swift. [f58a8b1](https://github.com/piperswe/Opus-Swift/commit/f58a8b19c7f194e22a9d277f0b0feb25a644f249)
- [x] Match SILK encoder resampling at all fifteen rate pairs. [48a2372](https://github.com/piperswe/Opus-Swift/commit/48a23722d6359ce3d667dad3578d10dba1ae569f)
- [x] Port the SILK voice activity detector and verify scalar analysis outputs. [b9e5d79](https://github.com/piperswe/Opus-Swift/commit/b9e5d790992617e3efd89dd89a0ad4abb73d3f82)
- [x] Match reference Opus packets and errors for one- and two-byte buffers. [4383f97](https://github.com/piperswe/Opus-Swift/commit/4383f973ed0c31af9a8c5984f0954d3b06c99224)
- [x] Port all seven upstream encoder regression scenarios to XCTest. [19073a8](https://github.com/piperswe/Opus-Swift/commit/19073a80991e6a113b2addbe26a5a6618b882283)
- [x] Match the scalar CELT encoder on the 96 kbit/s stereo corpus. [e4fccee](https://github.com/piperswe/Opus-Swift/commit/e4fcceec8de60b6179385fbf0f59749a965f102b)
- [x] Port SILK Burg analysis and its two-stage spectral quantizer. [42b4b7c](https://github.com/piperswe/Opus-Swift/commit/42b4b7cf9f18ecefac987be7feb55d2fddc9eec8)
- [x] Port encoder rate thresholds, channel decisions and hybrid bit allocation. [a6e9034](https://github.com/piperswe/Opus-Swift/commit/a6e9034a07327036baea04c470439c8e317ab9cf)
- [x] Port the streaming tonality and recurrent speech/music classifier. [4c1ab34](https://github.com/piperswe/Opus-Swift/commit/4c1ab3484f98a007bbdd3127c8c0659c1e60a29e)
- [x] Require real SILK, hybrid and CELT frames in the cross-decoding corpus. [b14ba42](https://github.com/piperswe/Opus-Swift/commit/b14ba420de964c828da124e2206361e3e4dc5653)

</details>

<details>
<summary>SILK, hybrid, CELT and mode-transition parity</summary>

- [x] Encode five-millisecond CELT redundancy in both mode-switch directions. [7c36270](https://github.com/piperswe/Opus-Swift/commit/7c36270ee8798bff35549fc08a6c8230303367b1)
- [x] Match SILK mid-side prediction, width taper and stereo bitrate distribution. [fc50375](https://github.com/piperswe/Opus-Swift/commit/fc50375cc0a20d3b9ad1bf2f9021b856c2c1f5c3)
- [x] Port the full upstream packet layout sweeps to Swift. [36cb761](https://github.com/piperswe/Opus-Swift/commit/36cb7614b23078f2502142b38be034f49536dbc8)
- [x] Align SILK input history and quantizer seeds with the release encoder. [d945c5e](https://github.com/piperswe/Opus-Swift/commit/d945c5e9fc7f480c2a023ffa41c30fa51a2ad71d)
- [x] Whiten the SILK pitch signal and encode its noise quantization offset. [bae1e11](https://github.com/piperswe/Opus-Swift/commit/bae1e1129aaf2fb26526d4c47fcc0e3d730d2142)
- [x] Weight SILK prediction and quantize gains per five-millisecond subframe. [6862b7f](https://github.com/piperswe/Opus-Swift/commit/6862b7f842ea58c8a9acc1bb0afd0918274f3de8)
- [x] Verify a single source snapshot and compare the default Linux encoder. [0f3be88](https://github.com/piperswe/Opus-Swift/commit/0f3be88442a16832f02eebe3577bdfacdeeac529)
- [x] Select and encode SILK spectral interpolation across frame halves. [5920b9c](https://github.com/piperswe/Opus-Swift/commit/5920b9ccfa7621eeb8ba0552241b07bc30adf86f)
- [x] Port unvoiced SILK noise shaping and delayed-decision pulse quantization. [4697121](https://github.com/piperswe/Opus-Swift/commit/4697121bdbce7beebbe60d42fdc93c0346429065)
- [x] Fit SILK gains to packet budgets and reproduce the wideband noise corpus. [3437e3e](https://github.com/piperswe/Opus-Swift/commit/3437e3ebfe68b459e32872736ab3f39473a1ce6c)
- [x] Apply release high-band gain and stereo fades to CELT encoder input. [f4ff4ba](https://github.com/piperswe/Opus-Swift/commit/f4ff4ba255643d3de28fe7eb774e359aca128dc6)
- [x] Port and verify the three-stage SILK pitch and voicing search. [8b8e8fa](https://github.com/piperswe/Opus-Swift/commit/8b8e8fafcc1e7e70639cc26f7a5b62e63f2b65a5)
- [x] Port long-term predictor analysis and five-tap codebook quantization. [1cb8fc6](https://github.com/piperswe/Opus-Swift/commit/1cb8fc6a3e522bb49c22c31e539234ab9b8866b3)
- [x] Encode voiced SILK frames with pitch prediction and harmonic noise shaping. [62663e3](https://github.com/piperswe/Opus-Swift/commit/62663e33286278b7b9499c9d050a3e24810df4d5)
- [x] Match hybrid high-band allocation and 32 kbit/s audio packets. [871f284](https://github.com/piperswe/Opus-Swift/commit/871f28489ca51e8295e4b59926e5958a533e2764)
- [x] Match adaptive VoIP filtering and prefill CELT across mode changes. [9a349c7](https://github.com/piperswe/Opus-Swift/commit/9a349c7cf96919a0e3e149bd90c2324b33baee1f)
- [x] Warm SILK analysis on CELT return and encode transition redundancy intra. [a4507fd](https://github.com/piperswe/Opus-Swift/commit/a4507fd5fd86a41f89a6055e98142b10078c54ab)
- [x] Match scalar CELT VBR and all mode-transition packets. [908a15f](https://github.com/piperswe/Opus-Swift/commit/908a15fd89b2a699373077677dc36d09c8c3b59d)

</details>

<details>
<summary>Multistream, neural features, public APIs and verification tools</summary>

- [x] Port opus_demo neural packet loss simulation and verify trace parity. [b4003ce](https://github.com/piperswe/Opus-Swift/commit/b4003ce1ae221a9a1962e6fdf29f11397a0625ea)
- [x] Analyze upcoming PCM for expert frame durations and delayed decisions. [22f8223](https://github.com/piperswe/Opus-Swift/commit/22f8223089fe7fcc6a587b1a6e4a9f803aa06ab6)
- [x] Port public API and repacketizer sweeps and expose multichannel buffers. [09a935b](https://github.com/piperswe/Opus-Swift/commit/09a935b175648401a79dd27755cf08e3dd671bc6)
- [x] Encode SILK low-bitrate redundancy and preserve it across state copies. [2d4081b](https://github.com/piperswe/Opus-Swift/commit/2d4081b0fad3edf7d81b0dd20ad7473e49e27847)
- [x] Run the full verification driver from its pinned source snapshot. [bfc175c](https://github.com/piperswe/Opus-Swift/commit/bfc175cf2d190c1ee2ee6bd6cccb0ec87307653d)
- [x] Apply surround masking, multistream rate controls and LFE allocation. [c42641f](https://github.com/piperswe/Opus-Swift/commit/c42641f93a8cf39175ce94eed760bee3ade9fa99)
- [x] Match scalar CELT transforms, comb filters and stereo angle decisions. [3e20143](https://github.com/piperswe/Opus-Swift/commit/3e20143031e82fc76af92bb7fbf8d50c53348979)
- [x] Port generalized and SILK discontinuous transmission decisions. [2095a99](https://github.com/piperswe/Opus-Swift/commit/2095a9927e19b01dfee40759cea4ce2e832f6ba7)
- [x] Match long CELT packet budgets and preserve the input overlap peak. [ffae727](https://github.com/piperswe/Opus-Swift/commit/ffae727acb2117b491b5f614a6529bb5e2c6632c)
- [x] Encode long SILK and hybrid packets with conditional prediction and bandwidth transitions. [c959d2a](https://github.com/piperswe/Opus-Swift/commit/c959d2a0bf19e59f01aa4b63a54621c6505f7aeb)
- [x] Disambiguate SILK state serialization for the Swift 6.1 toolchain. [df81641](https://github.com/piperswe/Opus-Swift/commit/df81641981e92a41534be73fa33cb95cfc76a33b)
- [x] Allocate DRED bitrate per packet and match redundancy through hybrid transitions. [276687b](https://github.com/piperswe/Opus-Swift/commit/276687bf67b40e3862285f759ab0f81ffc8ea258)
- [x] Port fixed-point encoder input filters and honor signalled SILK bandwidth in redundancy. [19b2dcb](https://github.com/piperswe/Opus-Swift/commit/19b2dcbf2ddc4227410adcd6fdf2e778f2386a45)
- [x] Match opus_demo bitrate reports, loss statistics and fixed-point version strings. [62b1269](https://github.com/piperswe/Opus-Swift/commit/62b1269526be043fe1fe796c4b898840a714c3e4)
- [x] Port fixed-point CELT comb filters and analysis and synthesis emphasis. [fbc2603](https://github.com/piperswe/Opus-Swift/commit/fbc260363b8e8e55d03e0f34d008aedc33cd5b13)
- [x] Match fixed-point CELT short-block reconstruction and verify the custom-mode C ABI. [f063d28](https://github.com/piperswe/Opus-Swift/commit/f063d282a94ee37c92dd9b253929fb26dedced3f)
- [x] Replay dump_data training with seeded gain, noise, features and delayed PCM comparisons. [07aff4b](https://github.com/piperswe/Opus-Swift/commit/07aff4b84b450d189d40690ab618ad44b4c380be)
- [x] Cover the upstream control round trips and multistream buffer cases in Swift. [5b35fed](https://github.com/piperswe/Opus-Swift/commit/5b35fede4f8b4200a3ad18e08c949b5dd1fb6487)
- [x] Port fixed-point encoder band energies, normalization and coarse quantization. [14037f9](https://github.com/piperswe/Opus-Swift/commit/14037f956c98c578b89d5c63683b0c52b073934a)
- [x] Stage verification sources inside Linux before SwiftPM copies model resources. [581e8c4](https://github.com/piperswe/Opus-Swift/commit/581e8c455cd9fbaca4f7ff638f49ef16dfce7711)
- [x] Match opus_demo argument diagnostics, decoder exits and final range handling. [baa6243](https://github.com/piperswe/Opus-Swift/commit/baa62430f193ec9d4bc83e20913430ab92ec6f02)

</details>

<details>
<summary>Fixed-point CELT, SILK and packet-loss concealment</summary>

- [x] Port fixed-point CELT transient masking and encoder boost estimation. [21acc5a](https://github.com/piperswe/Opus-Swift/commit/21acc5a1210c8f8134e9b2dfe478db3c14d2472b)
- [x] Stream opus_demo packet records and PCM windows through files and pipes. [7989008](https://github.com/piperswe/Opus-Swift/commit/7989008f56ad4029027362d26e1e8943c0695e81)
- [x] Use upstream fixed-point Haar and L1 costs for CELT time-frequency selection. [e290119](https://github.com/piperswe/Opus-Swift/commit/e290119c2aa4d838988b0c062c6f9ef29a111e41)
- [x] Match fixed-point CELT dynamic allocation, spectral masking and boost caps. [93d7f37](https://github.com/piperswe/Opus-Swift/commit/93d7f37cd0f8445512287e1076cf350138cb99d6)
- [x] Match fixed-point CELT bitrate targets and constrained VBR reservoir updates. [5355791](https://github.com/piperswe/Opus-Swift/commit/5355791bd90d11a1124f1fc23c4ccbcc91f19332)
- [x] Port fixed-point CELT stereo selection, allocation trim and spreading decisions. [ceefc5f](https://github.com/piperswe/Opus-Swift/commit/ceefc5fe580747fcd4acfce0b4a8ed10116be877)
- [x] Implement fixed-point CELT pyramid pulse search and split-angle quantization. [9ae3921](https://github.com/piperswe/Opus-Swift/commit/9ae39218449173d283ef4a6aab24db57ac41235c)
- [x] Replay custom packets from seekable storage in the cross-decoder test. [b5917f1](https://github.com/piperswe/Opus-Swift/commit/b5917f1fadb05b094dc1c4519332c564b3ea08f4)
- [x] Match fixed CELT stereo mixing and verify 1592 complete encoder packets. [8a1899f](https://github.com/piperswe/Opus-Swift/commit/8a1899f43e9e181fcda948f2897605d8c7de76d4)
- [x] Port scalar fixed-point CELT pitch search, LPC whitening and octave correction. [62745ff](https://github.com/piperswe/Opus-Swift/commit/62745ff6436e49127452d70da72242d94c6bf874)
- [x] Keep Q12 encoder history and transform inputs exact across all CELT rate modes. [5c3e7f8](https://github.com/piperswe/Opus-Swift/commit/5c3e7f87502f9afad04eed200abc931dbe469e30)
- [x] Preserve fixed decoder signals and reproduce CELT loss concealment sample for sample. [27b7cc4](https://github.com/piperswe/Opus-Swift/commit/27b7cc499808c0bf0b32433969a97019742a61cd)
- [x] Port fixed SILK pitch whitening and unvoiced quantizer offset. [b51ddcb](https://github.com/piperswe/Opus-Swift/commit/b51ddcb55fc4e47ff5d9545feccf9a8f5545f4af)
- [x] Match fixed SILK pitch lags, contours and voicing decisions. [effb2f0](https://github.com/piperswe/Opus-Swift/commit/effb2f05ec41de7680df3829acc027efc3d761e5)
- [x] Compute fixed-point SILK long-term predictors and loss scaling. [339df00](https://github.com/piperswe/Opus-Swift/commit/339df00434f9908f999108a136e71ec055173e2b)
- [x] Port fixed SILK Burg analysis, spectral interpolation and residual gain limiting. [f257cef](https://github.com/piperswe/Opus-Swift/commit/f257cef6dbba6cde60eee95ae116da9d856a0253)
- [x] Match fixed SILK noise shaping and mono speech packets across four rates. [b145f95](https://github.com/piperswe/Opus-Swift/commit/b145f953e9191c223605d8c28b06a1c289f9bfa2)
- [x] Use fixed-point resampling and FFT for encoder tonality analysis. [f133f76](https://github.com/piperswe/Opus-Swift/commit/f133f769ac2bca17ec74a608cca88eeae681ee7c)
- [x] Preserve fixed stereo-width history and integer mode thresholds. [d326d21](https://github.com/piperswe/Opus-Swift/commit/d326d214a667070a8596ad723e283fd9796cd38a)
- [x] Verify fixed speech, redundancy and long packets against the release. [772d4c6](https://github.com/piperswe/Opus-Swift/commit/772d4c6108f566bdcfa9dae8bdefdddf76dd9609)

</details>

<details>
<summary>Mode transitions, surround, projection, command-line tools and custom controls</summary>

- [x] Port fixed CELT gain and stereo fades across mode transitions. [fe72894](https://github.com/piperswe/Opus-Swift/commit/fe728942b09ad673191728bfc3d7909304ffba9f)
- [x] Port fixed-point surround masking and verify multistream packets. [e37da42](https://github.com/piperswe/Opus-Swift/commit/e37da428425639c55431bfc0fbce8ed11fbe6b0c)
- [x] Match projection analysis, integer mixing and CELT input clipping. [4e157a9](https://github.com/piperswe/Opus-Swift/commit/4e157a9096db938f1e6c9273b20a81867ef37800)
- [x] Match repacketizer CLI record handling, diagnostics and exit status. [3c5a85f](https://github.com/piperswe/Opus-Swift/commit/3c5a85f0e2bd4f81eff4270ad67d2e966f55934b)
- [x] Match custom CELT defaults and reference demo file behavior. [d878045](https://github.com/piperswe/Opus-Swift/commit/d878045e8c6cd8a2d68c0a936a5ad8b51f558bae)
- [x] Port custom CELT bitrate controls and preserve live state across copies. [07f84d6](https://github.com/piperswe/Opus-Swift/commit/07f84d63bc22fb1830bf07aac79c9aaa8b335fa1)

</details>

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

The [CI workflow](.github/workflows/ci.yml) runs the Linux packet and decoder-vector comparisons in both arithmetic configurations. Its Apple job runs release tests, builds a downstream client and checks the four simulator SDKs.

See [test coverage and reference provenance](Tests/Reference/COVERAGE.md) for the upstream cases, corpus generation and independent verification commands. The reference is the [Xiph Opus 1.5.2 release](https://github.com/xiph/opus/releases/tag/v1.5.2). The reference source is used for verification only. See [LICENSE](LICENSE) and the [upstream source notices](NOTICES).
