# Reference provenance and port coverage

## Baselines

`build.sh OPUS_ARCHIVE NEW_DIRECTORY [CONFIGURE_OPTIONS...]` verifies the archive SHA-256, extracts it, builds the scalar C library and tools, runs `make check SEED=42`, and emits the seed-42 corpus. It prints the compiler and machine architecture and retains the configure and test logs in the build directory. The source is the [Opus 1.5.2 release archive](https://github.com/xiph/opus/releases/download/v1.5.2/opus-1.5.2.tar.gz).

| Input or configuration | Value |
| --- | --- |
| Release SHA-256 | `65c1d2f78b9f2fb20082c38cbe47c951ad5839345876e46941612ee87f9a7ce1` |
| Pinned Linux userland | linux/amd64, Swift 6.1.3, Clang 17, container `swift@sha256:e38e277944fab5b019177455679ffc4fdb2b19dd7eecf37698e5b6c5e58a1710` |
| Scalar C flags on both hosts | `-O2 -ffp-contract=off -fno-vectorize -fno-slp-vectorize` |
| Configure | `--disable-asm --disable-intrinsics --disable-rtcd --disable-shared`, plus `--disable-dependency-tracking` on Linux |
| macOS arm64 baseline at `77e8324` | LLVM Clang 23.1.6 targeting `arm64-apple-darwin27.3.0`, Apple Swift 6.4.4, Xcode 27.3 (27C5035i) |
| Optional C baseline | DRED, DeepPLC, OSCE, custom modes enabled |
| Vector archive | [RFC 8251 updated vectors](https://www.ietf.org/proceedings/98/slides/materials-98-codec-opus-newvectors-00.tar.gz), SHA-256 `6b26a22f9ba87b2b836906a9bb7afec5f8e54d49553b1200382520ee6fedfa55` |
| Vector members | All 36 member SHA-1 values are in `rfc8251.sha1`. Each bitstream has two accepted reference PCM files. |

The pinned C baseline passed 15 default programs on Linux and macOS. The optional C build passed all 16 programs on both platforms. These results establish reference behavior. The table below describes Swift coverage separately.

`corpus.c` writes 48 stereo frames at 48 kHz, 20 ms each. It uses a seeded linear congruential generator and sawtooth signal. In groups of 12 packets it requests SILK, hybrid, CELT and SILK at 20, 32, 96 and 24 kbit/s. On the pinned Linux build, PCM SHA-256 is `c1eeef70f0c9198bace2a40fd16e374ea002ecba636c37be8e56a3f6f61299b0` and the packet stream SHA-256 is `4071d1cc82bb5c0a9b2907e6024b6ad5583cc265ee44f916bcf215fc74a2683b`. The latter is bundled as `transitions.bit`. With automatic bandwidth the reference actually emits hybrid and CELT in this stream. Its companion `reference.pcm` contains every 48th interleaved stereo frame from a reference decode, SHA-256 `9e8429f2e1aabdd3323d927d1f129f5dac18a3131103f2bc491d03d85fb8b064`.

With `--mode-bandwidths`, the same generator explicitly selects wideband for SILK and fullband for hybrid and CELT. The reference signals SILK in frames 0–11, hybrid in 12–24, CELT in 25–35, and SILK in 36–47. Its stream is bundled as `forced-modes.bit`, SHA-256 `56dc5c2b1e0f7dc59e842ec866c712928d48d6bd69f8556363768c0cb2aab395`. `cross-decode.sh` runs both encoders and decodes each bitstream through both implementations with entropy-range and PCM comparisons. The strict encoder comparison checks the signalled modes as well as bytes and ranges.

`lowdelay-cbr.bit` contains the 49 records produced by the scalar release demo from the same PCM at 96 kbit/s stereo, restricted low delay, 20 ms and CBR, including its flush frame. Its SHA-256 is `e3c2c731ea72edb7bd19e032afd8740fabfed0fa51ae9d0b6a3513945073e780`. `testLowDelayCorpusAgainstReference` checks each packet and final entropy range offline. Both the macOS arm64 and pinned Linux x86-64 Swift encoders reproduce the file. The same scalar release demo generates `audio-cbr.bit` at 32 kbit/s stereo CBR in the audio application. `testHybridAudioCorpusAgainstReference` checks all 49 packets, including its hybrid-to-CELT transition. The scalar release also generates `voip-cbr.bit` for 20 kbit/s stereo CBR in the VoIP application. `testVoiceCorpusAgainstReference` compares its 49 packets and final ranges, including the flush frame.

`fec.c` uses the 16 kHz mono reference voice encoder at 24 kbit/s, 25% expected packet loss, and deterministic integer input. It selects three consecutive packets ending in a verified LBRR-bearing packet and uses that packet to recover the middle one. The bundled outputs are `fec.bit` (SHA-256 `1819433691134ad4b7f064c456359a576fae45c56160aee4f71aac09e112cb70`) and `fec.pcm` (SHA-256 `f5c5feb266b61ff38dc5cc673452bb9b4389a674f4f3b4b12bcf251a2a420e6b`).

`speech-corpus.c --fec` replays the periodic speech corpus at 25% expected loss and checks that a live encoder copy retains the pending redundancy on every frame. `testInBandRedundancyAgainstScalarReference` compares packet bytes and final entropy ranges for all 192 frames. The SHA-256 of `redundant-speech.bit` is `f1fd5c9b7720250168af9c345f1e43ba47c24867080305a8c06030a99001fc80`.

`dtx.c` checks the public DTX flag, packet suppression, zero entropy range on suppressed packets and independent copies of live state. The 2,400 decisions cover 10 and 20 ms frames, mono and stereo, 8, 16 and 48 kHz, and complexities 0 and 10. Each sequence moves from loud noise through silence and low-level noise back to active input. The Swift tests replay the same seed against bundled decisions.

The long-duration demo corpus repeats the seed-42 stereo PCM five times. It compares 2,824 packets and final entropy ranges across 40, 60, 80, 100 and 120 ms, CBR and VBR, at 96 kbit/s restricted low delay, 32 kbit/s audio, 20 kbit/s VoIP and 32 kbit/s VoIP with FEC. Each stream includes its zero-padded flush frame.

`speech-corpus.c --long-fec` changes packet duration every four calls on a live encoder, with 25% expected loss. `testLongPacketsWithRedundancy` compares all 192 packets and final ranges. The SHA-256 of `long-speech.bit` is `e56dd9e2411f7499d661e717f7cc1214be718e610399f24e60007a355da771d6`. `bandwidth-transition.c` independently checks the Q28 low-pass filter across 450 frames, including reversals, with per-frame sample hashes and both filter state words.

The DRED demo comparison uses the same stereo PCM, 20% expected loss and 200 ms of requested redundancy. It compares 984 full packets and entropy ranges across six durations, four application/bitrate/FEC settings and both CBR and VBR. The 49-record 32 kbit/s voice VBR stream is bundled as `voip-dred.bit` (SHA-256 `7b98f5b3a2544bb431ff611b1a0c6f235268e373aeb564968457892d96d0f91e`). `encoder-client.c --dred` also copies the live 40 kbit/s CBR encoder before every frame with in-band FEC and DRED enabled together.

`encoder-input-filter.c` fingerprints every output sample and all four filter state words after each frame for the scalar floating-point and fixed-point builds. Each configuration covers 160 frames across five sample rates, mono and stereo, DC rejection and changing VoIP cutoffs. The Swift test restores the filter state before every frame.

`check-compare.py` compares `opus_compare` exit status and output for 16 argument, file and pipe cases. It also checks 30 quality scores across five sample rates, mono and stereo, and three signal amplitudes.

`compare-tools.py` compares the encoder, loopback and decoder diagnostics against the release. It also compares eight packet-file and entropy-range exit cases. The vector runner sets `OPUS_CHECK_FIRST_RANGE=1` to validate the first record in addition to the range comparisons performed by the release demo. `check-demo-options.py` compares exit status, both diagnostic streams, and output-file creation for 36 invocations. `check-demo-streams.py` compares regular files, piped input, and named-pipe output for PCM and packet streams, including partial frames and delayed decisions. `check-repacketizer.py` checks 42 invocations including merge and split, partial records, invalid lengths, incompatible frames, file errors and option diagnostics. The bitrate tests cover inactive frames, loss, FEC, delayed decisions, random frame sizes, and the last incomplete PCM frame.

`channel-transition.c` reproduces the 48 kHz stereo VoIP sequence selected by the Linux demo’s random frame-size option. It moves from 20 ms hybrid stereo to 2.5 ms CELT mono and back to 10 ms CELT stereo. The Swift tests compare all 61 packets and ranges to independent floating-point and fixed-point fixtures. The CLI comparison also checks the packet files produced by each platform’s own frame-size sequence.

## Upstream cases

Names in the Swift column refer to XCTest methods or groups in `Tests/OpusTests`. Two input differences are accepted for this port. Swift exercises padding at size boundaries and the surround encoder rate change with deterministic three-channel PCM. The original inputs run in the pinned C suite.

| Upstream test program | Cases and Swift equivalents | Coverage notes |
| --- | --- | --- |
| CELT `test_unit_types` | Signed shift and integer widths → `PrimitiveTests.testTypes` | Both release assertions are covered |
| CELT `test_unit_entropy` | Uniform integers and raw bits, buffer overfill and priority, patching initial bits, seeded streams and tell values, mixed binary methods → `RangeCoderTests` | Full mode replays both 409,600-stream loops with a continuous seed-42 host random sequence. Binary and general interval coding share the Swift range update |
| CELT `test_unit_laplace` | Signed Laplace symbols, changing decay, decoded values → `testLaplace` | 10,000 symbols with the host C library’s default random sequence |
| CELT `test_unit_cwrs32` | Dimensions, pulse counts, ranks and inverse codebook → `testCWRS` | Checks the codebook size independently by counting signed compositions for all 44 upstream dimensions |
| CELT `test_unit_mathops` | Square root, reciprocal, log2, exp2, bit-exact cosine and log2 tangent → `testBandMath` | Fixed arithmetic and integer logarithm sweeps → `testFixedArithmetic` |
| CELT `test_unit_rotation` | Four spread rotations and reconstruction thresholds → `testRotation` | The fixed-point configuration runs the integer rotations |
| CELT `test_unit_dft` | Forward and inverse DFT compared to direct sums → `TransformsTests.testDFT` | Exercises the selected floating-point or integer transform with the upstream random input and 60 dB threshold. Custom modes add the upstream nonstandard sizes |
| CELT `test_unit_mdct` | Forward MDCT, inverse MDCT and TDAC → `TransformsTests.testMDCT` | Exercises the selected floating-point or integer transform with the upstream random input and 60 dB threshold. Custom modes add the upstream nonstandard sizes |
| SILK `test_unit_LPC_inv_pred_gain` | Orders, coefficient shifts, stability and impulse response → `testLPCStability` | Full mode uses the host’s seed-zero sequence for all 1,280,000 coefficient sets |
| `test_opus_api` | `test_parse` → the four `UpstreamPacketParseTests` methods covering all framing codes, length encodings, duration limits and padding. Full mode runs the upstream loop bounds. `test_repacketizer_api` → `UpstreamRepacketizerTests` covers constant-size, variable-size and mixed frames, caller-owned output ranges, padding, unpadding and small output buffers. `test_dec_api`, `test_msdec_api`, `test_enc_api` → `UpstreamAPITests` covers single- and multistream creation sweeps, controls and reset, all 65,536 two-byte frame-count headers, per-configuration bandwidth and duration, insufficient buffers and PCM output. Additional cases are in `DecoderTests`, `EncoderTests`, `PacketsTests` and the C clients | The original API program passed 115,421,979 calls against the Swift ABI on macOS and Linux. The typed Swift cases exercise every public encoder control in the release program, both PCM types, the invalid-rate sweep, and multistream layouts and buffer sizes. Null output arguments, signed C lengths and caller-owned initialization use the original C interface. The release conditionally skips its five allocation-failure probes when the host lacks `__malloc_hook` |
| `test_opus_decode` | Initial PLC/reset, all 64 TOCs, loss sequences, exhaustive three-byte checksums, random sizes, mode pairs, repeated pairs, selected packets and soft clip → `UpstreamDecoderTests` | Full mode uses one seed-42 sequence across the decoder cases. The original C program also runs independently against the Swift ABI |
| `test_opus_encode` | `test_encode` and `fuzz_encoder_settings` → `testChangingEncoderSettings`. The three `run_test1` scenarios → `testEncoderModeRateAndFrameSizeSequence` for no-fuzz mode and `testUpstreamEncoderProgram` for the full program | The original encoder program, including all seven regressions and payload perturbations, passes through the Swift ABI on macOS and Linux. Both Swift runs use one seed-42 sequence, the same 1,440,000 stereo PCM frames and persistent codec instances across the three phases. The full program continues directly into the 200 encoder settings. See the seven regression cases below |
| `test_opus_padding` | Packet padding fields, size limits, multistream pad/unpad → `testPaddingBoundariesAndSubstreamLengths` | Accepted input difference. The pinned C program runs the original dedicated case |
| `test_opus_extensions` | Generate success, zero, padding, parse and rejection, repacketizer merge → `testExtensions`, `testExtensionsAcrossMergedPackets` | `testRandomExtensionsParse` uses the release’s seed-42 generator and all 100,000,000 iterations in full mode. `testExtensionOutputRange` checks the IDs, frames, contents and count of merged extensions. Swift array slices enforce nonnegative sizes |
| `test_opus_projection` | `test_simple_matrix` → `testSimpleMatrix`. `test_creation_arguments` and `test_encode_decode` → `testProjectionCreationArgumentsAndMusic` | The 4-by-3 Swift matrix case covers floating multiplication, per-column Int16 output rounding and the fixed encoder input kernel. The original C program also runs against the Swift library and links the release’s private matrix helper |
| `test_opus_dred` | `test_random_dred` → `DREDTests.testRandomDRED`, including 10,000,000 seeded packets in full mode | Model, encoder, copy and recovery checks use release fixtures and the C compatibility library |

### Top-level API and feature cases

| Release case | Swift checks |
| --- | --- |
| `test_dec_api` | `testCreationArguments`, `testDecoderControlsAndBuffers`, `testPacketHeaderQueries` |
| `test_msdec_api` | `testMultistreamCreationAndControls`, `testMultistreamDecoderOutputSizes`, `testMultichannelCallerBuffers` |
| `test_enc_api` | `testCreationArguments`, `testTypedEncoderControls`, `testEncoderControlRangesAndReset` |
| `test_parse` | `testOneAndTwoFrameHeaders`, `testMultipleConstantSizeFrames`, `testMultipleVariableSizeFrames`, `testMultiplePaddingLengthBytes` |
| `test_repacketizer_api` | `testRejectedInputAndPadding`, `testRepeatedConstantLengthFrames`, `testVariableAndMixedFrameLengths` |
| `test_decoder_code0` | `testDecoderCode0` runs initial PLC, two-byte prefixes, three-byte checksums, random sizes, mode pairs and selected packets in order on the same decoders. DeepPLC and OSCE builds vary decoder complexity on received and concealed frames. |
| `test_soft_clip` | `testSoftClipSlicesAndChannels` |
| `test_extensions_generate_success`, `_zero`, `_no_padding`, `_fail` | `testExtensions` checks exact extension bytes, padding, empty output, capacity and invalid arguments. |
| `test_extensions_parse_success`, `_zero`, `_fail` | `testExtensions` checks count, ordered contents, zero output capacity and rejection. |
| `test_random_extensions_parse`, `test_opus_repacketizer_out_range_impl` | `testRandomExtensionsParse`, `testExtensionOutputRange` |
| `fuzz_encoder_settings`, `run_test1` with DRED | `testChangingEncoderSettings` varies redundancy duration and checks recovered data. The forced-mode phase of `testEncoderModeRateAndFrameSizeSequence` also changes redundancy duration for each rate-control mode. |

`multistream-client.c` copies a live multistream decoder and projection decoder at each API rate and frees the original allocations. On the copies, it checks the error codes for undersized FEC buffers and fractional frame durations. For PLC and FEC, a buffer larger than 120 ms returns 120 ms and leaves the following sample untouched. Both arithmetic configurations compile the client against the original headers and run it against C and Swift.

For seed 42 the default decoder selects modes 16 and 4 on decoder 3. Its two mode-pair loops use packets of 111 and 167 bytes. With DeepPLC the reference selects modes 24 and 8 on decoder 5 and uses 110- and 62-byte packets. Full Swift tests assert these choices and the two upstream final-range checksums.

The seed-42 `TEST_OPUS_NOFUZZ=1` encoder program reaches random-generator states (Rz, Rw) `1aa9a74a 42b162d7` after generating music, `329ff32d 344190fd` after forced modes, `2b231bbe 0ec7f739` after dual mono, and `44b222c9 03bcf0de` after 9,616 frame-size changes. The macOS default and DRED-enabled scalar references give the same checkpoints. Full Swift tests check them while exercising loss, FEC, resets, padding and all ten decoder instances.

With simulated payload bit errors enabled, the release runs 9,704 frame-size changes and reaches random state `76ec2e72 0bd5d81d`. The following 200 settings finish at `81454d32 2b38e906` in the default and fixed builds, and `23fe2355 1267f719` in the floating-point DRED build. `testUpstreamEncoderProgram` checks the configuration fingerprints and, for floating-point DRED, the recovery draws in `program-encoder-settings.txt` and `program-dred-encoder-settings.txt`. Regenerate these fixtures with `python3 Tests/Reference/encoder-settings.py BUILT_REFERENCE --after-run-test1`. Their SHA-256 hashes are `2dc7d94c2f2de6b1ca25fa41d8dfd4ab9903edc2c038225976716ac3c1c9b4ea` and `9396a10dd74dae43b4facae2a38a300f48ce568ce9ce59b19bab3bbe359dbd19`, respectively.

Full mode also replays `fuzz_encoder_settings(5, 40)` from seed 42 independently of the other encoder test groups. Each of the 200 records in `encoder-settings.txt` and `dred-encoder-settings.txt` contains the fingerprint of one configuration, followed by the number of random draws the C decoder used for redundancy recovery. Using that count keeps the next PCM input and settings reproducible even when the encoders include DRED on different frames. To regenerate the records, run `python3 Tests/Reference/encoder-settings.py BUILT_REFERENCE` against the default or DRED-enabled scalar reference. The full verification command compares both regenerated files.

The DRED settings driver links the scalar neural kernels explicitly. Both macOS arm64 and Linux x86-64 produce SHA-256 `837ad1b1d4b09d5dad62abfffc7f147cba13759829bd5ad95cad48eb56cdfb99` for the DRED fixture.

The first five DRED settings match for all 11,102 packets and final ranges. These include the 8 kHz mono, 64 kbit/s, 5 ms CELT packet at sample 5960 and the change to 60 ms SILK with prediction disabled. The independent `silence-transition.c` corpus compares 300 packets and ranges across four transitions from silence to seeded noise in each arithmetic configuration. The `--reduced-dependency` speech corpus checks all 192 packets while enabling and disabling prediction in mono and stereo under CBR and VBR. The C client also copies the live encoder before each of those frames. The full 200-setting fingerprints track the input controls. Packet and final-range comparisons for the dedicated DRED corpus are described below.

The `speech-corpus.c --bandwidth-switch` client starts a 12 kHz stereo VoIP encoder at 16 kbit/s and requests 6 kbit/s narrowband speech at frame 8. The scalar library first emits a narrowband packet at frame 137. Swift checks all 220 packets and final ranges against the floating-point and fixed-point releases.

The `--long` option of `dred-encoder-fixture.c` alternates 40 and 60 ms frames across all five API rates in mono and stereo. The release reads interleaved stereo in 20 ms blocks and advances the source pointer by the per-channel sample count after each block. All 120 extension payloads match. The fixture SHA-256 is `9ef82151ae6f90504cd843dc56cfff094f04e62b16f0e2765d1c4d6bff2c6cf8`.

The 16 kHz mono `dred-duration.c` client encodes 64 packets, disables redundancy for four packets, copies the disabled encoder to caller-owned storage, resumes redundancy and later toggles it between two frames. At frame 48, it resets the copied state, reads back a DRED duration of zero and resumes encoding. It requests redundancy again at frame 56. Both Swift and `OpusC` match all packet bytes and final ranges from the scalar floating-point release. The fixture SHA-256 is `aeab54b46e747464301197dbdf1de4f79a9e5fa4664a971ff5021502d9dd3124`.

### Expanded encoder packet comparison

Run `python3 Tests/Reference/encoder-settings.py BUILT_REFERENCE --compare-library NATIVE_BIN` to compare packets and final ranges from every frame in the 200 configurations. Use a DRED-enabled reference and Swift `OpusC` library for the DRED corpus. Both encoders receive the same settings and PCM, including after a recovery decision changes. The command prints the first divergent frame and its controls in each affected configuration, then exits nonzero if any records differ.

On macOS arm64 at codec revision `38cc023`, 370,802 of 399,055 records matched. All records matched in 147 of 200 configurations. Configuration 12 first differed at frame 0, an 80 ms, 8 kHz mono packet at 6 kbit/s with DTX and DRED enabled. The scalar release produced 50 bytes with final range `099d3a0f`. Swift produced 44 bytes with final range `0084107e`.

At `45c8659`, with the per-channel CELT bitrate limit and repeated SILK prefill on transitions to long packets, 391,577 of 399,055 records matched on macOS arm64. All records match in 174 configurations, including the first 131,824 records across configurations 1–46. Configuration 47 first differs at frame 9. Both encoders emit a 236-byte packet with final range `1d4fc700`. The first different byte is at offset 7. The encoder is using 120 ms, 48 kHz mono VoIP with music signalling, 16 kbit/s constrained VBR and complexity 10.

The `silence-transition.c --rate-switch` reference generates 96 mono packets at 8 kHz, repeatedly switching between 2.5 ms maximum-rate CELT and 6 kbit/s SILK at 80, 100 and 120 ms. `testMaximumRateCELTToLongSILKPackets` compares every packet byte and final range in the floating-point and fixed-point builds.

Using detected bandwidth for CELT band allocation and saving the coded intensity yields 399,047 matching records across all 399,055 packets on macOS arm64. All frames match in 196 of 200 configurations. The eight differences occur at configuration 50 frame 0, configuration 51 frames 0, 1 and 3, configuration 136 frames 335, 337 and 338, and configuration 141 frame 0. The first differing packet is 77 bytes in both encoders, with final range `604cc400` and first different byte at offset 21. The separate `channel-transition.c --intensity` corpus forces stereo to mono and back at 16 kHz and compares all 61 packets and final ranges in both arithmetic configurations.

After sharing the faded prefill history between SILK and CELT and clearing energy predictors outside the coded bands, 399,051 of 399,055 packets and final ranges match on macOS arm64. All frames match in 198 of 200 configurations. The remaining differences are configuration 51 frames 0, 1 and 3 and configuration 141 frame 0. The `channel-transition.c --bandwidth` fixture encodes 32 stereo packets at 16 kHz, moving from wideband to narrowband and back. Both arithmetic builds match every packet and range.

Clearing SILK low-pass delay elements on an internal sample-rate change and limiting DRED voice detection to complete 40 ms windows resolves the final four differences. All **399,055 packets and final entropy ranges across all 200 configurations** match the scalar floating-point release on macOS arm64 and pinned Linux x86-64 (`a512c10`). Full verification runs the expanded DRED comparison on both hosts. The independent `speech-corpus.c --active-filter` case changes the bitrate to 6 kbit/s and the packet duration to 40 ms during an active bandwidth transition. Both arithmetic builds match all 80 reference records.

The default floating-point corpus contains a different set of 200 configurations because this build makes no DRED control or recovery draws. All **422,206 packets and final entropy ranges** match the scalar release on macOS arm64 and pinned Linux x86-64 (`a512c10`). Clearing pending SILK LBRR frames on prediction reset corrected configurations 13, 35, 165 and 166. Preserving the scalar subtraction order in CELT coarse-energy quantization corrected two fine-energy bits in configuration 57, at frames 541 and 544. Full verification runs both the default and DRED comparisons. The independent `speech-corpus.c --fec-reset` checks 192 packets and final ranges per arithmetic configuration while switching prediction dependency with FEC active.

### Encoder regression cases

| `tests/opus_encode_regressions.c` | `EncoderRegressionTests` |
| --- | --- |
| `celt_ec_internal_error` | `testCELTControlChanges` |
| `mscbr_encode_fail10` | `testLargeCoupledLayout` |
| `mscbr_encode_fail` | `testLowBitrateMultistream` |
| `surround_analysis_uninit` | `testSurroundRateChange` |
| `ec_enc_shrink_assert` | `testConstrainedOutputAfterRateChange` |
| `ec_enc_shrink_assert2` | `testShortOutputAfterSilence` |
| `silk_gain_assert` | `testLowRateLongSpeechPacket` |

The Swift cases replay the public controls and output capacities. Six use the release PCM. The surround case exercises the same layout and control changes with deterministic three-channel PCM. The original C encoder test includes all seven original inputs. `encoder-regressions.pcm` contains the nonzero release sample arrays used by Swift in little-endian Int16 order, SHA-256 `a9d52abb5214d0340083bb1cc9737112437b6fe2d66451802a8900ad9ef76563`. The other input buffers are initialized in the tests.

## Independent checks

* `verify-packets.sh BUILT_REFERENCE [SWIFT_BIN NATIVE_BIN]` compiles C clients against the release headers, runs the two libraries separately, checks packet framing and copied state, and compares decoder PCM and CLI behavior. With `OPUS_FULL_TESTS=1` it also runs the original API, encoder, decoder and projection programs against the Swift library.
* `check-vectors.py SWIFT_OPUS_DEMO C_OPUS_COMPARE VECTOR_DIRECTORY` verifies the full fixture manifest and runs 120 comparisons. The Swift demo checks each nonzero final range. The C quality metric selects either accepted reference output according to the upstream rule.
* `encoder-parity.py C_OPUS_DEMO SWIFT_OPUS_DEMO CORPUS_PCM` checks the encoded bytes and ranges independently of decoding. A mismatch reports the frame, settings, byte offset, sizes and both ranges.
* `apple-simulators.sh` builds the Swift library for the iOS, tvOS, watchOS and visionOS simulators. `downstream.sh` builds and runs a fresh SwiftPM consumer.

`minimum-packets.c` verifies exact bytes, return codes and final entropy ranges for output capacities of one and two bytes. `testMinimumPacketSizesAgainstUpstream` covers 360 combinations of sample rate, duration, channel count and rate control.

`encoder-modes.c` records the first-frame TOC configuration and channel flag for 660 combinations of all five sample rates, mono and stereo, three applications, voice and music signals, and eleven bitrates at complexity 5. `EncoderModeTests` replays the 20 ms CBR encodes against this fixture.

`surround-analysis.c` compares the 21-band masking analysis for three through eight channels at all five API rates across nine consecutive packet durations. `surround-packets.c` compares lengths, packet fingerprints and final ranges for 480 CBR and VBR packets in the six surround layouts at 48 kHz across the 2.5, 5, 10 and 20 ms durations. Both arithmetic configurations compare the complete bytes and entropy range of every surround packet through the public C API. The fixed-point fixture also checks all Q10 masking bits at all five sample rates. The Native surround client also copies a running encoder before encoding and resetting the original.

The projection encoder corpus covers all ten family-3 layouts, both PCM entry points, and 2.5, 5, 10 and 20 ms frames. Each arithmetic configuration compares all 240 packets and final entropy ranges against its own release fixture. The C client also runs against the native compatibility exports.

## Custom modes and fixed-point fixtures

`verify-custom.sh FEATURE_REFERENCE NATIVE_BIN` cross-decodes both encoders with both decoders using the release headers, validates entropy ranges, and verifies independent state copies. `custom.bit` contains the first record produced by `custom-client.c -e 44100 2 256` against the optional floating-point reference. `custom.pcm` and `custom-fixed.pcm` are the floating- and fixed-point C decodes of that record. `reference-fixed.pcm` contains the same transition-corpus samples as `reference.pcm`, decoded by fixed-point C. `fixed-transforms.c` writes the deterministic FFT and MDCT hashes in `fixed-transforms.txt` using the scalar fixed-point release build.

`fixed-comb.c` checks all 240 output samples in each of 192 frames against the scalar comb filter. The inputs exercise overlap, gain and pitch changes, saturation, and both in-place and out-of-place filtering. `fixed-emphasis.c` checks analysis and synthesis outputs and all four channel memory words across 192 frames at four custom rates, in mono and stereo, with three resampling factors. `FixedFilterTests` replays both fixtures offline.

`fixed-anti-collapse.c` compares all normalized frequency samples in 128 transient frames with missing time blocks. The fixed-point Native library also runs the 40 custom-mode cross-decodes, with a maximum allowed difference of one Int16 PCM count and exact final ranges. For both fixed-point and neural builds, `check-exports.py` checks all six packaged headers byte for byte, obtains the public C functions from Clang, and links and runs clients referencing every declaration against both libraries.

`fixed-band-energy.c` checks all 21 band amplitudes, log energies and normalized MDCT bins across 192 frames at the four transform sizes, including LFE amplitude limits. `fixed-coarse-energy.c` checks 256 intra and inter quantizer trials against the release. Each trial compares the reconstructed energies, residuals, penalty, fractional bit count, range and completed packet bytes.

`fixed-transient.c` records the transient decision, selected channel, weak-transient flag and Q14 estimate for 768 calls to the scalar CELT detector. The inputs cover both masking decays, all four frame sizes, silence, impulses and staggered noise bursts.

`fixed-resolution.c` compares the selected time-frequency mapping and every band decision in 512 fixed-point spectra with varying energy distributions, importance weights and bit budgets.

`fixed-dynalloc.c` checks the Q10 depth, budget boost, per-band allocation, importance and spreading weights in 512 mono and stereo trials, including LFE, surround masking and tonality leakage.

`fixed-vbr.c` calls the upstream bitrate target calculation and replays the rate reservoir for 1,536 frames. The fixture compares targets, byte limits, drift and reservoir levels across the transition to the long-running smoothing coefficient.

`fixed-stereo-allocation.c` follows 512 frames of stereo savings, allocation trim, pulse spreading, tap selection and high-frequency history, including correlated and inverted channels.

`fixed-pvq.c` records all signed pulse positions and both split angles on 1,024 vectors from 2 to 176 bins, including silence, small signals, and inverted stereo.

`fixed-width.c` replays stereo-width smoothing across silence, correlated stereo, and panned noise. The Swift test verifies all five state words and restores a copy before each of 720 frames.

All 300 custom packets and final ranges per configuration are compared byte for byte before cross-decoding. The floating-point transform fixtures also fingerprint each forward and inverse FFT and MDCT at every supported transform size within the 8 kHz/80, 44.1 kHz/256 and 96 kHz/960 modes.

An additional 300 packets per configuration cycle live encoders through capacities from 2 to 241 bytes and compare the exact bytes and final ranges.

A further 960 custom packets per arithmetic configuration compare VBR, constrained VBR, bitrate, precision, loss, stereo phase inversion, reset and a live encoder copy before every packet against the release. The native decoder checks phase inversion, lookahead and complexity controls.

The custom demo comparison checks seven argument and file cases and 32 loopbacks in each arithmetic configuration. Eight additional fixed-point loopbacks simulate packet loss. Fixed-point PCM must match exactly. Floating-point custom transforms allow one Int16 count per sample.

The fixed-point input-fade oracle checks 80 gain and stereo-width transitions. Four offline packet fixtures cover all 48 forced mode transitions and 147 CBR packets across three applications. The VoIP demo comparison checks 12,144 packets and final ranges at 8, 12, 16 and 48 kHz in mono and stereo.

The fixed-point CELT packet checks exercise 48 kHz mono and stereo at 96 kbit/s. The 19,512-packet CBR, constrained-VBR and VBR matrix compares all four frame sizes at complexities 0, 5, and 10, including the final range of each packet. `fixed-pitch.c` also compares the whitened pitch signal, both pitch searches, and the octave-corrected gain on 384 standard and custom frames.

`check-fixed-loss.py` compares every 48 kHz PCM sample from both decoders on 32 CELT streams, including isolated losses, consecutive losses, the transition from pitch to noise concealment, and return to received packets.

The fixed-point SILK fixtures check 528 pitch-whitening frames and 720 pitch-search frames across all three internal sample rates and both frame durations. `fixed-silk-pitch.c` records the Q16 gain, every residual sample via its fingerprint, and the offset selected by the release noise shaper. `fixed-silk-search.c` carries the previous lag and Q15 correlation between frames and records the chosen contour and subframe lags.

`fixed-silk-ltp.c` compares the fixed long-term predictor codebook, five-tap vector indices, cumulative log gain, prediction gain, and loss-dependent state scaling across 768 frames.

`fixed-silk-spectrum.c` compares 576 Burg analyses against the original fixed implementation, including every predictor coefficient, residual energy and exponent, spectral interpolation decision and adjusted subframe gain.

`fixed-silk-shaping.c` compares the fixed-point noise-shaping filters, gains, low-frequency and harmonic shaping, smoothing history and quantizer cost over 660 voiced and unvoiced frames.

The `FixedPoint` trait replays all 768 forced-SILK packet comparisons from `speech-corpus.c` with its own scalar fixtures. These include mono and stereo, periodic and noisy input, variable and constant bitrate, in-band FEC, and changes from 20 to 120 ms on live encoders.

## SILK encoder resampling and voice activity

`resampler.c` feeds eight consecutive 20 ms blocks of seeded PCM through the release encoder resampler at all 15 API/internal rate pairs. `ResamplerTests.testEncoderRatePairsAgainstScalarReference` reproduces the FNV-1a fingerprints in `encoder-resampler.txt`. The C compatibility checks regenerate the fixture from the pinned library.

`voice-activity.c` fingerprints speech activity, spectral tilt and all four band quality scores across 1,200 successive frames for each SILK rate and duration. `VoiceActivityTests` compares all six runs against the scalar reference.

`lpc-analysis.c` checks both LPC orders and the two- and four-subframe configurations at 8, 12 and 16 kHz. Across 768 input frames, `SpectralAnalysisTests` compares all Burg coefficient bit patterns, residual energies, unquantized spectral frequencies, trellis costs, codebook paths, and reconstructed frequencies. A second comparison retains the preceding spectrum, exercises the four-subframe interpolation search and checks its chosen factor, quantized indices and both half-frame LPC filters. The inputs include silence, a repeating waveform and noise, with varying gain limits and first-stage survivor counts.

`stereo-analysis.c` varies the bitrate, speech activity and panning over 100 consecutive frames at both frame durations and all three internal rates. The Swift comparison covers every mid and side sample, quantized stereo predictor index, channel bitrate, and mid-only flag. The encoder C client copies live speech and restricted-low-delay states before each encode.

`speech-delay.c` measures end-to-end lag by correlating 500 ms of seeded, band-limited noise with the public decoder output. `testSpeechDelayAgainstReference` independently replays the same input and checks both the advertised lookahead and the measured lag for ten combinations of rate and frame size.

`pitch-filter.c` calls the release pitch and noise-shaping analyses for 528 frames at all 11 complexity settings. `PitchAnalysisTests` compares every whitened sample, the prediction gain and the unvoiced quantization offset. The same fixture varies target bitrate, band quality, activity and rate control. It checks the target SNR, warped and unwarped shaping gains, residual-energy gain limits, absolute and differential gain symbols, and the reconstructed gain for every subframe. The release scalar and delayed-decision quantizers then encode these frames with continuous filter state. Swift compares every unvoiced pulse and winning dither seed, including changes between one, two, three and four candidates.

`speech-corpus.c` generates 24 consecutive 20 ms frames at 16 kHz for each channel count, bitrate mode, and complexity endpoint. The seed is 42 and the target rate is 24 kbit/s per channel. `testWidebandSpeechAgainstScalarReference` checks every packet byte and final range in the 192-record fixture (SHA-256 `7a77de3309f0bd57374cc7e68e5d7abc23867114d1bcbcb61fb9ba2be6ed0e31`). The `--periodic` option mixes a sawtooth with noise and generates 192 more packet and range comparisons. `testModeTransitionPacketsAgainstReference` also checks all 48 packets and final ranges of the separate 48 kHz transition corpus, including both redundant packets, the CELT VBR section and the resumed SILK stream. `voiced-quantizer.c` independently compares the winning dither seed, individual pulses, and reconstructed PCM and shaping histories for 288 frames with changing pitch, gain, complexity and interpolation.

`pitch-search.c` runs the three-stage pitch estimator on 720 successive 10 and 20 ms frames at 8, 12 and 16 kHz. `PitchSearchTests` compares voiced and unvoiced decisions, lag and contour indices, individual subframe periods, and normalized correlation. The input alternates silence, noise and a changing periodic signal, and feeds each preceding result into the next frame.

`long-term-prediction.c` compares five-tap pitch predictors across 384 voiced analysis frames. Swift checks each subframe codebook index, the periodicity index, accumulated and reported prediction gains, and every sample passed on to LPC analysis.

`input-fade.c` calls the scalar release gain and stereo window functions directly. `testCELTInputFadesAgainstReference` checks the float sample bit patterns for 80 frames across all five API sample rates, both channel counts, and all four CELT frame durations.

## Tonality analysis

`tonality.c` exercises the release classifier at 16, 24 and 48 kHz in mono and stereo, changing frame length between 2.5, 5, 10 and 20 ms. `TonalityTests` checks 600 frames of silence, noise and periodic PCM. Each valid result must agree on detected bandwidth and rounded speech probabilities. The probability values, spectral activity, tonality, slope and pitch ratio use an absolute tolerance of 0.00005. All 19 leakage boosts must match exactly. The fixed-point build runs the same 740 cases with its integer resampler, FFT, and independently generated reference results. The 140-frame lookahead fixture checks overlapping windows, changes in the amount of future PCM, ring wraparound and restoration of a live analysis state. The delayed-decision CLI comparison repeats the corpus PCM four times and checks 94 packets and final ranges in each of three stereo CBR encodes at 20, 32 and 96 kbit/s.

### Fixed-point and neural reference configurations

The reference comparisons use separate fixed-point and floating-point neural builds. Enabling fixed-point and the neural features together in the pristine release fails to compile with Clang at `celt/celt_decoder.c:914`. The release copy invokes `OPUS_COPY` with `float *` and `celt_sig *` (`int *` in that configuration). The full verification command also runs the combined Swift release tests and builds the Native library on both hosts. To run the combined Swift tests directly, use `swift test -c release --traits FixedPoint,CustomModes,DRED,OSCE,LossGen`.

## Neural fixtures

`model-fixtures.py` splits the upstream `dump_weights_blob` output at its model boundaries. The three `weights.bin` resources retain the release record headers, tensor data and padding. The script also packs the loss-generator arrays from `dnn/lossgen_data.c`. `verify-neural.sh` compares the concatenated weights byte for byte against the release utility.

`dred-fixture.c` generates the packet and feature values in `dred.packet` and `dred.txt`. `dred-encoder-fixture.c` produces `redundancy.bit`, 120 records from the recurrent redundancy encoder at all five rates and both channel counts. Each record has a one-byte length and raw extension data. Ordinary Swift tests consume these fixtures offline.

`verify-neural.sh BUILT_FEATURE_REFERENCE SWIFT_BIN NATIVE_BIN` links `dnn/nnet_default.c` with the architecture-specific activation and matrix paths disabled. It compares 10,000 loss-generator decisions, the three FARGAN demo modes, the three inference modes of `dump_data`, six combinations of concealment and enhancement, and independent copies of live C state. In full mode it also runs the unmodified upstream DRED test against the Swift library. For `dump_data -train`, `-btrain`, and `-ptrain`, the reference wrapper sets the release program's random seed to 42. The Swift tool accepts the same seed through `OPUS_TRAINING_SEED` and uses its process ID by default. The normal comparison checks the first 3,072 frames, including a gain change and speech-file rewinds. Full verification runs each tool to normal exit after 5,000,000 frames per mode and checks the entire feature and delayed PCM files.

### Bundled release assets

`model-fixtures.py` reproduced all four bundled model files byte for byte from the pinned 1.5.2 inputs. The six headers in `Native/Sources/OpusC/include` also match the archive’s `include/*.h` byte for byte.

| Swift resource under `Sources/` | Bytes | SHA-256 |
| --- | ---: | --- |
| `OpusDeepPLCWeights/weights.bin` | 1,432,768 | `2f257b530d61bc977dfdbfc1d7b5f6e2df775b88edcff65b55d73e22e22ccbdb` |
| `OpusDREDWeights/weights.bin` | 1,847,104 | `abd603c574f580ed470d0c6e0a75b0514b03a76b0162e6db53d67c5e7407a5db` |
| `OpusOSCEWeights/weights.bin` | 1,573,440 | `6d7cab7577464e773e91ff0b265b588d97c2bc71592a8b8c7147116842d9f71c` |
| `OpusLossGen/lossgen.bin` | 10,816 | `33627584e9628e2edc76f73b536f3e614c8e5f567110d2d5f537d4b4959d39a3` |
