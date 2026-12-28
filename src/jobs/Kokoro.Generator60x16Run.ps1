#requires -Version 7.4
# Stock generator resblocks.3/4/5 and their three-way mean at 16 bits, activations resident in VTCM.
# Source: hexgrad/kokoro dfb907a02bba8152ca444717ca5d78747ccb4bec, istftnet.py AdaINResBlock1.forward and
# Generator.forward. Pass order as the 8-bit resident
# stage (Kokoro.Generator60xResidentRun.ps1).
#
# Per branch (kernel 3, 7, 11), per dilation pair (1, 3, 5):
#   first half:  K/M/S from R moments; per batch phase-turns AdaIN+Snake R -> high/low windows,
#                two-plane HMX conv1 -> planes, combine -> C; epilogue: moments of C.
#   second half: K/M/S from C moments; per batch AdaIN+Snake C -> windows, HMX conv2 -> planes,
#                combine with R += ratio * O; epilogue: moments of the new R.
# Values are biased u16 (x + 32768). Rows past the frame count hold x = 0 in R and C (so moments see
# nothing) and the conv-input zero (high 128, low 0) in the windows, as stock zero padding.
# Inputs (method 2, five buffers): config (tiles), R0 (biased u16), weights (per branch and stage Wh
# then Wl, 32768*K bytes), parameter records (16384 bytes per branch and stage: turns parameters,
# column tables, residual ratios; tools/New-KokoroGenerator60x16Fixture.ps1), output.
# Output, relative to the aligned DDR workspace r25: branch 0 and 1 results (read back for the mean),
# the final tensor, the K/M/S constants of all 18 stages (1536 bytes each), then 128 KiB scratch.

function Get-KokoroGenerator60x16Layout {
    param([ValidateRange(2,1048576)][int]$Frames=7801,[ValidateRange(1,64)][int]$BatchTiles=22,[ValidateSet(128,256)][int]$Channels=128)
    # Per channel count C: tiles of 64 C bytes; parameter records of 128 C bytes (turns parameters 32 C, column tables at
    # 32 C, residual ratios at 80 C, group 3 shifts at 80 C + 1024); moments records of 16 C bytes; K/M/S of 12 C bytes.
    $tileBytes=64*$Channels; $record=128*$Channels
    $tiles=[int][math]::Ceiling($Frames/32); $bytes=$tiles*$tileBytes
    $al={param([long]$v) [long]([math]::Ceiling($v/65536)*65536)}
    $small=[ordered]@{Parameters=0;Moments=$record;InputMoments=($record+16*$Channels);PrivateMoments=($record+32*$Channels);Kms=($record+80*$Channels)}
    $smallBytes=[long]([math]::Ceiling(($small.Kms+12*$Channels)/32768)*32768)
    $regions=[ordered]@{}; $at=0L
    # HMX activation reads must not straddle a 4 MiB VTCM page: both windows come first. ConvOutput carries four tiles of
    # slack: the front interleave writes past the stage input (7,801 frames fitted only by 64 KiB rounding; 7,321 did not).
    $list=@(@('Window',(($BatchTiles+2)*$tileBytes)),@('WindowLow',(($BatchTiles+2)*$tileBytes)),@('Planes',(6L*$BatchTiles*$tileBytes)),@('Weights',(2L*$Channels*$Channels*11)),@('Small',$smallBytes),@('Residual',$bytes),@('ConvOutput',($bytes+4L*$tileBytes)))
    foreach($r in $list){ $regions[$r[0]]=[ordered]@{Offset=$at;Bytes=[long]$r[1]}; $at+=& $al $r[1] }
    $page=4194304
    foreach($name in 'Window','WindowLow'){ $w=$regions[$name]; if([math]::Floor($w.Offset/$page) -ne [math]::Floor(($w.Offset+$w.Bytes-1)/$page)){throw 'Conv-input window crosses a 4 MiB VTCM boundary'} }
    [pscustomobject]@{Frames=$Frames;Tiles=$tiles;TensorBytes=$bytes;BatchTiles=$BatchTiles;Regions=$regions;Small=$small;VtcmBytes=$at;PlaneStride=([long]$BatchTiles*$tileBytes);Channels=$Channels;TileBytes=$tileBytes;RecordBytes=$record}
}

function Test-KokoroGeneratorControlClock {
    # Host model of a tick-rate Student. v changes at every tick, with a marked
    # onset at tick 37. Row zero of the fast section reflects row one.
    foreach ($rowsPerTick in 10,60) {
        $pad = [int]($rowsPerTick -eq 60)
        $ticks = 96
        foreach ($kernelSize in 3,7,11) {
            foreach ($stage in 0..5) {
                $pair = $stage -shr 1
                $reach = (1 + 2*$pair) * (($kernelSize - 1) -shr 1)
                $lag = 32*$pair + ($stage % 2)*$reach
                $first = $lag + $pad
                $end = $first + $ticks*$rowsPerTick
                $expected = [int[]]::new($end)
                for ($tick = 0; $tick -lt $ticks; $tick++) {
                    $value = $tick + 8192*[int]($tick -ge 37)
                    [Array]::Fill($expected,$value,$first + $tick*$rowsPerTick,$rowsPerTick)
                }
                foreach ($spanTiles in 2,4,60) {
                    $actual = [int[]]::new($end)
                    $loads = 0
                    for ($span = 0; $span -lt $end; $span += 32*$spanTiles) {
                        $spanEnd = [Math]::Min($end,$span + 32*$spanTiles)
                        for ($tile = $span; $tile -lt $spanEnd; $tile += 32) {
                            $row = [Math]::Max($tile,$first)
                            $tileEnd = [Math]::Min($tile+32,$spanEnd)
                            while ($row -lt $tileEnd) {
                                $position = $row - $first
                                $tick = [int][Math]::Floor($position / $rowsPerTick)
                                $count = [Math]::Min($tileEnd-$row,$rowsPerTick-($position % $rowsPerTick))
                                $control = $tick + 8192*[int]($tick -ge 37)
                                [Array]::Fill($actual,$control,$row,$count)
                                $row += $count
                                $loads++
                            }
                        }
                    }
                    if (![Linq.Enumerable]::SequenceEqual[int]($expected,$actual)) { throw 'Tile scheduler shifted the control trajectory.' }
                    [pscustomobject]@{PSTypeName='Kokoro.ControllerClockCheck'; RowsPerTick=$rowsPerTick; Kernel=$kernelSize; Stage=$stage; SpanTiles=$spanTiles; BoundaryRow=$first+37*$rowsPerTick; ActiveRows=$end-$first; ControlRuns=$loads}
                }
            }
        }
    }
}

function New-KokoroGenerator60x16RunSteps {
    param([ValidateRange(2,1048576)][int]$Frames=7801,[ValidateRange(1,64)][int]$BatchTiles=22,[ValidateRange(1,4)][int]$HvxThreads=4,
        [ValidateSet('Accumulate','Export','Constants')][string]$AdaInMode='Accumulate',
        # Capacity-sized residual stage with a live int32 frame count appended to the input.
        [switch]$RuntimeFrames,
        # Append the requested PCM sample count. Stop after the first complete span that covers it.
        [switch]$ValidPcmSpans,
        # Longest a lockstep thread waits for the matrix lock or its neighbor before the job gives up (0: forever).
        # Then every thread leaves its program and the completion word is 0x5350cccc instead of 1 (see $spinCheck).
        [ValidateRange(0,60000)][int]$SpinLimitMs=0,
        [switch]$DocumentStream,
        [ValidateCount(8,8)][ValidateRange(0,1023)][int[]]$PmuEvents,
        # Diagnosis: end after stage StopAfterStage (b*6 + s) with its output (C after a first half, R after a
        # second half) in the final-tensor slot.
        [ValidateRange(-1,17)][int]$StopAfterStage=-1,
        # With StopAfterStage: Windows dumps the first batch's conv-input windows (high, then low), Planes its
        # six HMX byte planes, into the final-tensor slot instead of finishing the stage.
        [ValidateSet('Stage','Windows','Planes')][string]$DumpPoint='Stage',
        # Then the 16-bit tail (Kokoro.GeneratorTail16Run.ps1) on the final tensor: PCM int16 in the output buffer;
        # tail weights and parameters follow the stage's in their buffers.
        [switch]$Tail,
        # Block kernel sizes: 3, 7, 11 (resblocks.3-5 and their mean), or one block alone (e.g. 11 for noise_res[1]),
        # whose output is the final tensor. The fixture lists the same blocks (tools/New-KokoroGenerator60x16Fixture.ps1).
        [ValidateCount(1,3)][ValidateSet(3,7,11)][int[]]$Kernels=@(3,7,11),
        # The 128-channel front first (tools/New-KokoroGeneratorFront16Fixture.ps1, Kokoro.GeneratorFront16.ps1): the input
        # buffer holds har and ups[1]-input planes; noise_convs[1] -> noise_res[1] and ups[1] -> reflection pad -> add give
        # the stage input in VTCM. noise_res[1] and front weights and records follow the stage's (and the tail's).
        [switch]$Front,
        # 128 (generator resblocks.3-5, noise_res[1]) or 256 channels (resblocks.0-2, noise_res[0]).
        [ValidateSet(128,256)][int]$Channels=128,
        # Completion word 1 (src/runspace/KokoroGeneratorTailProbe.ps1) instead of the stage count the resblock harness checks.
        [switch]$GenericHarness,
        # The whole generator in one job (tools/New-KokoroGeneratorWholeFixture.ps1): the 256-channel 10x section (-Front,
        # (Frames - 1)/6 frames) from decoder output and har, then the 128-channel 60x section and the tail, its ups[1] input
        # planes LeakyReLU(0.1) of the 10x mean in VTCM. Each section's inputs, weights, records and DDR workspace follow the
        # previous section's; bodies are emitted per section (labels suffixed with the channel count); one worker pool.
        [switch]$Whole,
        # With -Whole: the harmonic source and its STFT first (Kokoro.HarmonicSource16Run.ps1, from f0 and z in the input
        # buffer after the decoder output), har written to the DDR workspace in both layouts (the 60x planes, and the 10x
        # phase-major planes by Kokoro.HarPhaseMajor16.ps1); both fronts read har there. Inputs, weights and records of the
        # source follow the sections'.
        [switch]$Source,
        # With -Whole -Source: the decoder first (Kokoro.DecoderRun16.ps1, from asr, F0_curve and N_curve after the source's inputs),
        # its output written to the DDR workspace where the 10x front reads it instead of the input buffer.
        [switch]$Decoder,
        [ValidateSet('Accumulate','Constants')][string]$DecoderMoments='Accumulate',
        # Backward: depth-first. Every stage's weights, record and K/M/S stay resident in VTCM. Every convolution reads
        # only rows at or before its output: in each residual pair the first convolution taps its reach r1 late and the
        # second 32 - r1, so the pair emerges exactly one tile late, and step j runs all 18 stages on block j of BatchTiles
        # tiles. The residual of a pair adds the previous level one tile back; the three branches end three tiles shifted
        # and the mean is written at position m - 3. Rows outside the section's frames are set to the conv-input zero at
        # each fill, by row range where a pair's first output lands mid-tile.
        # Rings are indexed by tile (two blocks, a power of two); each stage's conv-input ring carries two guard tiles
        # before its start, written by the fill as a second store of the ring's last two tiles, so the matrix unit reads
        # two tiles of history contiguously. One input ring serves the three branches. Lockstep: thread k (the main thread
        # is thread 0) carries tile BatchTiles j + k through all its stages, calling the stage bodies directly; after each
        # stage it publishes a progress word (after syncht), and before a stage's convolutions it waits until the thread
        # with the previous tile has completed that stage. A thread takes the matrix lock (try-lock) around a stage's three
        # convolutions; the main thread releases the job's lock before the one dispatch and takes it back after. One
        # 128-channel section of three kernels and their mean, or a one-branch source section whose last level (position
        # m - 3) is its output; supplied AdaIN values, 2 <= BatchTiles <= HvxThreads, a power of two.
        # Chunked: the backward geometry with streamed weights, for a section whose weights do not fit VTCM (the
        # 256-channel section). Step j runs block j of BatchTiles tiles through each stage in turn: before a stage's
        # convolutions DMA brings its three branches' weight planes into one buffer, the fills and combines are dispatched
        # one tile per HVX thread, and the main thread runs the convolutions over the block. Each branch and plane has
        # one conv-input buffer (two history tiles, then the block) shared by the six stages; each stage's two history
        # tiles are copied in before its convolutions and its block's last two tiles copied out after them.
        # 2 <= BatchTiles <= HvxThreads, a power of two.
        # A 256-channel section always runs Chunked under a depth-first schedule (its weights do not fit VTCM). With -Whole
        # the sections run one after the other over the whole input, each with its own VTCM layout: the 256-channel section
        # (front, then chunked), then the 128-channel section (front from its mean, then the given schedule) and the tail.
        [ValidateSet('Layer','Backward','Chunked')][string]$Schedule='Layer',
        # With -Front or -Whole: each source insertion point (the input of the add after ups) reads a supplied stream, one
        # tensor of the section's tiles per section after the other inputs, instead of computing noise_convs and noise_res
        # from har.
        [switch]$SuppliedSource,
        # Depth-first with supplied sources: the job runs in spans of SpanTiles 256-channel tiles (a multiple of 10 and of
        # BatchTiles). Each span runs every stage over the tiles its upstream has finished: the 256-channel front over the
        # span's decoder tiles, the chunked section's steps, the 128-channel front over the 256-channel mean that has
        # its right halo, the 128-channel section's steps and the tail likewise. Whole-length tensors live in the DDR
        # workspace; each section's VTCM state is saved there after its steps and restored before its next ones, so VTCM
        # does not grow with the length.
        [ValidateRange(10,1280)][int]$SpanTiles=20,
        # Depth-first with the source on the DSP: the harmonic source and its STFT run in chunks of this many har tiles (a
        # multiple of 16), so their VTCM does not grow with the length.
        [ValidateRange(16,4096)][int]$SourceChunkTiles=128,
        # Spans: run the harmonic source and its phase-major layout span by span, each span computing only the har tiles it
        # newly needs, with the phase carried between spans (a step towards a generator that never restarts), instead of
        # the whole window's har before the first span.
        [switch]$SpanSource,
        # Spans: the sections listed here take their supplied stream as the add's result Y (the section input) instead of
        # the source N added to U; the front still computes U (exported with -ExportFrontTensors).
        [int[]]$SuppliedSectionInputs=@(),
        # Diagnosis (spans): end the job before the first span (Start) or after this stage of the first span that runs it (Noise256, Source256, Front256,
        # Section256, Noise128, Source128, Front128, Section128).
        [ValidateSet('','Start','Noise256','Source256','Front256','Section256','Noise128','Source128','Front128','Section128')][string]$StopAfterSpanStage='',
        # Layer schedule with -Front or -Whole: each front also parks U, the upsampled input of its add, in the workspace
        # (Layout.SourceStreams[].UpsWorkspaceOffset), next to the source N (WorkspaceOffset) and the add's result Y (the
        # section input, Layout.Sections[].InputWorkspaceOffset): the boundary a fitted source binding learns from.
        [switch]$ExportFrontTensors,
        # How HVX workers wait for work and the main thread waits for them: QuRT futex traps, or polling the pool
        # with pause. Default: Spin for the backward schedule (dispatches microseconds apart), Futex otherwise.
        [ValidateSet('','Futex','Spin')][string]$PoolWait='',
        # With -Source: generate the source noise on the DSP from the seed and scale the input holds where z was.
        [switch]$SeededNoise,
        # With -InputRingOnly: each slot carries its span's noise seed and scale (after the pitch frames), and the noise's first
        # sample index is offset by mailbox byte 72; the producer writes both (Get-KokoroStreamSeed).
        [switch]$StreamSeeds,
        # Backward schedule: weight planes per convolution. 1 keeps only each stage's high weight plane resident (int8
        # weights in the high bytes of the 16-bit weights file), two accumulator groups and the two-group combine.
        [ValidateSet(1,2)][int]$WeightPlanes=2,
        # The voice generator (the whole model from its source, backward, one weight plane, supplied AdaIN values; see $voice
        # below) is rounded by default, with every option from here to -MatrixThread and -Brigade on: chosen by ear
        # against full precision on 60 s of speech, 2026-12-22. -FullPrecision builds the reference instead. Naming any of those
        # options builds exactly the ones named. Other jobs keep them off.
        [switch]$FullPrecision,
        # The rounded generator and its shorter kernels. It changes the samples: outside the 256-channel main section the
        # activations are rounded to their high byte, so HMX skips the low plane. Lighthouse PCM is 44064819, auditioned on
        # 2026-11-20, not the full-precision B61ACE34. The rest only saves time: fewer vector operations, four fill rows in
        # flight, hardware loops, direct calls, one publication fence. The kernel builders and Group-HexagonPackets read this
        # variable from here (dynamic scope). The options below build on it and keep its PCM.
        [switch]$RoundedKernels,
        # The chunked 256-channel section's two byte planes share one matrix pass: its fill writes whole biased halfwords,
        # its convolutions accumulate once, and its combines read the second group from even bytes.
        [switch]$OnePass,
        # Sections without a low input plane neither store nor read their second accumulator group: the combine adds it as
        # one constant per channel. Layout.FoldedTables lists where the payload must hold them (Kokoro.FoldedTables.ps1).
        [switch]$FoldGroups,
        # The 256-channel main section in blocks of two tiles per HVX thread, so its streamed weights load half as often.
        # Fixed slots with one carried tile replace its rings, so every block uses the same addresses. Needs -OnePass.
        [switch]$TallBlocks,
        # Every fill as one pipeline over 64 row pairs, scheduled by PSC's PacketIssue (Kokoro.AdaInSnakeContinuous.ps1).
        [switch]$ContinuousFill,
        # The combines of the sections with folded groups as one pipeline over a tile (Kokoro.PlaneCombineContinuous.ps1): the
        # same bytes in about half the packets. Joins whichever rounded build it is named with; off by default.
        [switch]$ContinuousCombine,
        # The same for the three-group combines of the fronts and the noise.
        [switch]$ContinuousFront,
        # The fill's constants are set once per job, by its first branch, in packets. Needs -ContinuousFill; off by default.
        [switch]$FillSetupOnce,
        # The 128-channel lockstep sections run their matrix work on a thread of its own, with six tiles on the go.
        [switch]$MatrixThread,
        # Backward schedule: the controller contact. Each fill reads the controller value v of its tile's position (one
        # int32 word per tile, v << 16) and applies K = K_base + P_K * v and M = M_base + P_M * v per channel (Q31
        # multiply, as K * x), with K_base, M_base and S from the stage's supplied AdaIN values as before and P_K, P_M per
        # stage from the parameters input after the constants table. v = 0 is exactly the constants arithmetic.
        [switch]$ControllerContact,
        # Group the fill's and the plane combines' straight-line vector instructions into packets (Group-HexagonPackets)
        # instead of one instruction per packet.
        [switch]$VectorPackets,
        # Constants mode, depth-first schedules: each site's K/M/S arrive finished in the parameters after the constants
        # table (ConvertTo-KokoroGeneratorStageCoefficients, ConstantPacking.HostCoefficientsOffset) and are copied in
        # instead of computed from the ratios on the DSP.
        [switch]$HostCoefficients,
        # Computed sources under a depth-first schedule: the noise_res sections of these channel counts run Backward (one
        # branch, its six stages' weights resident) instead of Chunked.
        [ValidateSet(128,256)][int[]]$ResidentSourceChannels=@(),
        # Chunked sections queue each branch's weights of the next stage (no wait) as soon as that branch's convolution
        # returns, and wait for them before the next stage's convolutions.
        [switch]$AsyncWeights,
        # Experiment: the chunked section's interior blocks as a branch brigade. The controller issues each branch's whole
        # convolution while three workers save that branch's history and combine and fill the branch before it.
        [switch]$Brigade,
        # Spans: each workspace tensor between span stages (Layout.Workspace) lives in a window of the tiles one span
        # touches, its addresses rebased to the span's origin; before each span the tiles carried from earlier spans move
        # to the window's front. The last main section's output stays whole (the job's output).
        [switch]$WorkspaceWindows,
        # Input ring (0: off; with -SpanSource -WorkspaceWindows): span k reads its field tiles and pitch frames from input
        # slot k mod InputRing (a power of two) after the job's other input, each slot holding the span's whole read, halo
        # included (Layout.InputRing). The loop addresses a slot as base + (r16 & (InputRing - 1)) * slot bytes.
        [ValidateSet(0,2,4,8,16,32,64)][int]$InputRing=0,
        # Test of the ring's wrap without a producer: the slots live in the workspace, and the DSP itself fills span k's
        # slot from the whole input before the span and overwrites it with junk after, so a read from a stale or wrong
        # slot changes the PCM.
        [switch]$InputRingSelfFeed,
        # The producer fills the ring while the DSP runs: a 256-byte mailbox just before the slots holds the produced
        # span count (byte 0, the host's) and the done span count (byte 128, a cache line of the DSP's own; byte 132 counts
        # the spans that gave up waiting). Before span k the
        # DSP waits, for at most InputRingWaitMs, until produced > k; after span k it publishes done = k + 1. The host
        # refills slot k mod InputRing once done >= k - InputRing + 1 (Layout.InputRing has each span's ranges).
        # -SpanClock: each span leaves its own times on the mailbox's DSP line, before its done count: 19.2 MHz ticks and core cycles
        # when its input was there (bytes 160 and 168) and when it was finished (176 and 184), so that waiting is told from work.
        [switch]$SpanClock,
        [switch]$InputRingMailbox,[ValidateRange(1,60000)][int]$InputRingWaitMs=2000,
        # Voice levels that change inside a stream: per span four banks of K/M/S for all 48 sites and, per channel count, a table of
        # four (first tile, bank), signed tiles from the span's first (SpanTiles k, or 6 SpanTiles k), unused ones 0x7FFFFFFF, in a ring of level slots after the input and PCM slots (InputRingLayout.Levels).
        [switch]$LevelBanks,
        # In looped spans the tail joins the 128-channel section's free-running region: two more stages per tile, in VTCM.
        [switch]$JoinedTail,
        # Between spans a section's rings move only the tiles its next step still reads. The first span saves the whole state,
        # so its weights, records and tables stand in the slot from then on; later saves leave them there.
        [switch]$LiveState,
        # The voice generator without 4 of its 24 residual pairs: all of noise_res.0, whose input then goes straight to the 256-channel front, and
        # the middle pair of noise_res.1. It changes the sound. Their average outputs belong in the tables: Layout.PairAverages says
        # where (Kokoro.PairAverages.ps1).
        [switch]$SkipPairs,
        # Only the kernels, not the job that calls them (tools/Export-LiveGenerator.ps1 -KernelsOnly).
        [switch]$KernelsOnly,
        # The matrix lock changes hands through compute_resource_hmx_lock and _unlock with the wrapper's context, not raw QuRT
        # traps, which are checked only on V73 and V75. The context is at byte 60 of the pool's words 512 to 575.
        [switch]$MatrixLockApi,
        # The PCM goes out through the ring too: span k's tail writes its PCM to PCM slot k mod InputRing (in the input
        # buffer, after the input slots) instead of the output, and waits before span k until the consumer has taken
        # span k - InputRing (mailbox byte 4, the host's line: consumed span count).
        [switch]$PcmRing,
        # With the PCM ring: the input buffer holds only the mailbox, the input slots and the PCM slots, and the output
        # no PCM, so neither buffer grows with the length. The whole field stays with the producer (Layout.InputRing:
        # FieldBytes, SourceInputOffset); its two noise-seed words go to mailbox byte 64.
        [switch]$InputRingOnly,
        # The producer ends the stream: the span loop runs until r16 reaches the end mark at mailbox byte 8 (the run's
        # span count; the producer writes it before it releases the span that ends the loop) less the closing spans.
        # After the loop r16 is kept at mailbox byte 136. New-KokoroGenerator60x16StreamSteps turns the closing spans of
        # three such builds into code that follows it. KeepRingTags leaves the ring tags on the steps, for that.
        [switch]$SpanEndFromProducer,[switch]$KeepRingTags,
        # Power lifecycle records and context (src/jobs/Kokoro.HmxConvRun.ps1); the defaults emit exactly as before.
        [string[]]$PowerVotes,[ValidateSet('PerVote','Shared')][string]$PowerContext='PerVote')

    $speedups='RoundedKernels','OnePass','FoldGroups','TallBlocks','ContinuousFill','MatrixThread','Brigade'
    $named=@($speedups | Where-Object { $PSBoundParameters.ContainsKey($_) })
    if($FullPrecision -and @($named | Where-Object { $PSBoundParameters[$_] }).Count){ throw 'Full precision has none of the rounded generator''s options.' }
    $voice=$Whole -and $Source -and -not $Decoder -and -not $SuppliedSource -and -not $SuppliedSectionInputs.Count -and -not $ControllerContact -and $Schedule -eq 'Backward' -and $WeightPlanes -eq 1 -and
        $AdaInMode -eq 'Constants' -and $VectorPackets -and $AsyncWeights -and $HostCoefficients -and $ResidentSourceChannels -contains 128 -and $ResidentSourceChannels -contains 256
    if($voice -and -not $FullPrecision -and -not $named.Count){
        $RoundedKernels=$OnePass=$FoldGroups=$TallBlocks=$ContinuousFill=$MatrixThread=$Brigade=$true
        if(-not $PSBoundParameters.ContainsKey('SpinLimitMs')){ $SpinLimitMs=1000 }
    }
    if(($OnePass -or $FoldGroups -or $TallBlocks -or $ContinuousFill -or $MatrixThread -or $Brigade) -and -not $RoundedKernels){ throw 'These options build on -RoundedKernels.' }
    if($FillSetupOnce -and -not $ContinuousFill){ throw 'Setting the fill up once needs the continuous fill.' }
    if($ContinuousCombine -and -not $FoldGroups){ throw 'The continuous combine needs folded groups.' }
    if($TallBlocks -and (-not $OnePass -or -not $AsyncWeights -or $BatchTiles -ne $HvxThreads -or ($SpanTiles % (2*$BatchTiles)))){ throw 'Tall blocks need one pass, queued weights, a tile per thread elsewhere and spans of whole blocks.' }
    $slowBatch=if($TallBlocks){2*$BatchTiles}else{$BatchTiles}
    if($FoldGroups -and ($WeightPlanes -ne 1 -or $Schedule -ne 'Backward')){ throw 'Folded groups are an option of the one-weight-plane backward schedule.' }
    if($OnePass -and ($WeightPlanes -ne 1 -or $Schedule -ne 'Backward')){ throw 'One pass is an option of the one-weight-plane backward schedule.' }
    if($WeightPlanes -eq 1 -and $Schedule -eq 'Layer'){ throw 'One weight plane is a backward schedule option.' }
    $packets={ param([object[]]$Steps) $grouped=if($VectorPackets){ Group-HexagonPackets $Steps } else { $Steps }; $grouped }

    $fillPackets={ param([object[]]$Steps) $grouped=if(-not $VectorPackets){$Steps}elseif($RoundedKernels){Group-HexagonPackets $Steps -MaxInstructions 3 -Latency}else{Group-HexagonPackets $Steps -MaxInstructions 2}; $grouped }
    if($ControllerContact -and $Schedule -eq 'Layer'){ throw 'The controller contact is a backward schedule option.' }
    if($SeededNoise -and -not $Source){ throw 'Seeded noise is a source option.' }
    if(-not $PoolWait){ $PoolWait=if($Schedule -ne 'Layer'){'Spin'}else{'Futex'} }
    if($Schedule -ne 'Layer' -and ($Decoder -or ($Tail -and -not $Front) -or $RuntimeFrames -or $StopAfterStage -ge 0 -or
        $Kernels.Count -ne 3 -or $AdaInMode -ne 'Constants' -or ($BatchTiles -band ($BatchTiles-1)) -or $BatchTiles -lt 2 -or $BatchTiles -gt $HvxThreads)) {
        throw 'A depth-first schedule runs sections of three kernels and their mean with supplied AdaIN values, one tile per HVX thread (2 <= BatchTiles <= HvxThreads, a power of two).'
    }
    if($Schedule -ne 'Layer' -and ($Front -or $Whole) -and -not ($SuppliedSource -or $Source)){ throw 'A depth-first front reads supplied source streams (-SuppliedSource) or computes them (-Source).' }
    if($SuppliedSource -and -not ($Front -or $Whole)){ throw 'Supplied source streams feed a front (-Front or -Whole).' }
    if($SuppliedSource -and $Source){ throw 'Supplied source streams replace the computed source.' }
    if($SuppliedSource -and $Schedule -eq 'Layer'){ throw 'Supplied source streams feed a depth-first front.' }
    if($ControllerContact -and $Whole){ throw 'The controller contact runs one section.' }
    if($Schedule -ne 'Layer' -and $HvxThreads -lt 3){ throw 'Depth-first schedules dispatch over at least three HVX threads.' }
    if($RuntimeFrames -and ($Whole -or $Source -or $Decoder -or $Front -or $Tail -or $StopAfterStage -ge 0)) {
        throw 'Runtime frames currently admit complete residual stages only.'
    }
    if($ValidPcmSpans -and !($Whole -and $Source -and $Tail -and $Schedule -eq 'Backward' -and $ResidentSourceChannels.Count -gt 0)) {
        throw 'Valid PCM spans require the whole backward generator with a resident source and tail.'
    }
    if($DocumentStream){
        if(!$ValidPcmSpans -or !$HostCoefficients -or $PmuEvents){throw 'Document stream needs supplied coefficients and valid PCM spans.'}
        . (Join-Path $PSScriptRoot 'PowerML.ResidentPayload.ps1')
    }
    . (Join-Path $PSScriptRoot 'PowerML.ResBlockRun.ps1')
    foreach($file in '../kernels/Kokoro.GeneratorFront16.ps1','Kokoro.GeneratorTail16Run.ps1','../kernels/Kokoro.LeakyRelu16.ps1','../kernels/Kokoro.TailSpectrum16.ps1','../kernels/Kokoro.HmxConvPlanes.ps1','../kernels/Kokoro.PlaneCombine.ps1','../kernels/Kokoro.AdaInMoments16.ps1','../kernels/Kokoro.AdaInTurnsCoefficients.ps1','../kernels/Kokoro.AdaInSnakeTurns.ps1','../kernels/Kokoro.AdaInSnakeContinuous.ps1','../kernels/Kokoro.PlaneCombineContinuous.ps1','../kernels/Kokoro.BranchMean16.ps1','../hexagon/PowerML.DmaCopy.ps1','../kernels/Kokoro.StftWindow16.ps1','../kernels/Kokoro.StftPolar16.ps1','Kokoro.HarmonicStft16Run.ps1','../kernels/Kokoro.HarmonicSource16.ps1','Kokoro.HarmonicSource16Run.ps1','../kernels/Kokoro.HarPhaseMajor16.ps1','../kernels/Kokoro.AdaInLeaky16.ps1','../kernels/Kokoro.Decoder16.ps1','Kokoro.DecoderRun16.ps1') { . (Join-Path $PSScriptRoot $file) }
    if($Whole){
        if($StopAfterStage -ge 0 -or $Kernels.Count -ne 3){throw '-Whole runs both whole sections'}
        $upFramesWhole=[int](($Frames-1)/6); if(6*$upFramesWhole+1 -ne $Frames){throw 'Frames is not 6 m + 1'}
        $sections=@(@{Channels=256;Frames=$upFramesWhole;Front=$true;Tail=$false;Chained=$false;Suffix='_c256'},@{Channels=128;Frames=$Frames;Front=$true;Tail=$true;Chained=$true;Suffix='_c128'})
        if($Source){
            $chunkTilesOfSource=if($Schedule -ne 'Layer'){$SourceChunkTiles}else{0}
            $sourceFrames=$Frames; $sourceLayout=Get-KokoroHarmonicSource16Layout -Frames $sourceFrames -ChunkTiles $chunkTilesOfSource
            $tiles60=$sourceLayout.Tiles; $tiles10=[int][math]::Ceiling(($upFramesWhole+1)/32)
            $har60At=0L; $harPmAt=[long]([math]::Ceiling(2L*$tiles60*4096/4096)*4096); $sourceDdrBytes=[long]([math]::Ceiling(($harPmAt+2L*$tiles10*16384)/4096)*4096)
            $sections[0].HarReg=25; $sections[0].HarAt=$harPmAt; $sections[1].HarReg=25; $sections[1].HarAt=$har60At
        }
        if($Decoder){ if(-not $Source){throw '-Decoder needs -Whole -Source'}; $decIn=[int]((($Frames-1)/6)/20); if(20*$decIn -ne ($Frames-1)/6){throw 'The 10x frames are not 20 decoder frames each'}; $decLayout=Get-KokoroDecoder16Layout -Frames $decIn; $decSlot=$sourceDdrBytes; $sourceDdrBytes+=[long]([math]::Ceiling($decLayout.OutputBytes/4096)*4096) }
    } elseif($Source){ throw '-Source needs -Whole'
    } else { $sections=@(,@{Channels=$Channels;Frames=$Frames;Front=[bool]$Front;Tail=[bool]$Tail;Chained=$false;Suffix=''}) }
    # Span plan (depth-first with supplied sources). Per span: the 256-channel front's decoder tiles [D0, D1) and
    # slow-input tiles [In0, In1); the chunked section's steps [J0, J1); the 128-channel front's slow tiles [S0, S1) and
    # fast-input tiles [F0, F1); the 128-channel section's steps [K0, K1); the tail's tiles [T0, T1). A stage takes
    # what its upstream has finished: a step needs its block's input, a section's mean lags its steps by three tiles,
    # a front needs one mean tile of right halo and the tail two. At the end of the input every stage finishes.
    $spanMode=$Schedule -ne 'Layer' -and ($SuppliedSource -or $Source)
    $spans=@()
    if($spanMode){
        if($sections[0].Channels -ne 256 -or ($SpanTiles % 10) -or ($SpanTiles % $BatchTiles)){throw 'Spans start at the 256-channel section and hold whole decoder tiles and whole blocks.'}
        $slowFrames=$sections[0].Frames; $decFramesAll=[int]($slowFrames/10); $decTilesAll=[int][math]::Ceiling($decFramesAll/32)
        $slowTiles=[int][math]::Ceiling($slowFrames/32); $slowSteps=[int][math]::Ceiling(($slowTiles+3)/$BatchTiles); $mainSteps=[int][math]::Ceiling(($slowTiles+3)/$slowBatch)
        $two=$sections.Count -gt 1
        if($two){ $fastTiles=[int][math]::Ceiling($sections[1].Frames/32); $fastSteps=[int][math]::Ceiling(($fastTiles+3)/$BatchTiles); if([int][math]::Ceiling(($slowFrames+1)/32) -ne $slowTiles){throw 'The 256-channel mean does not cover the ups[1] input tiles'} }
        $perSpan=$SpanTiles/10; $reached=[ordered]@{D=0;In=0;J=0;S=0;F=0;K=0;T=0;C=0;R=0;G=0;H=0}
        for($k=0;;$k++){
            $d1=[math]::Min($decTilesAll,$perSpan*($k+1)); $in1=if($d1 -eq $decTilesAll){$slowTiles}else{10*$d1}
            $j1=if($in1 -eq $slowTiles){$mainSteps}else{[int][math]::Floor($in1/$slowBatch)}
            $mean0=if($j1 -eq $mainSteps){$slowTiles}else{[math]::Max(0,$slowBatch*$j1-3)}
            $span=[ordered]@{Index=$k;D0=$reached.D;D1=$d1;In0=$reached.In;In1=$in1;J0=$reached.J;J1=$j1}
            if($two){
                $s1=if($mean0 -eq $slowTiles){$slowTiles}else{[math]::Max(0,$mean0-1)}; $f1=if($s1 -eq $slowTiles){$fastTiles}else{6*$s1}
                $k1=if($f1 -eq $fastTiles){$fastSteps}else{[int][math]::Floor($f1/$BatchTiles)}
                $mean1=if($k1 -eq $fastSteps){$fastTiles}else{[math]::Max(0,$BatchTiles*$k1-3)}; $t1=if($mean1 -eq $fastTiles){$fastTiles}else{[math]::Max(0,$mean1-2)}
                $span+=[ordered]@{S0=$reached.S;S1=$s1;F0=$reached.F;F1=$f1;K0=$reached.K;K1=$k1;T0=$reached.T;T1=$t1}
                $reached.S=$s1; $reached.F=$f1; $reached.K=$k1; $reached.T=$t1
            }
            if($Source){
                # Computed sources: noise_res.0 steps [R0, R1) on noise_convs.0 tiles [C0, C1), far enough to give the
                # 256-channel front its source tiles (a step's output lags its input three tiles); likewise
                # noise_res.1 steps [H0, H1) on noise_convs.1 tiles [G0, G1) for the 128-channel front.
                $r1=if($in1 -eq $slowTiles){$slowSteps}else{[math]::Min($slowSteps,[int][math]::Ceiling(($in1+3)/$BatchTiles))}
                $c1=if($r1 -eq $slowSteps){$slowTiles}else{[math]::Min($slowTiles,$BatchTiles*$r1)}
                if($SkipPairs){ $r1=0; $c1=$in1 }   # no noise_res.0: the front takes noise_convs.0's tiles as they are
                $span+=[ordered]@{C0=$reached.C;C1=$c1;R0=$reached.R;R1=$r1}; $reached.C=$c1; $reached.R=$r1
                if($two){
                    $h1=if($f1 -eq $fastTiles){$fastSteps}else{[math]::Min($fastSteps,[int][math]::Ceiling(($f1+3)/$BatchTiles))}
                    $g1=if($h1 -eq $fastSteps){$fastTiles}else{[math]::Min($fastTiles,$BatchTiles*$h1)}
                    $span+=[ordered]@{G0=$reached.G;G1=$g1;H0=$reached.H;H1=$h1}; $reached.G=$g1; $reached.H=$h1
                }
            }
            $spans+=[pscustomobject]$span; $reached.D=$d1; $reached.In=$in1; $reached.J=$j1
            if(($two -and $reached.T -eq $fastTiles) -or (-not $two -and $reached.J -eq $mainSteps)){ break }
        }
    }
    # The 128-channel span front's piece: the 256-channel mean tiles of one x tile (ups[0] makes 10 of each).
    $frontPieceTiles=10
    if($SpanEndFromProducer -and -not $InputRingOnly){ throw 'The run-time end needs -InputRingOnly.' }
    if($InputRingOnly -and -not $PcmRing){ throw 'The ring-only input needs -PcmRing.' }
    if($PcmRing -and (-not $InputRingMailbox -or $ValidPcmSpans -or $DocumentStream)){ throw 'The PCM ring needs -InputRingMailbox, without -ValidPcmSpans or -DocumentStream.' }
    if($LevelBanks -and -not ($InputRingMailbox -and $RoundedKernels -and $OnePass -and $TallBlocks -and $MatrixThread -and $Brigade -and $HostCoefficients) -or ($LevelBanks -and $ControllerContact)){ throw 'Level banks need -InputRingMailbox and the rounded generator with all its options.' }
    if($JoinedTail -and -not ($Tail -and $WorkspaceWindows -and $RoundedKernels -and $MatrixThread -and $Brigade) -or ($JoinedTail -and ($ValidPcmSpans -or $DocumentStream))){ throw 'The joined tail needs -Tail -WorkspaceWindows and the rounded generator with all its options, without -ValidPcmSpans or -DocumentStream.' }
    if($SkipPairs -and -not ($spanMode -and $Source -and $sections.Count -eq 2 -and $MatrixThread -and $FoldGroups -and $WeightPlanes -eq 1 -and $ResidentSourceChannels -contains 128)){ throw 'Leaving out pairs is an option of the whole rounded voice generator in spans.' }
    if($SpanClock -and -not $InputRingMailbox){ throw 'The span clock needs -InputRingMailbox.' }
    if($InputRingMailbox -and (-not $InputRing -or $InputRingSelfFeed)){ throw 'The ring mailbox needs -InputRing without -InputRingSelfFeed.' }
    if($StreamSeeds -and -not $InputRingOnly){ throw '-StreamSeeds needs -InputRingOnly.' }
    if($InputRing -and -not ($SpanSource -and $WorkspaceWindows -and $SeededNoise)){ throw 'The input ring needs -SpanSource -WorkspaceWindows -SeededNoise.' }
    if($WorkspaceWindows -and (-not $spanMode -or $ExportFrontTensors)){ throw 'Workspace windows are a span option without exported front tensors.' }
    # Workspace plan (Layout.Workspace): each tensor one span stage hands to another, with every span's accesses, tiles
    # [First, End) in the tensor's own tiles, as the stages below make them (halos included; x and har are job inputs).
    # A span's origin is the lowest tile it touches; its carry is the tiles before it from its origin on (written, for a
    # workspace tensor): what a consumer still needs from earlier spans. Windowed tensors are addressed at tile - origin in
    # WindowTiles; elsewhere every origin is 0 (the whole tensor at its absolute tiles).
    $workspace=[ordered]@{}
    if($spanMode){
        $wsTensor={param([string]$name,[string]$producer,[string]$consumer,[int]$tileCount,[long]$bytesPerTile,[int]$haloBefore,[int]$haloAfter,[string]$role,[int]$of)
            $workspace[$name]=[pscustomobject]@{Tensor=$name;Producer=$producer;Consumer=$consumer;Tiles=$tileCount;TileBytes=$bytesPerTile;HaloBefore=$haloBefore;HaloAfter=$haloAfter
                Role=$role;Of=$of;Accesses=[Collections.Generic.List[object]]::new();Origins=$null;Carries=$null;Shifts=$null;WindowTiles=$tileCount;Windowed=$false;InteriorCarries=$null;MaxCarry=0} }
        $wsAdd={param([string]$name,[int]$wsAt,[string]$mode,[int]$first,[int]$end) if($end -gt $first){ $workspace[$name].Accesses.Add([pscustomobject]@{Span=$wsAt;Mode=$mode;First=$first;End=$end}) } }
        $wsBatch=$BatchTiles; $wsSlow=$slowTiles; $wsFast=if($two){$fastTiles}else{0}
        & $wsTensor 'x' 'decoder (job input)' 'front 256' $decTilesAll 32768 1 1 'Input' 0
        & $wsTensor 'Main256.Input' 'front 256' 'resblocks 0-2' $wsSlow 16384 0 0 'Main' 0
        & $wsTensor 'Main256.Final' 'resblocks 0-2 mean' $(if($two){'front 128'}else{'job output'}) $wsSlow 16384 1 1 'Main' 0
        if($Source){
            # Under -SpanSource each span lays out its own Har256 tiles (up to its fronts' last tile and halo), so the tensor is
            # a span product and can be windowed; its two planes are 16384 bytes a tile each.
            if($SpanSource){ & $wsTensor 'Har256' 'har layout (span source)' 'noise_convs 0' $wsSlow 32768 1 1 'Har' 0 }
            else { & $wsTensor 'Har256' 'harmonic source (before the spans)' 'noise_convs 0' $wsSlow 32768 1 1 'Input' 0 }
            & $wsTensor 'Source256.Input' 'noise_convs 0' 'noise_res 0' $wsSlow 16384 0 0 'Source' 0
            & $wsTensor 'Source256.Final' 'noise_res 0' 'front 256 add' $wsSlow 16384 0 0 'Source' 0
        }
        if($two){
            & $wsTensor 'Main128.Input' 'front 128' 'resblocks 3-5' $wsFast 8192 0 0 'Main' 1
            & $wsTensor 'Main128.Final' 'resblocks 3-5 mean' 'tail' $wsFast 8192 2 2 'Main' 1
            if($Source){
                # Under -SpanSource the source's pieces write har60 (Har128, two planes of 4096 bytes a tile) span by span:
                # the har layout and noise_convs 1 read it, so it can be windowed too.
                if($SpanSource){
                    if($tiles60 -ne $wsFast){ throw "The source makes $tiles60 har tiles where front 128 has $wsFast." }
                    & $wsTensor 'Har128' 'harmonic source (span pieces)' 'har layout, noise_convs 1' $wsFast 8192 1 1 'Har' 0 }
                else { & $wsTensor 'Har128' 'harmonic source (before the spans)' 'noise_convs 1' $wsFast 8192 1 1 'Input' 0 }
                & $wsTensor 'Source128.Input' 'noise_convs 1' 'noise_res 1' $wsFast 8192 0 0 'Source' 1
                & $wsTensor 'Source128.Final' 'noise_res 1' 'front 128 add' $wsFast 8192 0 0 'Source' 1
            }
        }
        # A section's steps [j0, j1) read their blocks of its input and write their tiles three back of its output.
        $wsSteps={param([string]$role,[int]$wsAt,[int]$j0,[int]$j1,[int]$count)
            if($j1 -le $j0){ return }
            $wsBatch=if($role -eq 'Main256'){$slowBatch}else{$BatchTiles}
            $wsLag=if($SkipPairs -and $role -eq 'Source128'){1}else{0}
            & $wsAdd "$role.Input" $wsAt 'Read' ([math]::Max(0,$wsBatch*$j0-$wsLag)) ([math]::Min($count,$wsBatch*$j1-$wsLag))
            & $wsAdd "$role.Final" $wsAt 'Write' ([math]::Max(0,$wsBatch*$j0-3)) ([math]::Min($count,$wsBatch*$j1-3)) }
        $wsHarDone=0; $wsSrcDone=0; $ringReads=[Collections.Generic.List[object]]::new()
        foreach($wsSpan in $spans){
            $wsAt=$wsSpan.Index
            if($Source){
                if($SpanSource){
                    # As $spanSourceNeed: the source piece, then the har layout of the new Har256 tiles from har60.
                    $wsHarNeed=[math]::Min($wsSlow,[int]$wsSpan.C1+1)
                    if($two){
                        $wsSrcNeed=[math]::Min($tiles60,[int]([math]::Ceiling([math]::Max([int]$wsSpan.G1+1,6*$wsHarNeed+1)/16.0)*16))
                        # The piece's pitch frames, as Add-KokoroHarmonicSource16JobSteps -F0Window takes them.
                        $ringF0=@(0,0)
                        if($wsSrcNeed -gt $wsSrcDone){
                            $rm0=[math]::Max(0L,160L*$wsSrcDone-64); $rm1=[math]::Min(64L*$sourceLayout.Blocks,160L*$wsSrcNeed+64)
                            $ringF0=@($(if($rm0 -lt 150){0}else{[int][math]::Floor(($rm0-150)/300)}),[math]::Min($sourceLayout.F0Frames,[int][math]::Floor(($rm1-1)/300)+3)) }
                        & $wsAdd 'Har128' $wsAt 'Write' $wsSrcDone $wsSrcNeed; $wsSrcDone=[math]::Max($wsSrcDone,$wsSrcNeed)
                        if($wsHarNeed -gt $wsHarDone){ & $wsAdd 'Har128' $wsAt 'Read' (6*$wsHarDone) ([math]::Min($tiles60,6*$wsHarNeed+1)) }
                    }
                    & $wsAdd 'Har256' $wsAt 'Write' $wsHarDone $wsHarNeed; $wsHarDone=[math]::Max($wsHarDone,$wsHarNeed) }
                & $wsAdd 'Har256' $wsAt 'Read' ([math]::Max(0,$wsSpan.C0-1)) ([math]::Min($wsSlow,$wsSpan.C1+1)); & $wsAdd 'Source256.Input' $wsAt 'Write' $wsSpan.C0 $wsSpan.C1
                & $wsSteps 'Source256' $wsAt $wsSpan.R0 $wsSpan.R1 $wsSlow
            }
            $ringX=if($wsSpan.D1 -gt $wsSpan.D0){@([math]::Max(0,$wsSpan.D0-1),[math]::Min($decTilesAll,$wsSpan.D1+1))}else{@(0,0)}
            $ringReads.Add([pscustomobject]@{Span=$wsAt;XFirst=$ringX[0];XEnd=$ringX[1];F0First=$(if($two -and $SpanSource){$ringF0[0]}else{0});F0End=$(if($two -and $SpanSource){$ringF0[1]}else{0})})
            if($wsSpan.D1 -gt $wsSpan.D0){
                & $wsAdd 'x' $wsAt 'Read' ([math]::Max(0,$wsSpan.D0-1)) ([math]::Min($decTilesAll,$wsSpan.D1+1))
                if($Source){ & $wsAdd $(if($SkipPairs){'Source256.Input'}else{'Source256.Final'}) $wsAt 'Read' (10*$wsSpan.D0) ([math]::Min($wsSlow,10*$wsSpan.D1)) }
                & $wsAdd 'Main256.Input' $wsAt 'Write' (10*$wsSpan.D0) ([math]::Min($wsSlow,10*$wsSpan.D1))
            }
            & $wsSteps 'Main256' $wsAt $wsSpan.J0 $wsSpan.J1 $wsSlow
            if(-not $two){ continue }
            if($Source){
                & $wsAdd 'Har128' $wsAt 'Read' ([math]::Max(0,$wsSpan.G0-1)) ([math]::Min($wsFast,$wsSpan.G1+1)); & $wsAdd 'Source128.Input' $wsAt 'Write' $wsSpan.G0 $wsSpan.G1
                & $wsSteps 'Source128' $wsAt $wsSpan.H0 $wsSpan.H1 $wsFast
            }
            if($wsSpan.S1 -gt $wsSpan.S0){
                & $wsAdd 'Main256.Final' $wsAt 'Read' ([math]::Max(0,$wsSpan.S0-1)) ([math]::Min($wsSlow,$wsSpan.S1+1))
                if($Source){ & $wsAdd 'Source128.Final' $wsAt 'Read' (6*$wsSpan.S0) ([math]::Min($wsFast,6*$wsSpan.S1)) }
                & $wsAdd 'Main128.Input' $wsAt 'Write' (6*$wsSpan.S0) ([math]::Min($wsFast,6*$wsSpan.S1))
            }
            & $wsSteps 'Main128' $wsAt $wsSpan.K0 $wsSpan.K1 $wsFast
            if($wsSpan.T1 -gt $wsSpan.T0){ & $wsAdd 'Main128.Final' $wsAt 'Read' ([math]::Max(0,$wsSpan.T0-2)) ([math]::Min($wsFast,$wsSpan.T1+2)) }
        }
        # The last section's final tensor is the job's output, kept whole, unless the tail consumes it inside the spans.
        $outputTensor=if($two){if($sections[1].Tail){''}else{'Main128.Final'}}else{'Main256.Final'}
        foreach($wsT in $workspace.Values){
            $wsN=$spans.Count; $wsO=[int[]]::new($wsN); $wsCarry=[int[]]::new($wsN); $wsShift=[int[]]::new($wsN); $wsWritten=if($wsT.Role -eq 'Input'){$wsT.Tiles}else{0}; $wsReach=0; $wsWindow=1; $wsPrev=0
            for($wsAt=0;$wsAt -lt $wsN;$wsAt++){
                $wsHere=@($wsT.Accesses | Where-Object Span -eq $wsAt)
                $wsO[$wsAt]=if($wsHere.Count){[int]($wsHere | Measure-Object First -Minimum).Minimum}else{$wsPrev}
                if($wsO[$wsAt] -lt $wsPrev){throw "Workspace tensor $($wsT.Tensor): span $wsAt starts before span $($wsAt-1)."}
                $wsCarry[$wsAt]=[math]::Max(0,[math]::Min($wsWritten,$wsReach)-$wsO[$wsAt]); $wsShift[$wsAt]=$wsO[$wsAt]-$wsPrev
                foreach($wsA in $wsHere){
                    if($wsA.Mode -eq 'Write'){ $wsWritten=[math]::Max($wsWritten,$wsA.End) }
                    elseif($wsA.End -gt $wsWritten){throw "Workspace tensor $($wsT.Tensor): span $wsAt reads tile $($wsA.End-1) before it is written."}
                    $wsWindow=[math]::Max($wsWindow,$wsA.End-$wsO[$wsAt]); $wsReach=[math]::Max($wsReach,$wsA.End)
                }
                $wsPrev=$wsO[$wsAt]
            }
            $wsT.Origins=$wsO; $wsT.Carries=$wsCarry; $wsT.Shifts=$wsShift; $wsT.MaxCarry=[int]($wsCarry | Measure-Object -Maximum).Maximum
            $wsT.InteriorCarries=@($(if($wsN -gt 2){$wsCarry[1..($wsN-2)]}) | Select-Object -Unique)
            if($WorkspaceWindows -and $wsT.Role -ne 'Input' -and $wsT.Tensor -ne $outputTensor){ $wsT.Windowed=$true; $wsT.WindowTiles=$wsWindow }
        }
    }
    # A windowed Har256 holds WindowTiles a plane, so the source's DDR ends there.
    $harPmTiles=$tiles10; $har60Tiles=$tiles60
    if($Source -and $spanMode -and $workspace['Har128'] -and $workspace['Har128'].Windowed){
        $har60Tiles=$workspace['Har128'].WindowTiles; $harPmAt=[long]([math]::Ceiling(2L*$har60Tiles*4096/4096)*4096); $sections[0].HarAt=$harPmAt
        $sourceDdrBytes=[long]([math]::Ceiling(($harPmAt+2L*$tiles10*16384)/4096)*4096) }
    if($Source -and $spanMode -and $workspace['Har256'].Windowed){
        $harPmTiles=$workspace['Har256'].WindowTiles; $sourceDdrBytes=[long]([math]::Ceiling(($harPmAt+2L*$harPmTiles*16384)/4096)*4096) }
    # A bound section's tensor (Input or Final) by its window: the tile offset of span k's origin (0 unless windowed).
    $wsOrigin={param([string]$name,[int]$k) $t=$workspace[$name]; if($t -and $t.Windowed){[long]$t.Origins[$k]}else{0L}}
    # A span stage's own range must be the plan's, inside the tensor's window.
    $wsCheck={param([string]$name,[int]$k,[string]$mode,[int]$first,[int]$end)
        $t=$workspace[$name]
        if(-not @($t.Accesses | Where-Object { $_.Span -eq $k -and $_.Mode -eq $mode -and $_.First -eq $first -and $_.End -eq $end }).Count){throw "Span $k ${name}: the stage's $mode of tiles [$first, $end) is not in the workspace plan."}
        $o=& $wsOrigin $name $k; if($first-$o -lt 0 -or $end-$o -gt $t.WindowTiles){throw "Span $k ${name}: tiles [$first, $end) leave the window."} }
    # Largest range of each span stage (VTCM is sized by them).
    $spanMax={param([string]$a,[string]$b) [int](@($spans | ForEach-Object { $_.$b-$_.$a }) | Measure-Object -Maximum).Maximum}
    # Depth-first layout of the bound section (dot-sourced at the end of $configure). Records and K/M/S of all 18 stages
    # stay in VTCM for the section; weights stay resident (Backward) or stream per stage (Chunked).
    $sectionLayout={
        $al={param([long]$v) [long]([math]::Ceiling($v/65536)*65536)}
        $tileStages=@(for($bb=0;$bb -lt $branches;$bb++){for($st=0;$st -lt 6;$st++){
            [pscustomobject]@{Branch=$bb;Stage=$st;Pair=[int][math]::Floor($st/2);Half=$st%2;Dilation=@(1,3,5)[[int][math]::Floor($st/2)]
                WeightOffset=$branchWeights[$bb]+$st*2L*$Channels*$Channels*$sectionKernels[$bb];WeightBytes=[long]$WeightPlanes*$Channels*$Channels*$sectionKernels[$bb];RecordOffset=$pBase+(6L*$bb+$st)*$recordBytes}}})
        $tilePlanes=4L+2*($WeightPlanes-1)
        $planesStride=& $al ($tilePlanes*$planeTiles*$tileBytes)
        # Shifts of the runtime ring addressing (the step in r17): block and tile bytes, tiles per block.
        $blockBytes=[long]$batch*$tileBytes; $blockShift=[int][math]::Round([math]::Log($blockBytes,2)); $batchShift=[int][math]::Round([math]::Log($batch,2)); $tileShift=[int][math]::Round([math]::Log($tileBytes,2))
    if($sectionSchedule -eq 'Backward'){
        # Planes first (inside the first 1 MiB); per stage and plane the branches' conv-input rings (two guard tiles,
        # then two blocks), each group inside one 1 MiB page; the input ring, the level and stage rings (three per pair,
        # one per branch), the mean, K/M/S, records and weights.
        $ringTiles=2*$batch; $ringBytes=[long]$ringTiles*$tileBytes; $fillBytes=($ringTiles+2L)*$tileBytes; $guardBytes=2L*$tileBytes
        $tileRegions=[ordered]@{}; $at=0L
        $tileRegions.Planes=$at; $at+=& $al ($branches*$planesStride)
        if($at -gt 1048576){throw 'HMX planes must lie in the first 1 MiB of VTCM.'}
        $fillAt=@{}
        # One weight plane at 128 channels: the matrix kernel reads no low window, so its rings are left out.
        $noLowRings=$MatrixThread -and $WeightPlanes -eq 1 -and $sfx -notlike '*_c256'
        foreach($plane in $(if($noLowRings){,'High'}else{'High','Low'})){ for($st=0;$st -lt 6;$st++){
            if([math]::Floor($at/1048576) -ne [math]::Floor(($at+$branches*$fillBytes-1)/1048576)){ $at=[long]([math]::Ceiling($at/1048576)*1048576) }
            $fillAt["$plane.$st"]=$at; $at+=$branches*$fillBytes } }
        # Its address stays valid for the shared bodies' unused argument.
        if($noLowRings){ for($st=0;$st -lt 6;$st++){ $fillAt["Low.$st"]=$fillAt["High.$st"] } }
        $at=& $al $at
        foreach($r in @(@('Input',$ringBytes),@('Levels',(3L*$branches*$ringBytes)),@('Stage',(3L*$branches*$ringBytes)),@('Mean',([long]$batch*$tileBytes)),@('Moments',(16L*$Channels)),@('Kms',$(if($LevelBanks){0L}else{6L*$branches*$kmsBytes})),@('Records',(6L*$branches*$recordBytes)),@('Controller',$(if($ControllerContact){$controllerBytes}else{0L})),@('Progress',128L))){ $tileRegions[$r[0]]=$at; $at+=& $al $r[1] }
        $tileWeightAt=[long[]]::new(6*$branches); foreach($g in $tileStages){ $tileWeightAt[6*$g.Branch+$g.Stage]=$at; $at+=$g.WeightBytes }
        if($LevelBanks){ $at=& $al $at; $tileRegions.Kms=$at; $at+=& $al (4L*6*$branches*$kmsBytes); $tileRegions.LevelTable=$at; $at+=128L }
        if($JoinedTail -and $sfx -ceq '_c128'){
            # The joined tail: conv_post's input and the spectrum as rings of eight tiles after two guard tiles (copies of
            # the last two), its weights and tables, and per hand the logits, combined samples and packed PCM of a tile.
            $at=& $al $at
            foreach($r in @(@('TailHigh',81920L),@('TailLow',81920L),@('TailSpectrum',40960L),@('TailSpectrumLow',40960L),@('TailWeights',172032L),@('TailTables',16384L),@('TailScratch',($batch*12288L)))){
                if([math]::Floor($at/1048576) -ne [math]::Floor(($at+$r[1]-1)/1048576)){ $at=[long]([math]::Ceiling($at/1048576)*1048576) }
                $tileRegions[$r[0]]=$at; $at+=& $al $r[1] } }
        $vtcmBytes=[math]::Max($vtcmBytes,(& $al $at))
        if($vtcmBytes -gt 8388608){throw 'The backward schedule does not fit VTCM.'}
    }
    if($sectionSchedule -eq 'Chunked'){
        # Planes first (inside the first 1 MiB); per plane the three branches' conv-input buffers (two history tiles, then
        # the block), each plane's group inside one 1 MiB page; per stage and plane the three branches' saved history
        # tiles; the input, level and stage rings (two blocks); the mean, K/M/S, records and one stage's weights.
        $ringTiles=if($tall){$batch+1}else{2*$batch}; $ringBytes=[long]$ringTiles*$tileBytes; $fillBytes=($batch+2L)*$tileBytes; $guardBytes=2L*$tileBytes
        $historyBytes=[long]$branches*$guardBytes
        $tileRegions=[ordered]@{}; $at=0L
        # With the brigade tall blocks have a third slot, past 1 MiB: only regions HMX reads must stay inside a VTCM page.
        $planesSlots=if($tall){if($Brigade){3}else{2}}else{$branches}
        $tileRegions.Planes=$at; $at+=& $al ($planesSlots*$planesStride)
        if($at-$(if($planesSlots -gt $branches -or ($tall -and $Brigade)){$planesStride}else{0L}) -gt 1048576){throw 'HMX planes must lie in the first 1 MiB of VTCM.'}
        $fillAt=@{}
        foreach($plane in $(if($tall){,'High'}else{'High','Low'})){
            if([math]::Floor($at/1048576) -ne [math]::Floor(($at+$branches*$fillBytes-1)/1048576)){ $at=[long]([math]::Ceiling($at/1048576)*1048576) }
            $fillAt[$plane]=$at; $at+=$branches*$fillBytes }
        # One pass reads no low plane; its address stays valid for the shared bodies' unused argument.
        if($tall){ $fillAt.Low=$fillAt.High }
        $at=& $al $at
        # One stage's branches of weight planes, branch b at streamAt[b].
        $streamAt=[long[]]::new($branches); $streamBytes=0L
        for($bb=0;$bb -lt $branches;$bb++){ $streamAt[$bb]=$streamBytes; $streamBytes+=$tileStages[6*$bb].WeightBytes }
        foreach($r in @(@('History',($(if($tall){6L}else{12L})*$historyBytes)),@('Input',$ringBytes),@('Levels',(3L*$branches*$ringBytes)),@('Stage',($(if($tall){1L}else{3L})*$branches*$ringBytes)),@('Mean',([long]$batch*$tileBytes)),@('Moments',(16L*$Channels)),@('Kms',$(if($LevelBanks){0L}else{6L*$branches*$kmsBytes})),@('Records',(6L*$branches*$recordBytes)),@('Controller',$(if($ControllerContact){$controllerBytes}else{0L})),@('Weights',$streamBytes))){ $tileRegions[$r[0]]=$at; $at+=& $al $r[1] }
        if($LevelBanks){ $at=& $al $at; $tileRegions.Kms=$at; $at+=& $al (4L*6*$branches*$kmsBytes); $tileRegions.LevelTable=$at; $at+=128L }
        $vtcmBytes=[math]::Max($vtcmBytes,(& $al $at))
        if($vtcmBytes -gt 8388608){throw "The chunked schedule needs $vtcmBytes bytes of VTCM."}
    }
    }
    # Span layout of the bound depth-first section (dot-sourced at the end of $configure). Its front's VTCM regions for
    # the largest span (used while no section state is in VTCM): the planes in the first 1 MiB, then each HMX source
    # inside one 1 MiB page. Its state, the VTCM bytes from the first ring to the last region the steps carry
    # (StateFrom, StateBytes), and the workspace slot it is saved to between spans.
    $spanSectionLayout={
        $overlapFronts=$RoundedKernels -and $HvxThreads -gt 1 -and $WeightPlanes -eq 1  # HMX convolves a batch while the other hands combine the last
        $frontRegions=[ordered]@{}; $at=0L; $al={param([long]$v) [long]([math]::Ceiling($v/65536)*65536)}
        $place={param([string]$regionName,[long]$regionBytes,[switch]$Hmx)
            if($Hmx -and [math]::Floor($at/1048576) -ne [math]::Floor(($at+$regionBytes-1)/1048576)){ $at=[long]([math]::Ceiling($at/1048576)*1048576) }
            $frontRegions[$regionName]=$at; $at+=& $al $regionBytes }
        if($front10){
            $n=$SpanTiles/10
            . $place Planes (6L*$frontStride); . $place Input (($n+2)*32768L); . $place High (($n+2)*32768L) -Hmx; . $place Low (($n+2)*32768L) -Hmx
            . $place PhaseA ($n*16384L); . $place PhaseB ($n*16384L); . $place Target ((10L*$n+1)*16384); . $place Sum (10L*$n*16384)
            . $place Weights 786432; . $place Tables 163840; if($RoundedKernels){ . $place WeightsNext 786432 }
            # The second planes take the input's place: only the leaky ReLU reads it, before the first convolution.
            if($overlapFronts -and ($n+2)*32768L -ge 6L*$frontStride){ $frontRegions['PlanesNext']=$frontRegions.Input }
        } elseif($Front){
            # One piece of the span's mean tiles at a time; the three phase pairs' weights resident for the span.
            $n=[math]::Min((& $spanMax 'S0' 'S1'),$frontPieceTiles)
            . $place Planes (6L*$frontStride); if($overlapFronts){ . $place PlanesNext (6L*$frontStride) }; . $place Input (($n+2)*16384L); . $place High (($n+2)*16384L) -Hmx; . $place Low (($n+2)*16384L) -Hmx
            . $place Phase ($n*16384L); . $place Target ((6L*$n+4)*8192); . $place Sum (6L*$n*8192)
            . $place Weights 393216 -Hmx; . $place Weights1 393216 -Hmx; . $place Weights2 393216 -Hmx; . $place Tables 65536
        }
        elseif($sec.Source){
            # noise_convs over a tile range in batches: har windows (a tile of halo each side), the sum, weights, tables.
            $harTile=if($Channels -eq 256){16384L}else{4096L}; $n=if($Channels -eq 256){& $spanMax 'C0' 'C1'}else{& $spanMax 'G0' 'G1'}
            . $place Planes (6L*$frontStride); . $place Window (($batch+2)*$harTile) -Hmx; . $place WindowLow (($batch+2)*$harTile) -Hmx
            if($RoundedKernels){ . $place WindowNext (($batch+2)*$harTile) -Hmx; . $place WindowLowNext (($batch+2)*$harTile) -Hmx }
            . $place Sum ([long]$n*$tileBytes); . $place Weights $(if($Channels -eq 256){393216L}else{49152L}); . $place Tables $(if($Channels -eq 256){163840L}else{65536L})
        }
        if($Front -or $sec.Source){ if($(if($frontRegions.Contains('PlanesNext')){[math]::Max($frontRegions.Planes,$frontRegions.PlanesNext)}else{$frontRegions.Planes})+6L*$frontStride -gt 1048576){throw 'Front planes must lie in the first 1 MiB of VTCM.'}; $vtcmBytes=[math]::Max($vtcmBytes,$at) }
        if($vtcmBytes -gt 8388608){throw "The span front needs $vtcmBytes bytes of VTCM."}
        $spanFront=$frontRegions
        if($sectionSchedule -eq 'Chunked'){ $stateFrom=$tileRegions.History; $stateBytes=$tileRegions.Weights-$tileRegions.History }
        else { $stateFrom=[long]($fillAt.Values | Measure-Object -Minimum).Minimum; $stateBytes=$tileWeightAt[-1]+$tileStages[-1].WeightBytes-$stateFrom }
        $stateSlot=[long]([math]::Ceiling($outputBytes/4096)*4096); $outputBytes=192+$stateSlot+$stateBytes
    }
    # Binds one section's sizes and offsets in this scope (dot-sourced). Inputs, weights and records start at the given
    # bases; the DDR workspace offsets (r25-relative, 4096-aligned base) are absolute.
    $configure={param($sec,[long]$ddrBase,[long]$inBase,[long]$wBase,[long]$pBase)
    $Channels=$sec.Channels; $Frames=$sec.Frames; $Front=[switch]$sec.Front; $Tail=[switch]$sec.Tail; $chained=$sec.Chained; $sfx=$sec.Suffix
    $sectionKernels=if($sec.ContainsKey('Kernels')){[int[]]$sec.Kernels}else{$Kernels}; $branches=$sectionKernels.Count; $withMean=$branches -eq 3
    if($Channels -ne 128 -and $Tail){throw '-Tail is 128-channel'}
    $front10=$Front -and $Channels -eq 256
    if($branches -eq 2){throw 'Two blocks have no stock combination here.'}
    if(-not $withMean -and $Tail){throw '-Tail follows the three-block stage'}
    # Tiles per block of this section, and per thread in a block.
    $tall=$TallBlocks -and $Channels -eq 256 -and -not $sec.Source; $batch=if($tall){$slowBatch}else{$BatchTiles}; $share=if($tall){2}else{1}
    $leveled=if($LevelBanks){'_lv'}else{''}
    $layout=Get-KokoroGenerator60x16Layout -Frames $Frames -BatchTiles $batch -Channels $Channels
    $harFromInput=-not $sec.ContainsKey('HarReg')
    $tileBytes=$layout.TileBytes; $recordBytes=$layout.RecordBytes; $blocksPerTile=$Channels/32; $kmsBytes=$(if($ControllerContact){20}else{12})*$Channels; $momentVectors=$Channels/8
    $tablesAt=32*$Channels; $ratiosAt=80*$Channels
    $tiles=$layout.Tiles; $tensorBytes=$layout.TensorBytes; $R=$layout.Regions; $planeStride=$layout.PlaneStride
    # The matrix thread's section: every tile of the eight-tile rings has its own matrix output slot.
    $pull=$MatrixThread -and $Channels -eq 128 -and (-not $sec.Source -or $ResidentSourceChannels -contains 128) -and $WeightPlanes -eq 1 -and $Schedule -eq 'Backward'
    # The stages this section runs. Without its middle pair noise_res.1 takes each input tile one step later, so its last pair and its
    # output keep their places: the first pair's level then stands where the middle one's did.
    $shortened=$SkipPairs -and $sfx -ceq '_n128'; $stageList=if($shortened){0,1,4,5}else{0..5}; $inputLag=if($shortened){1}else{0}
    $planeTiles=$(if($pull){8}else{$batch}); if($pull){ if($batch -ne 4 -or $ControllerContact){throw 'The matrix thread serves blocks of four tiles without controller input.'}; $planeStride=8L*$tileBytes }
    # The fronts and noise convolutions keep the common block size, whatever this section's own.
    $frontStride=[long]$BatchTiles*$tileBytes
    $offResidual=$R.Residual.Offset; $offConv=$R.ConvOutput.Offset; $offWin=$R.Window.Offset; $offLow=$R.WindowLow.Offset; $offPlanes=$R.Planes.Offset; $offWeights=$R.Weights.Offset
    $offSmall=$R.Small.Offset; $offParams=$offSmall+$layout.Small.Parameters; $offMoments=$offSmall+$layout.Small.Moments; $offInputMoments=$offSmall+$layout.Small.InputMoments; $offKms=$offSmall+$layout.Small.Kms
    $privateMoments=@(0,0,1,2) | ForEach-Object { $offSmall+$layout.Small.PrivateMoments+16*$Channels*$_ }
    $branchWeights=[long[]]::new($branches); $weightBytes=$wBase
    for($b=0;$b -lt $branches;$b++){ $branchWeights[$b]=$weightBytes; $weightBytes+=6L*2*$Channels*$Channels*$sectionKernels[$b] }
    $parameterBytes=$pBase+6*$branches*$recordBytes
    # Workspace slots: a windowed tensor's slot holds its window (Layout.Workspace), any other the whole tensor.
    $wsRole="$(if($sec.Source){'Source'}else{'Main'})$Channels"
    $inputSlotBytes=if($workspace["$wsRole.Input"].Windowed){[long]$workspace["$wsRole.Input"].WindowTiles*$tileBytes}else{$tensorBytes}
    $finalSlotBytes=if($workspace["$wsRole.Final"].Windowed){[long]$workspace["$wsRole.Final"].WindowTiles*$tileBytes}else{$tensorBytes}
    $stride=[int]([math]::Ceiling($tensorBytes/128)*128); $finalOffset=$ddrBase+$(if($spanMode){0L}else{2L*$stride}); $coefOffset=$finalOffset+$finalSlotBytes
    $scratchOffset=[long]([math]::Ceiling(($coefOffset+18*$kmsBytes)/4096)*4096); $outputBytes=192+$scratchOffset+131072
    $vtcmBytes=$(if($spanMode){0L}else{$layout.VtcmBytes}); $inputBytes=$inBase+$tensorBytes
    $r0Base=20; $r0Offset=$inBase
    if($front10){
        # 256-channel front (tools/New-KokoroGeneratorFront10x16Fixture.ps1): input buffer = decoder output (512-channel
        # croutons), then phase-major har high and low planes (256-channel tiles).
        if(-not $withMean -or $StopAfterStage -ge 0){throw '-Front feeds the whole three-block stage'}
        $decFrames=[int]($Frames/10); if(10*$decFrames -ne $Frames){throw 'Frames is not 10 m'}
        $decTiles=[int][math]::Ceiling($decFrames/32); $qPairs=[int][math]::Ceiling(($decFrames+1)/2); $decBytes=$decTiles*32768L
        $inputBytes=$inBase+$(if($Decoder){0L}else{$decBytes})+$(if($harFromInput -and -not $spanMode){2L*$tiles*$tileBytes}else{0L})
        if($harFromInput){ $harReg=20; $harAt=$inBase+$decBytes } else { $harReg=$sec.HarReg; $harAt=$sec.HarAt }
        $al64={param([long]$v) [long]([math]::Ceiling($v/65536)*65536)}
        if(-not $spanMode){
            $offFrontWeights=& $al64 $layout.VtcmBytes; $offFrontTables=$offFrontWeights+786432; $offUpA=$offFrontTables+163840; $offUpB=$offUpA+$decTiles*16384L
            $vtcmBytes=[math]::Max($vtcmBytes,(& $al64 ($offUpB+$decTiles*16384L)))
            $upHi=$R.Residual.Offset; $upLo=$upHi+($decTiles+2)*32768L
            if($upLo+($decTiles+2)*32768L -gt $R.Residual.Offset+$R.Residual.Bytes){throw 'ups[0] input planes exceed the residual region'}
            if([math]::Floor($upHi/4194304) -ne [math]::Floor(($upLo+($decTiles+2)*32768L-1)/4194304)){throw 'ups[0] input planes cross a 4 MiB VTCM boundary'}
            if((10*$qPairs+5)/16 -gt [math]::Floor($R.ConvOutput.Bytes/$tileBytes)){throw 'The interleave writes past the target region'}
        }
        # Spans keep only the section input in the workspace (no source slot).
        if($spanMode){ $noiseSlot=-1L; $r0Slot=[long]([math]::Ceiling(($scratchOffset+131072)/4096)*4096) }
        else { $noiseSlot=[long]([math]::Ceiling(($scratchOffset+131072)/4096)*4096); $r0Slot=$noiseSlot+[long]([math]::Ceiling($tensorBytes/4096)*4096) }
        $outputBytes=192+$r0Slot+$inputSlotBytes; $r0Base=25; $r0Offset=$r0Slot
        # -ExportFrontTensors: U, the upsampled input of the add, also parks in the workspace.
        $upsSlot=-1L; if($ExportFrontTensors){ $upsSlot=[long]([math]::Ceiling($outputBytes/4096)*4096); $outputBytes=192+$upsSlot+$tensorBytes }
    }
    elseif($Front){
        if(-not $withMean -or $StopAfterStage -ge 0){throw '-Front feeds the whole three-block stage'}
        if($batch % 2){throw '-Front needs an even batch (ups[1] batches are half as many 256-channel tiles)'}
        $upFrames=[int](($Frames-1)/6)+1; if(6*($upFrames-1)+1 -ne $Frames){throw 'Frames is not 6 m + 1'}
        $upTiles=[int][math]::Ceiling($upFrames/32); $upBatch=$batch/2
        # Chained (-Whole): the ups[1] input planes come from the 10x section, not the input buffer.
        $inputBytes=$inBase+$(if($harFromInput -and -not $spanMode){2L*$tiles*4096}else{0L})+$(if($chained){0L}else{2L*$upTiles*16384})
        if($harFromInput){ $harReg=20; $harAt=$inBase } else { $harReg=$sec.HarReg; $harAt=$sec.HarAt }
        $al64={param([long]$v) [long]([math]::Ceiling($v/65536)*65536)}
        if(-not $spanMode){
            $offFrontWeights=& $al64 $layout.VtcmBytes; $offFrontTables=$offFrontWeights+393216; $offUpPhase=$offFrontTables+65536
            $vtcmBytes=[math]::Max($vtcmBytes,(& $al64 ($offUpPhase+$upTiles*16384L)))
            if($R.Residual.Offset+2L*($upTiles+2)*16384 -gt 4194304){throw 'ups[1] input planes cross a 4 MiB VTCM boundary'}
            if(($tiles+4)*8192L -gt $R.ConvOutput.Bytes){throw 'The interleave needs four tiles of slack after the stage input'}
        }
        # Spans keep only the section input in the workspace (no source slot).
        if($spanMode){ $noiseSlot=-1L; $r0Slot=[long]([math]::Ceiling(($scratchOffset+131072)/4096)*4096) }
        else { $noiseSlot=[long]([math]::Ceiling(($scratchOffset+131072)/4096)*4096); $r0Slot=$noiseSlot+[long]([math]::Ceiling($tensorBytes/4096)*4096) }
        $outputBytes=192+$r0Slot+$inputSlotBytes; $r0Base=25; $r0Offset=$r0Slot
        # -ExportFrontTensors: U, the upsampled input of the add, also parks in the workspace.
        $upsSlot=-1L; if($ExportFrontTensors){ $upsSlot=[long]([math]::Ceiling($outputBytes/4096)*4096); $outputBytes=192+$upsSlot+$tensorBytes }
    }
    if($sec.Source){
        # A computed source (noise_res of section $sec.Of): its input is the noise_convs output its span front writes to
        # the workspace; its output (the source N the section's front adds) is its final tensor.
        $r0Slot=[long]([math]::Ceiling(($scratchOffset+131072)/4096)*4096); $outputBytes=192+$r0Slot+$inputSlotBytes; $r0Base=25; $r0Offset=$r0Slot
    }
    $tailWeightOffset=$weightBytes; $tailParameterOffset=$parameterBytes
    if($Tail){
        if($StopAfterStage -ge 0){throw '-Tail runs only after the whole stage'}
        $tailBatch=if($RoundedKernels){12}else{16}  # twelve tiles share evenly among three hands and four
        $tailLayout=Get-KokoroGeneratorTail16Layout -Frames $Frames -BatchTiles $tailBatch
        $vtcmBytes=[math]::Max($vtcmBytes,$tailLayout.VtcmBytes); $weightBytes+=172032; $parameterBytes+=16384
        $pcmOffset=[long]([math]::Ceiling($outputBytes/256)*256); $outputBytes=$(if($InputRingOnly){$pcmOffset}else{$pcmOffset+$tailLayout.OutputBytes-256})
    }
    if($front10){ $noiseWeightOffset=$weightBytes; $weightBytes+=6L*2*256*256*7; $frontWeightOffset=$weightBytes; $weightBytes+=196608L*2+10*786432L
        $noiseParameterOffset=$parameterBytes; $parameterBytes+=6*$recordBytes; $frontParameterOffset=$parameterBytes; $parameterBytes+=163840 }
    elseif($Front){ $noiseWeightOffset=$weightBytes; $weightBytes+=6L*32768*11; $frontWeightOffset=$weightBytes; $weightBytes+=1228800
        $noiseParameterOffset=$parameterBytes; $parameterBytes+=6*16384; $frontParameterOffset=$parameterBytes; $parameterBytes+=65536 }
    $controllerBytes=[long]([math]::Ceiling(4L*$tiles/128)*128)
    $sectionSchedule=if($Schedule -eq 'Layer'){'Layer'}elseif($sec.Source -and $ResidentSourceChannels -contains $Channels){'Backward'}elseif($Channels -eq 256 -or $sec.Source){'Chunked'}else{$Schedule}
    if($sectionSchedule -ne 'Layer'){ . $sectionLayout }
    if($spanMode -and $sectionSchedule -ne 'Layer'){ . $spanSectionLayout }
    }
    # Place each section after the previous one, then bind the first. VTCM is shared: the job requests the largest.
    $bases=[Collections.Generic.List[long[]]]::new(); $ddrAt=$(if($Source){$sourceDdrBytes}else{0L}); $inAt=0L; $wAt=0L; $pAt=0L; $vtcmTotal=0L
    # Weight regions by part: Main is the path from x to PCM, Source the branch fed only by the excitation. Resblock
    # stages are W8 two-plane records (high plane, then low plane, Channels^2 K bytes each).
    $weightRegions=[Collections.Generic.List[object]]::new()
    foreach($sec in $sections){
        $bases.Add([long[]]@($ddrAt,$inAt,$wAt,$pAt)); . $configure $sec $ddrAt $inAt $wAt $pAt
        $vtcmTotal=[math]::Max($vtcmTotal,$vtcmBytes)
        for($b=0;$b -lt $branches;$b++){$weightRegions.Add([pscustomobject]@{Name="resblocks.c$Channels.k$($sectionKernels[$b])";Part='Main';Format='ResblockW16';Channels=$Channels;Kernel=$sectionKernels[$b];Offset=$branchWeights[$b];Bytes=6L*2*$Channels*$Channels*$sectionKernels[$b]})}
        if($Tail){$weightRegions.Add([pscustomobject]@{Name='tail';Part='Main';Format='Tail';Channels=$Channels;Kernel=7;Offset=$tailWeightOffset;Bytes=172032L})}
        if($front10){
            $weightRegions.Add([pscustomobject]@{Name='noise_res.0';Part='Source';Format='ResblockW16';Channels=256;Kernel=7;Offset=$noiseWeightOffset;Bytes=6L*2*256*256*7})
            $weightRegions.Add([pscustomobject]@{Name='noise_convs.0';Part='Source';Format='Front';Channels=256;Kernel=12;Offset=$frontWeightOffset;Bytes=393216L})
            $weightRegions.Add([pscustomobject]@{Name='ups.0';Part='Main';Format='Front';Channels=256;Kernel=20;Offset=$frontWeightOffset+393216;Bytes=10*786432L})
        } elseif($Front){
            $weightRegions.Add([pscustomobject]@{Name='noise_res.1';Part='Source';Format='ResblockW16';Channels=128;Kernel=11;Offset=$noiseWeightOffset;Bytes=6L*32768*11})
            $weightRegions.Add([pscustomobject]@{Name='noise_convs.1';Part='Source';Format='Front';Channels=128;Kernel=1;Offset=$frontWeightOffset;Bytes=49152L})
            $weightRegions.Add([pscustomobject]@{Name='ups.1';Part='Main';Format='Front';Channels=128;Kernel=12;Offset=$frontWeightOffset+49152;Bytes=1179648L})
        }
        $ddrAt=[long]([math]::Ceiling(($outputBytes-192)/4096)*4096); $inAt=$inputBytes; $wAt=$weightBytes; $pAt=$parameterBytes
    }
    $totalInput=$inputBytes; $totalWeights=$weightBytes; $totalParameters=$parameterBytes; $totalOutput=$outputBytes
    if($Source){
        $sourceIn=$totalInput; $sourceW=$totalWeights; $sourceP=$totalParameters
        $weightRegions.Add([pscustomobject]@{Name='source.stft';Part='Source';Format='Stft';Channels=22;Kernel=20;Offset=$sourceW;Bytes=[long]$sourceLayout.WeightBytes})
        $totalInput+=$sourceLayout.InputBytes; $totalWeights+=$sourceLayout.WeightBytes; $totalParameters+=$sourceLayout.ParameterBytes
        # The phase-major gather uses VTCM from 0: both 60x har planes, then both phase-major planes.
        $gHi=0L; $gLo=[long]([math]::Ceiling($tiles60*4096/65536)*65536); $gPmHi=2*$gLo; $gPmLo=$gPmHi+[long]([math]::Ceiling($tiles10*16384/65536)*65536)
        $vtcmTotal=[math]::Max($vtcmTotal,$sourceLayout.VtcmBytes)
        if($spanMode){
            # Each input plane holds six fast tiles per slow tile plus one halo.
            # Each output plane uses four fast tiles' worth of bytes per slow tile.
            $harChunkTiles=8
            $largeChunkTiles=48
            $largeChunkBytes=2L*65536*([math]::Ceiling((6*$largeChunkTiles+1)/16.0)+[math]::Ceiling($largeChunkTiles/4.0))
            if(-not $RuntimeFrames -and $tiles10 -ge $largeChunkTiles -and $largeChunkBytes -le $vtcmTotal){$harChunkTiles=$largeChunkTiles}
            $vtcmTotal=[math]::Max($vtcmTotal,4L*65536*[math]::Ceiling((6*8+1)/16.0))
        }else{$vtcmTotal=[math]::Max($vtcmTotal,$gPmLo+$tiles10*16384L)}
        if($Decoder){ $decInOff=$totalInput; $decWOff=$totalWeights; $decPOff=$totalParameters; $totalInput+=$decLayout.InputBytes; $totalWeights+=$decLayout.WeightBytes; $totalParameters+=$(if($DecoderMoments -eq 'Constants'){$decLayout.ConstantsParameterBytes}else{$decLayout.ParameterBytes}); $vtcmTotal=[math]::Max($vtcmTotal,$decLayout.VtcmBytes) }
    }
    $bind={param([int]$i) $q=$bases[$i]; . $configure $sections[$i] $q[0] $q[1] $q[2] $q[3]}
    # Computed sources under spans: each fronted section's noise_res as a one-branch section of its own, appended so the
    # sections before keep their places; its weights and records are the layer job's noise_res ones.
    $sourceSectionOf=@{}
    if($spanMode -and $Source){
        $mainSections=$sections.Count
        for($i=0;$i -lt $mainSections;$i++){
            . $bind $i
            if(-not $Front){ continue }
            $sections+=,@{Channels=$Channels;Frames=$Frames;Front=$false;Tail=$false;Chained=$false;Suffix="_n$Channels";Source=$true;Of=$i;Kernels=@($(if($front10){7}else{11}))
                NoiseWeights=$noiseWeightOffset;NoiseRecords=$noiseParameterOffset;HarReg=$harReg;HarAt=$harAt;ConvWeights=$frontWeightOffset;ConvTables=$frontParameterOffset}
        }
        for($i=$mainSections;$i -lt $sections.Count;$i++){
            $bases.Add([long[]]@($ddrAt,0L,[long]$sections[$i].NoiseWeights,[long]$sections[$i].NoiseRecords)); . $bind $i
            $vtcmTotal=[math]::Max($vtcmTotal,$vtcmBytes); $ddrAt=[long]([math]::Ceiling(($outputBytes-192)/4096)*4096); $sourceSectionOf[[int]$sections[$i].Of]=$i
        }
        $totalOutput=$outputBytes
    }
    # Supplied source streams after the other inputs: one tensor of each fronted section's tiles (biased u16), in section
    # order. The workspace slot where each front parks its source tensor is recorded for every front (layer jobs export it).
    $sourceStreams=[Collections.Generic.List[object]]::new()
    for($i=0;$i -lt $sections.Count;$i++){
        . $bind $i
        if(-not $Front){ $sourceStreams.Add($null); continue }
        $sourceStreams.Add([pscustomobject]@{Section=$i;Channels=$Channels;Tiles=$tiles;Bytes=$tensorBytes;InputOffset=$(if($SuppliedSource){$totalInput}else{-1L});WorkspaceOffset=$noiseSlot;UpsWorkspaceOffset=$upsSlot;AddRatioOffset=$frontParameterOffset+$(if($front10){149504L}else{59392L});AddRatioForm=$(if($front10){'HalfwordVectors'}else{'Words'})})
        if($SuppliedSource){ $totalInput+=[long]([math]::Ceiling($tensorBytes/128)*128) }
    }
    $anyChunked=@(for($i=0;$i -lt $sections.Count;$i++){ . $bind $i; if($sectionSchedule -eq 'Chunked'){ $i } }).Count -gt 0
    $runtimeFramesOffset=$totalInput
    if($RuntimeFrames){$totalInput+=4}
    $validPcmOffset=$totalInput
    if($ValidPcmSpans){$totalInput+=4}
    if($DocumentStream){$totalInput+=4}
    # Input ring slots after the rest of the input: per slot the field tiles (32768 bytes each), then the pitch frames.
    $inputRingLayout=$null
    if($InputRing){
        $ringXBytes=32768L*[long](($ringReads | ForEach-Object { $_.XEnd-$_.XFirst } | Measure-Object -Maximum).Maximum)
        $ringF0Bytes=[long]([math]::Ceiling(4L*[long](($ringReads | ForEach-Object { $_.F0End-$_.F0First } | Measure-Object -Maximum).Maximum)/128)*128)
        $ringSeedBytes=if($StreamSeeds){128L}else{0L}; $ringSlotBytes=[long]([math]::Ceiling(($ringXBytes+$ringF0Bytes+$ringSeedBytes)/4096)*4096); $ringReg=20
        $ringMailboxAt=-1L; $fieldBytes=$totalInput; $fieldSourceIn=$sourceIn
        if($InputRingOnly){
            # The field leaves the input buffer: the mailbox at 0, the slots from 4096. The source finds its seeds, which it
            # reads at InputOffset + F0Bytes, at mailbox byte 64 (it reads nothing else there in a ring).
            $ringMailboxAt=0L; $ringAt=4096L; $totalInput=$ringAt+$InputRing*$ringSlotBytes; $sourceIn=64L-$sourceLayout.F0Bytes
        }
        elseif(-not $InputRingSelfFeed){ $ringAt=[long]([math]::Ceiling(($totalInput+$(if($InputRingMailbox){256}else{0}))/4096)*4096); $totalInput=$ringAt+$InputRing*$ringSlotBytes; if($InputRingMailbox){ $ringMailboxAt=$ringAt-256 } }
        $pcmRingAt=-1L; $pcmSlotBytes=0L
        if($PcmRing){
            $pcmSlotBytes=[long]([math]::Ceiling((320L*(($spans | ForEach-Object { $_.T1-$_.T0 } | Measure-Object -Maximum).Maximum))/4096)*4096)
            $pcmRingAt=$totalInput; $totalInput+=$InputRing*$pcmSlotBytes
        }
        # A level slot: the 256 channels' table (32 bytes), the 128 channels', then from 128 four banks of each part: the 256 and
        # the 128 section's 18 sites, noise_res.0's and noise_res.1's 6. A part uses the table of its channels.
        $levelRingAt=-1L; $levelSlotBytes=0L; $levelBankBytes=@((18L*12*256),(18L*12*128),(6L*12*256),(6L*12*128)); $levelBanksAt=[long[]]@(128,0,0,0); foreach($q in 1,2,3){ $levelBanksAt[$q]=$levelBanksAt[$q-1]+4*$levelBankBytes[$q-1] }
        if($LevelBanks){ $levelSlotBytes=[long]([math]::Ceiling(($levelBanksAt[3]+4*$levelBankBytes[3])/4096)*4096); $levelRingAt=$totalInput; $totalInput+=$InputRing*$levelSlotBytes }
        $inputRingLayout=[pscustomobject]@{Levels=$(if($LevelBanks){[pscustomobject]@{At=$levelRingAt;SlotBytes=$levelSlotBytes;TableAt=@(0L,32L,0L,32L);BanksAt=$levelBanksAt;BankBytes=$levelBankBytes;Banks=4}}else{$null});Slots=$InputRing;At=$ringAt;SlotBytes=$ringSlotBytes;XBytes=$ringXBytes;F0Bytes=$ringF0Bytes;SourceInputOffset=$fieldSourceIn;MailboxAt=$ringMailboxAt;PcmAt=$pcmRingAt;PcmSlotBytes=$pcmSlotBytes
            FieldBytes=$(if($InputRingOnly){$fieldBytes}else{0L});FieldSeeds=$(if($InputRingOnly){$fieldSourceIn+$sourceLayout.F0Bytes}else{-1L});SeedsAt=$(if($StreamSeeds){$ringXBytes+$ringF0Bytes}else{-1L});IndexBaseAt=$(if($StreamSeeds){$ringMailboxAt+72}else{-1L})
            PcmSpans=@($(if($PcmRing){ foreach($one in $spans){ [pscustomobject]@{T0=$one.T0;T1=$one.T1} } }));Spans=@($ringReads)}
    }
    # Self-feed copies: whole input to span k's slot at a given place, in pieces through VTCM at 0.
    $feedPiece=65536L
    $feedCopy={param([long]$from,[long]$within,[long]$bytes)
        for($w=0L;$w -lt $bytes;$w+=$feedPiece){ $n=[math]::Min($feedPiece,$bytes-$w)
            & $dma 18 0 20 ($from+$w) $n; $at=$s.Count; & $dma $ringReg (& $ringSlot $span.Index ($within+$w)) 18 0 $n; & $ringTag ($at+3) ($within+$w) } }
    # A ring immediate: span k's slot address, tagged so the span loop takes it as base + (r16 & (slots - 1)) * slot bytes.
    $ringSlot={param([int]$k,[long]$within) [long]($ringAt+($k % $InputRing)*$ringSlotBytes+$within)}
    $ringTag={param([int]$at,[long]$within) if($s[$at].Op -cne 'lo'){throw "Ring tag at step $at is not an immediate."}; $s[$at].Ring=@{Base=($ringAt+$within);SlotBytes=$ringSlotBytes;Slots=$InputRing} }
    # Site tables live in DDR. Only the active site's ratios occupy the existing
    # moments scratch; K/M/S retain their existing addresses and extent.
    $siteByRecord=[Collections.Generic.Dictionary[long,object]]::new()
    $momentSites=[Collections.Generic.List[object]]::new(); $momentAt=0L; $kmsAt=0L
    $constantsTableOffset=$totalParameters
    for($section=0;$section -lt $sections.Count;$section++){
        . $bind $section
        if($sections[$section].Source){ continue }
        $siteBlocks=@(for($bb=0;$bb -lt $branches;$bb++){@{Module='resblocks';Block=$(if($Channels -eq 256){$bb}else{3+$bb});Record=$pBase+6L*$bb*$recordBytes}})
        if($Front){$siteBlocks+=@{Module='noise_res';Block=$(if($front10){0}else{1});Record=$noiseParameterOffset}}
        foreach($siteBlock in $siteBlocks){for($st=0;$st -lt 6;$st++){
            $site=[pscustomobject]@{Index=$momentSites.Count;Name="generator.$($siteBlock.Module).$($siteBlock.Block).stage$st";
                Module=$siteBlock.Module;Block=$siteBlock.Block;Stage=$st;Width=$Channels;Frames=$Frames;
                Offset=$momentAt;Bytes=16L*$Channels;KmOffset=$kmsAt;KmBytes=12L*$Channels;
                RecordOffset=$siteBlock.Record+$st*$recordBytes;KmLayout='Turns'}
            $momentSites.Add($site); $siteByRecord.Add([long]$site.RecordOffset,$site)
            $momentAt+=$site.Bytes; $kmsAt+=$site.KmBytes
        }}
    }
    $sourceCarrySlot=-1L
    if($SpanSource){ $sourceCarrySlot=[long]([math]::Ceiling($totalOutput/4096)*4096); $totalOutput=$sourceCarrySlot+4096 }
    if($InputRing -and $InputRingSelfFeed){ $ringReg=25; $ringAt=[long]([math]::Ceiling($totalOutput/4096)*4096); $totalOutput=$ringAt+$InputRing*$ringSlotBytes; $inputRingLayout.At=$ringAt }
    $exportOffset=[long]([math]::Ceiling($totalOutput/128)*128)
    if($AdaInMode -eq 'Export'){$totalOutput=$exportOffset+$momentAt+$kmsAt}
    if($AdaInMode -eq 'Constants'){$totalParameters+=$momentAt}
    if($HostCoefficients -and $AdaInMode -ne 'Constants'){throw 'HostCoefficients needs the Constants AdaIN mode.'}
    $hostCoefficientsOffset=$totalParameters
    if($HostCoefficients){$totalParameters+=$kmsAt}
    if($DocumentStream){
        $streamTablesOffset=[long]([math]::Ceiling($totalInput/128.0)*128)
        $streamPcmOffset=$streamTablesOffset+$totalParameters
        $streamSlotBytes=[long]([math]::Ceiling((128+$streamPcmOffset+320*$fastTiles)/4096.0)*4096)
    }
    # Controller contact inputs: per stage P_K[C] then P_M[C] (int32), then one controller word per tile.
    $contactOffset=$totalParameters
    if($ControllerContact){$totalParameters+=18L*8*$Channels+$controllerBytes}
    . $bind 0
    $vtcmBytes=$vtcmTotal

    $s=[Collections.Generic.List[hashtable]]::new()
    $calls=[Collections.Generic.List[object]]::new()
    $imm={param([int]$r,[long]$v) $u=$v -band 0xffffffffL;$s.Add(@{Op='lo';x=$r;i=($u -band 65535)});$s.Add(@{Op='hi';x=$r;i=($u -shr 16)})}
    $ptr={param([int]$r,[int]$baseReg,[long]$offset) $offsetReg=if($r -eq $baseReg){15}else{$r}; & $imm $offsetReg $offset;$s.Add(@{Op='add';d=$r;s=$baseReg;t=$offsetReg}) }
    $call={param([string]$label) $pc=@{Op='add-pc';d=14;i=0};$lo=@{Op='lo';x=15;i=0};$hi=@{Op='hi';x=15;i=0};$s.Add($pc);$s.Add($lo);$s.Add($hi);$s.Add(@{Op='add';d=14;s=14;t=15});$s.Add(@{Op='callr';s=14});$calls.Add(@{pc=$pc;low=$lo;high=$hi;label=$label})}
    $addr={param([int]$r,[string]$target) $pc=@{Op='add-pc';d=$r;i=0};$lo=@{Op='lo';x=15;i=0};$hi=@{Op='hi';x=15;i=0};$s.Add($pc);$s.Add($lo);$s.Add($hi);$s.Add(@{Op='add';d=$r;s=$r;t=15});$calls.Add(@{pc=$pc;low=$lo;high=$hi;label=$target})}
    $label={ $script:__u16++; "g16_$($script:__u16)" }
    $script:__u16=0
    $padBodies=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $liveFrames={param([int]$r)
        & $ptr $r 20 $runtimeFramesOffset; $s.Add(@{Op='load';d=$r;s=$r;Offset=0})
        & $imm 13 $Frames; $s.Add(@{Op='min';d=$r;s=$r;t=13}); $s.Add(@{Op='imm';d=13;i=2}); $s.Add(@{Op='max';d=$r;s=$r;t=13})
    }
    $padCapacity={param([long]$off,[int]$firstTile,[int]$tileCount,[int]$value)
        if(-not $RuntimeFrames){return}
        & $liveFrames 5
        & $imm 13 (32*$firstTile); $s.Add(@{Op='sub';d=5;s=5;t=13})
        $s.Add(@{Op='imm';d=13;i=0}); $s.Add(@{Op='max';d=5;s=5;t=13})
        & $imm 13 (32*$tileCount); $s.Add(@{Op='min';d=5;s=5;t=13})
        & $ptr 0 18 $off; & $imm 6 $tileCount
        $name="body_padcapacity_${Channels}_$value"
        [void]$padBodies.Add("$Channels,$value")
        & $call $name
    }
    $jump={param([string]$target) $s.Add(@{Op='eq';d=0;s=0;t=0}); $s.Add(@{Op='jump-p';u=0;Label=$target}) }

    # Performance counters (as Kokoro.Generator60xResidentRun.ps1; record at r25 + scratch).
    $pmuCategories=@('Setup','Dma','Coefficients','AdaInSnake','HmxConv','Combine','Moments','Mean','Sync','TileFix')
    $pmuCategories+=@('Source','Decoder','Tail','Boundary','Lockstep')
    $pmuStages=@('Setup','Decoder','Source','HarLayout','Front256','Noise256','Ups256','Res256_0','Res256_1','Res256_2','Mean256','Front128','Noise128','Ups128','Res128_0','Res128_1','Res128_2','Mean128','Tail','Exit','Main128')
    $pmuCategories+=@($pmuStages | ForEach-Object {"Stage.$_"})
    $pmuCategories+=@('Unmarked')
    # All events zero: only the clocks are read, and the performance counters are left alone.
    $pmuCounters=[bool]@($PmuEvents | Where-Object { $_ }).Count
    $pmuStage=[string[]]@('Setup')
    $pmuOffset=$scratchOffset
    # Per-site records use unused scratch between the pool and its stacks.
    $pmuSiteOffset=8192; $pmuSites=@(); $pmuSiteRecordCount=0
    if($PmuEvents){
        $pmuAst=[Management.Automation.Language.Parser]::ParseFile($PSCommandPath,[ref]$null,[ref]$null)
        $pmuCommands=@($pmuAst.FindAll({param($node) $node -is [Management.Automation.Language.CommandAst] -and
            $node.CommandElements[0] -is [Management.Automation.Language.VariableExpressionAst]},$true))
        $pmuSites=@(foreach($command in $pmuCommands){
            if($command.CommandElements[0].VariablePath.UserPath -cne 'mark' -or $command.CommandElements[1].Extent.Text -cne "'Unmarked'"){continue}
            $siteArgument=-1
            for($arg=0;$arg -lt $command.CommandElements.Count;$arg++){if($command.CommandElements[$arg] -is [Management.Automation.Language.CommandParameterAst] -and $command.CommandElements[$arg].ParameterName -ceq 'site'){$siteArgument=$arg+1;break}}
            if($siteArgument -lt 0){throw 'Unmarked PMU mark has no site index.'}
            $siteIndex=[int]$command.CommandElements[$siteArgument].SafeGetValue()
            $preceding=@($pmuCommands | Where-Object {$_.Extent.EndOffset -le $command.Extent.StartOffset -and $_.CommandElements[0].VariablePath.UserPath -cne 'mark'}) | Select-Object -Last 1
            if($siteIndex -eq 0){$preceding=$null}
            [pscustomobject]@{Index=$siteIndex;File=$PSCommandPath;
                MarkLine=$command.Extent.StartLineNumber;PrecedingLine=$(if($preceding){$preceding.Extent.StartLineNumber}else{$command.Extent.StartLineNumber});
                PrecedingStep=$(if($preceding){$preceding.Extent.Text}elseif($siteIndex -eq 0){'Caller Unmarked mark to syncht boundary (PMU instrumentation)'}else{'Block entry'})}
        })
        $pmuSites=@($pmuSites | Sort-Object Index)
        if($pmuSites.Count -eq 0 -or $pmuSites[0].Index -ne 0 -or (@($pmuSites.Index | Sort-Object -Unique).Count -ne $pmuSites.Count)){throw 'Unmarked PMU site indices must be unique and start at zero.'}
        # Keep indices stable when an optional source branch has no mark site.
        $pmuSiteRecordCount=1+$pmuSites[-1].Index
        if(256+64*$pmuCategories.Count -gt 4096 -or $pmuSiteOffset+64*$pmuSiteRecordCount -gt 60928){throw 'PMU records overlap the pool, the lockstep telemetry, the queued DMA descriptors or the stacks.'}
    }
    $mark={param([string]$category,[string]$nextStage='',[int]$site=-1)
        if(-not $PmuEvents -or $marksOff){return}
        $c=[array]::IndexOf($pmuCategories,$category); if($c -lt 0){throw "Unknown PMU category $category"}
        $stageIndex=[array]::IndexOf($pmuCategories,"Stage.$($pmuStage[0])"); if($stageIndex -lt 0){throw "Unknown PMU stage [$($pmuStage[0])] at $category $site $((Get-PSCallStack | Select-Object -First 4 | ForEach-Object ScriptLineNumber) -join ',')"}
        $recordOffset=256+64*$c
        if($category -ceq 'Unmarked'){if($site -cnotin $pmuSites.Index){throw 'Invalid Unmarked PMU site.'};$recordOffset=$pmuSiteOffset+64*$site}
        & $ptr 0 25 ($pmuOffset+$recordOffset); & $ptr 1 25 ($pmuOffset+256+64*$stageIndex); & $call 'body_pmu_mark'
        if($nextStage){$pmuStage[0]=$nextStage}
    }

    # HVX worker pool (as Kokoro.Generator60xResidentRun.ps1): block at r25 + scratch + 4096, stacks at
    # + 65536 - 4096 + 16384*k. Futex, HVX lock and unlock are the libqurt.a trap stubs (SDK 6.4.0.2
    # computev73 pic/libqurt.a 8e0ba5fd...); thread create/join/exit are imports.
    $poolOffset=$scratchOffset+4096; $stackOffset=$scratchOffset+65536
    # Queued DMA (-AsyncWeights): up to four transfers' descriptor pairs (64 bytes each) below the stacks, untouched while
    # in flight because the synchronous transfers use r24's slots.
    $queueOffset=$scratchOffset+61184
    # Lockstep telemetry (with PMU events): per lockstep thread k, 32 bytes at + 32 k of ticks summed over every stage of
    # every lockstep run: +0 waiting for the matrix lock, +4 holding it (the stage's convolutions), +8 waiting for the
    # neighbor's progress, +12 the fill, +16 the combine, +20 the mean and output transfer, +24 the input transfer;
    # +28 the interval's start tick (low word).
    $lockstepTelemetryOffset=$scratchOffset+60928
    # The matrix thread's ready list (-MatrixThread), in cached DDR for the locked accesses; its stack is at scratch + 24576.
    # +0 region number, +4 quit, +8 matrix body, +12 VTCM, +16 workspace; +64 next tile, +68 limit, +72 first tile; +128 a state
    # word per ring slot; +192 fills published per ring slot; +256 regions reached by hand k (+4 k); +320 regions left by the matrix thread.
    $listOffset=$scratchOffset+20480; $levelTableAt=$listOffset+384
    # Spin waits poll the pool between pause(#16) instructions.
    $poolPause=128
    $futexWait={param([int]$addrReg,[int]$valueReg) $s.Add(@{Op='addi';d=1;s=$valueReg;i=0}); $s.Add(@{Op='addi';d=0;s=$addrReg;i=0}); $s.Add(@{Op='imm';d=3;i=0}); $s.Add(@{Op='imm';d=4;i=-1}); $s.Add(@{Op='imm';d=5;i=-1}); $s.Add(@{Op='trap0';i=0x20}) }
    # Tile-parallel call: arguments are VTCM offsets (r18-relative); perTile ones advance 8192 bytes per tile.
    # With -Moments the second argument is the job's moments record: each worker accumulates into its own
    # zeroed 2048-byte record, added into the job's after the join (wrapping int32 sums, order-free).
    # Publish the next pool sequence and wake the workers; then wait until every worker has reported that sequence.
    $wake={
        $s.Add(@{Op='syncht'})
        & $ptr 6 25 $poolOffset; $s.Add(@{Op='load';d=0;s=6;Offset=0}); $s.Add(@{Op='addi';d=0;s=0;i=1}); $s.Add(@{Op='store';s=6;t=0;Offset=0})
        if($PoolWait -eq 'Futex'){ $s.Add(@{Op='addi';d=0;s=6;i=0}); & $imm 1 ($HvxThreads-1); $s.Add(@{Op='trap0';i=0x11}) }
    }
    $join={
        for($k=1;$k -lt $HvxThreads;$k++){
            $wait=& $label; $done=& $label
            $s.Add(@{Op='label';Name=$wait})
            & $ptr 6 25 ($poolOffset+64*$k); & $ptr 7 25 $poolOffset; $s.Add(@{Op='load';d=8;s=6;Offset=20}); $s.Add(@{Op='load';d=9;s=7;Offset=0})
            $s.Add(@{Op='eq';d=0;s=8;t=9}); $s.Add(@{Op='jump-p';u=0;Label=$done})
            if($PoolWait -eq 'Futex'){ $s.Add(@{Op='addi';d=6;s=6;i=20}); & $futexWait 6 8 } else { $s.Add(@{Op='pause';i=$poolPause}) }
            & $jump $wait
            $s.Add(@{Op='label';Name=$done})
        }
    }
    $parallel={param([string]$body,[object[]]$off,[bool[]]$perTile,[int]$count,[switch]$Moments,[long[]]$Strides)
        $n=$off.Count
        if($HvxThreads -eq 1 -or $count -lt 2){ for($i=0;$i -lt $n;$i++){ & $ptr $i 18 $off[$i] }; & $imm $n $count; & $call $body; return }
        $chunk=[int][math]::Ceiling($count/$HvxThreads)
        for($k=1;$k -lt $HvxThreads;$k++){
            $o=$k*$chunk; $c=[math]::Max(0,[math]::Min($chunk,$count-$o))
            if($c -gt 0 -and $Moments){ & $ptr 4 18 $privateMoments[$k]; $s.Add(@{Op='vxor';d=0;s=0;t=0}); for($v=0;$v -lt $momentVectors;$v++){$s.Add(@{Op='vstore';s=4;t=0;Offset=(128*($v%8))}); if($v%8 -eq 7 -and $v -lt $momentVectors-1){$s.Add(@{Op='addi';d=4;s=4;i=1024})}} }
            & $ptr 6 25 ($poolOffset+64*$k)
            if($c -gt 0){
                for($i=0;$i -lt $n;$i++){
                    $value = if($Moments -and $i -eq 1){ $privateMoments[$k] }
                             elseif($Strides){ $off[$i] + $o*$Strides[$i] }
                             elseif($perTile[$i]){ $off[$i] + $o*$tileBytes }
                             else{ $off[$i] }
                    & $ptr 0 18 $value
                    $s.Add(@{Op='store';s=6;t=0;Offset=(4*$i)})
                }
                # Offset 4 n is the count's slot below five arguments. At five it is the worker's report word (offset 20), which
                # the join reads: workers of a job with a chunked section take the count from slot 56 instead, and a count stored
                # at 20 could equal the pool sequence and end the join early. (Layer jobs keep their pinned emission.)
                & $imm 0 $c; if(-not ($anyChunked -and $n -ge 5)){ $s.Add(@{Op='store';s=6;t=0;Offset=(4*$n)}) }
                if($anyChunked -and $n -ge 5){ $s.Add(@{Op='store';s=6;t=0;Offset=56}) }
                & $addr 0 $body; $s.Add(@{Op='store';s=6;t=0;Offset=44})
            }
            & $imm 0 $c; $s.Add(@{Op='store';s=6;t=0;Offset=48})
        }
        & $wake
        for($i=0;$i -lt $n;$i++){ & $ptr $i 18 $off[$i] }; & $imm $n ([math]::Min($chunk,$count)); & $call $body
        & $join
        if($Moments){
            for($k=1;$k -lt $HvxThreads;$k++){
                if($k*$chunk -ge $count){ continue }
                for($half=0;$half -lt $momentVectors/8;$half++){
                    & $ptr 4 18 ($off[1]+1024*$half); & $ptr 5 18 ($privateMoments[$k]+1024*$half)
                    for($v=0;$v -lt 8;$v++){ $s.Add(@{Op='vload';d=0;s=4;Offset=(128*$v)}); $s.Add(@{Op='vload';d=1;s=5;Offset=(128*$v)}); $s.Add(@{Op='vadd-w';d=0;s=0;t=1}); $s.Add(@{Op='vstore';s=4;t=0;Offset=(128*$v)}) }
                }
            }
        }
    }
    # The other hands take the work and this thread goes on; $join before their output is read or the next hand-off.
    $parallelStart={param([string]$body,[object[]]$off,[int]$count,[long[]]$Strides)
        if($HvxThreads -lt 2 -or $off.Count -ge 5){ throw 'A started job needs other hands and at most four arguments.' }
        $n=$off.Count; $chunk=[int][math]::Ceiling($count/($HvxThreads-1))
        for($k=1;$k -lt $HvxThreads;$k++){
            $o=($k-1)*$chunk; $c=[math]::Max(0,[math]::Min($chunk,$count-$o)); & $ptr 6 25 ($poolOffset+64*$k)
            if($c){
                for($i=0;$i -lt $n;$i++){ & $ptr 0 18 ($off[$i]+$o*$Strides[$i]); $s.Add(@{Op='store';s=6;t=0;Offset=(4*$i)}) }
                & $imm 0 $c; $s.Add(@{Op='store';s=6;t=0;Offset=(4*$n)}); & $addr 0 $body; $s.Add(@{Op='store';s=6;t=0;Offset=44})
            }
            & $imm 0 $c; $s.Add(@{Op='store';s=6;t=0;Offset=48})
        }
        & $wake
    }
    $poolStart={
        if($HvxThreads -eq 1){return}
        & $ptr 4 25 $poolOffset; $s.Add(@{Op='vxor';d=0;s=0;t=0}); for($k=0;$k -lt 8;$k++){$s.Add(@{Op='vstore';s=4;t=0;Offset=(128*$k)})}
        if($MatrixLockApi){ & $ptr 6 25 ($poolOffset+512); $s.Add(@{Op='store';s=6;t=17;Offset=60}) }  # r17 is still the wrapper's
        & $ptr 6 25 $poolOffset; & $imm 0 0x4C4F4F50L; $s.Add(@{Op='store';s=6;t=0;Offset=8}); & $imm 0 $HvxThreads; $s.Add(@{Op='store';s=6;t=0;Offset=12})
        for($k=1;$k -lt $HvxThreads;$k++){
            & $ptr 6 25 ($poolOffset+64*$k); & $ptr 0 25 $poolOffset; $s.Add(@{Op='store';s=6;t=0;Offset=32})
            & $ptr 7 25 ($poolOffset+512+64*$k)
            & $imm 0 0x007F0000L; $s.Add(@{Op='store';s=7;t=0;Offset=16}); & $imm 0 0xFFFEFF00L; $s.Add(@{Op='store';s=7;t=0;Offset=20})
            & $imm 0 16384; $s.Add(@{Op='store';s=7;t=0;Offset=24}); & $ptr 0 25 ($stackOffset-4096+16384*$k); $s.Add(@{Op='store';s=7;t=0;Offset=28})
            $s.Add(@{Op='addi';d=0;s=6;i=24}); $s.Add(@{Op='addi';d=1;s=7;i=0}); & $addr 2 'hvx_worker'; $s.Add(@{Op='addi';d=3;s=6;i=0})
            $s.Add(@{Op='got-call';Import='qurt_thread_create';d=14})
            & $ptr 6 25 ($poolOffset+64*$k); $s.Add(@{Op='store';s=6;t=0;Offset=28})
        }
        if($MatrixThread){
            if($HvxThreads -ne 4){throw 'The matrix thread joins four HVX threads.'}
            if($PmuEvents -and $pmuSiteOffset+64*$pmuSiteRecordCount -gt 20480){throw 'PMU records overlap the ready list.'}
            & $ptr 4 25 $listOffset; $s.Add(@{Op='vxor';d=0;s=0;t=0}); for($k=0;$k -lt 4;$k++){$s.Add(@{Op='vstore';s=4;t=0;Offset=(128*$k)})}
            & $ptr 7 25 ($poolOffset+512+256); & $ptr 6 25 ($poolOffset+256)
            & $imm 0 0x007F0000L; $s.Add(@{Op='store';s=7;t=0;Offset=16}); & $imm 0 0xFFFEFF00L; $s.Add(@{Op='store';s=7;t=0;Offset=20})
            & $imm 0 16384; $s.Add(@{Op='store';s=7;t=0;Offset=24}); & $ptr 0 25 ($scratchOffset+24576); $s.Add(@{Op='store';s=7;t=0;Offset=28}); $s.Add(@{Op='syncht'})
            $s.Add(@{Op='addi';d=0;s=6;i=24}); $s.Add(@{Op='addi';d=1;s=7;i=0}); & $addr 2 'hmx_worker'; & $ptr 3 25 $listOffset
            $s.Add(@{Op='got-call';Import='qurt_thread_create';d=14})
            & $ptr 6 25 ($poolOffset+256); $s.Add(@{Op='store';s=6;t=0;Offset=28})
        }
    }
    $poolStop={
        if($HvxThreads -eq 1){return}
        & $ptr 6 25 $poolOffset; $s.Add(@{Op='imm';d=0;i=1}); $s.Add(@{Op='store';s=6;t=0;Offset=4}); $s.Add(@{Op='syncht'})
        $s.Add(@{Op='load';d=0;s=6;Offset=0}); $s.Add(@{Op='addi';d=0;s=0;i=1}); $s.Add(@{Op='store';s=6;t=0;Offset=0})
        $s.Add(@{Op='addi';d=0;s=6;i=0}); & $imm 1 ($HvxThreads-1); $s.Add(@{Op='trap0';i=0x11})
        for($k=1;$k -lt $HvxThreads;$k++){
            & $ptr 6 25 ($poolOffset+64*$k); $s.Add(@{Op='load';d=0;s=6;Offset=24}); $s.Add(@{Op='addi';d=1;s=6;i=36})
            $s.Add(@{Op='got-call';Import='qurt_thread_join';d=14})
            & $ptr 6 25 ($poolOffset+64*$k); $s.Add(@{Op='store';s=6;t=0;Offset=40})
        }
        if($MatrixThread){
            & $ptr 6 25 $listOffset; $s.Add(@{Op='imm';d=0;i=1}); $s.Add(@{Op='store';s=6;t=0;Offset=4}); $s.Add(@{Op='syncht'})
            $s.Add(@{Op='load';d=0;s=6;Offset=0}); $s.Add(@{Op='addi';d=0;s=0;i=1}); $s.Add(@{Op='store';s=6;t=0;Offset=0})
            $s.Add(@{Op='addi';d=0;s=6;i=0}); $s.Add(@{Op='imm';d=1;i=1}); $s.Add(@{Op='trap0';i=0x11})
            & $ptr 6 25 ($poolOffset+256); $s.Add(@{Op='load';d=0;s=6;Offset=24}); $s.Add(@{Op='addi';d=1;s=6;i=36}); $s.Add(@{Op='got-call';Import='qurt_thread_join';d=14})
        }
    }

    # DMA ledger (Layout.DmaLedger): bytes each run moves, by section, span and class, every transfer counted as often as
    # it runs ($dmaRepeat: loops multiply it while their body is emitted). The tail's own transfers are not included.
    $dmaLedger=[Collections.Generic.List[object]]::new(); $dmaRepeat=1L; $ledgerSpan='-'
    $ledgerAdd={param([string]$class,[long]$length) $dmaLedger.Add([pscustomobject]@{Section="$Channels$sfx";Span=$ledgerSpan;Class=$class;Count=$dmaRepeat;Bytes=$dmaRepeat*$length}) }
    # Class by base register: r21 weights, r22 parameters, the bound section's state slot in r25, else tensors (VTCM r18).
    $dmaClass={param([int]$destBase,[long]$destOff,[int]$srcBase,[long]$srcOff)
        $slot=if(Test-Path variable:stateSlot){$stateSlot}else{-1L}
        if($srcBase -eq 21){'Weights'} elseif($srcBase -eq 22){'Parameters'}
        elseif($destBase -eq 18 -and $srcBase -eq 25 -and $slot -ge 0 -and $srcOff -ge $slot -and $srcOff -lt $slot+$stateBytes){'StateRestore'}
        elseif($destBase -eq 25 -and $srcBase -eq 18 -and $slot -ge 0 -and $destOff -ge $slot -and $destOff -lt $slot+$stateBytes){'StateSave'}
        elseif($destBase -eq 18){'TensorIn'} else {'TensorOut'} }
    # DMA dest <- src, length bytes; r24 holds two 64-byte aligned descriptor slots in DDR.
    # $dmaQueue: transfers queued and not yet waited for (emission order is program order, loop bodies included). A
    # synchronous transfer never starts while any are in flight.
    $dmaQueue=@{InFlight=0}
    $dma={param([int]$destBase,[long]$destOff,[int]$srcBase,[long]$srcOff,[long]$length)
        if($length -lt 2 -or $length -ge 2*16777215){throw 'DMA length out of range'}
        if($dmaQueue.InFlight){throw 'A synchronous DMA would start while queued transfers are in flight.'}
        & $ledgerAdd (& $dmaClass $destBase $destOff $srcBase $srcOff) $length
        & $ptr 1 $srcBase $srcOff; & $ptr 2 $destBase $destOff; & $imm 3 $length; $s.Add(@{Op='addi';d=0;s=24;i=0})
        foreach($step in @(New-PowerMLDmaCopySteps -NoReturn)){$s.Add($step)}
        & $mark 'Dma'
    }
    # Queued DMA: start a transfer behind those in flight (slot pair k of the queue area), and wait for all of them.
    $dmaQueued={param([int]$destBase,[long]$destOff,[int]$srcBase,[long]$srcOff,[long]$length)
        if($length -lt 2 -or $length -ge 2*16777215){throw 'DMA length out of range'}
        if($dmaQueue.InFlight -ge 4){throw 'At most four queued DMA transfers.'}
        & $ledgerAdd (& $dmaClass $destBase $destOff $srcBase $srcOff) $length
        & $ptr 1 $srcBase $srcOff; & $ptr 2 $destBase $destOff; & $imm 3 $length; & $ptr 0 25 ($queueOffset+64L*$dmaQueue.InFlight)
        foreach($step in @(New-PowerMLDmaCopySteps -NoReturn -NoWait -Linked:($dmaQueue.InFlight -gt 0))){$s.Add($step)}
        $dmaQueue.InFlight++
    }
    $dmaWait={ if($dmaQueue.InFlight){ $s.Add(@{Op='dmwait';d=0}); $dmaQueue.InFlight=0; & $mark 'Dma' } }
    $sync={ & $mark 'Unmarked' -site 0; $s.Add(@{Op='syncht'}); & $mark 'Sync' }
    # VTCM tiles <- one 32-bit pattern (0x80008000: x = 0 or the high-window zero; 0: the low-window zero).
    $fill={param([long]$off,[int]$count,[long]$pattern)
        & $ptr 4 18 $off; & $imm 6 $pattern; $s.Add(@{Op='vsplat';d=0;s=6}); & $imm 5 ($count*$tileBytes/128); $s.Add(@{Op='imm';d=7;i=0})
        $n=& $label; $s.Add(@{Op='label';Name=$n});$s.Add(@{Op='vstore';s=4;t=0;Offset=0});$s.Add(@{Op='addi';d=4;s=4;i=128});$s.Add(@{Op='addi';d=5;s=5;i=-1});$s.Add(@{Op='gtu';d=0;s=5;t=7});$s.Add(@{Op='jump-p';u=0;Label=$n})
        & $mark 'TileFix'
    }
    $zeroRecord={param([long]$off) & $ptr 4 18 $off; $s.Add(@{Op='vxor';d=0;s=0;t=0}); for($k=0;$k -lt $momentVectors;$k++){$s.Add(@{Op='vstore';s=4;t=0;Offset=(128*($k%8))}); if($k%8 -eq 7 -and $k -lt $momentVectors-1){$s.Add(@{Op='addi';d=4;s=4;i=1024})}} }
    $copyRecord={param([long]$destOff,[long]$srcOff) for($half=0;$half -lt $momentVectors/8;$half++){ & $ptr 4 18 ($srcOff+1024*$half); & $ptr 5 18 ($destOff+1024*$half); for($k=0;$k -lt 8;$k++){$s.Add(@{Op='vload';d=$k;s=4;Offset=(128*$k)})}; for($k=0;$k -lt 8;$k++){$s.Add(@{Op='vstore';s=5;t=$k;Offset=(128*$k)})} } }
    # Rows firstRow to endRow - 1 of the tile at tileOff (default: rows >= Frames): every halfword of those rows <- value
    # (0x8000 or 0).
    $padRows={param([long]$tileOff,[long]$value,[int]$firstRow=-1,[int]$endRow=32)
        if($firstRow -lt 0){ if($Frames%32 -eq 0){return}; $firstRow=$Frames%32 }
        if($firstRow -ge $endRow){return}
        # Each vector contains two rows: low/high halfwords of its 32 words.
        # Construct each row-pair mask once and reuse it across channel blocks.
        $firstPair=[int][math]::Floor($firstRow/2); $lastPair=[int][math]::Floor(($endRow-1)/2)
        for($pair=$firstPair;$pair -le $lastPair;$pair++){
            $keep=0L
            if(2*$pair -lt $firstRow){ $keep=$keep -bor 0x0000ffffL }
            if(2*$pair+1 -ge $endRow){ $keep=$keep -bor 0xffff0000L }
            $padding=($value -bor ($value -shl 16)) -band (0xffffffffL -bxor $keep)
            & $imm 6 $keep; $s.Add(@{Op='vsplat';d=1;s=6})
            & $imm 8 $padding; $s.Add(@{Op='vsplat';d=2;s=8})
            for($block=0;$block -lt $blocksPerTile;$block++){
                & $ptr 4 18 ($tileOff+$block*2048+$pair*128)
                $s.Add(@{Op='vload';d=0;s=4;Offset=0}); $s.Add(@{Op='vand';d=0;s=0;t=1})
                $s.Add(@{Op='vor';d=0;s=0;t=2}); $s.Add(@{Op='vstore';s=4;t=0;Offset=0})
            }
        }
        & $mark 'TileFix'
    }
    $moments={param([long]$srcOff,[int]$count) if($AdaInMode -eq 'Constants'){return}; & $parallel "body_moments$sfx" @($srcOff,$offMoments) @($true,$false) $count -Moments; & $mark 'Moments' }

    # Checked resource wrapper of the frozen K=11 resblock runner (as the resident stage), with admission
    # sizes and the VTCM request changed.
    # The admitted config tile count (PowerML.ResBlockRun.ps1) is the last section's: the harness passes the layout's Tiles.
    $power=@{PowerContext=$PowerContext}; if($PowerVotes){ $power.PowerVotes=$PowerVotes }
    $wrapperSource=New-PowerMLResBlockRunSteps -Frames $sections[-1].Frames -Kernel 11 -WrapperOnly @power
    $base=@($wrapperSource.Steps);$start=-1
    for($i=0;$i -lt $base.Count;$i++){if($base[$i].Op -eq 'label' -and $base[$i].Name -eq 'connected_job'){$start=$i;break}}
    if($start -lt 0){throw 'Connected wrapper anchor changed'}
    $minimum=@(4,$totalInput,$totalWeights,$totalParameters,$totalOutput)
    $oldVtcm=[long]$wrapperSource.Layout.VtcmBytes
    $patched=@{request=0;check=0}
    for($i=0;$i -lt $start;$i++){
        $step=$base[$i].Clone()
        if($step.Op -eq 'lo' -and $step.x -eq 1 -and $i -ge 2 -and $base[$i-1].Op -eq 'load' -and $base[$i-1].s -eq 3){$a=[int](($base[$i-1].Offset-4)/8);$v=$minimum[$a]-1;$step.i=$v -band 65535;$base[$i+1]=$base[$i+1].Clone();$base[$i+1].i=$v -shr 16}
        elseif($step.Op -eq 'lo' -and $i+1 -lt $start -and $base[$i+1].Op -eq 'hi' -and $base[$i+1].x -eq $step.x){
            $value=[long]$step.i -bor ([long]$base[$i+1].i -shl 16); $new=$null
            if($step.x -eq 1 -and $value -eq $oldVtcm){$new=$vtcmBytes;$patched.request++}
            elseif($step.x -eq 15 -and $value -eq $oldVtcm-1){$new=$vtcmBytes-1;$patched.check++}
            if($null -ne $new){$step.i=$new -band 65535;$base[$i+1]=$base[$i+1].Clone();$base[$i+1].i=$new -shr 16}
        }
        $s.Add($step)
    }
    if($patched.request -ne 1 -or $patched.check -ne 1){throw "VTCM size anchors changed ($($patched.request),$($patched.check))"}

    # Job. r18 VTCM, r20 input, r21 weights, r22 parameter records, r23 output/telemetry,
    # r24 descriptor slots, r25 aligned DDR workspace, r26:27 start ticks.
    $s.Add(@{Op='label';Name='connected_job'});$s.Add(@{Op='allocframe';Bytes=256})
    foreach($r in 16,18,20,22,24,26){$s.Add(@{Op='store-d';s=29;t=$r;Offset=(($r-16)*4)})}
    $s.Add(@{Op='addi';d=24;s=29;i=(64+63)}); & $imm 0 -64; $s.Add(@{Op='and';d=24;s=24;t=0})
    $s.Add(@{Op='addi';d=25;s=23;i=191}); & $imm 0 -128; $s.Add(@{Op='and';d=25;s=25;t=0})
    $s.Add(@{Op='hwticks';d=26})
    if($PmuEvents){
        $evtcfg=0L;$evtcfg1=0L;$pmucfg=0L
        for($i=0;$i -lt 4;$i++){ $evtcfg=$evtcfg -bor (([long]$PmuEvents[$i] -band 0xff) -shl (8*$i)); $evtcfg1=$evtcfg1 -bor (([long]$PmuEvents[$i+4] -band 0xff) -shl (8*$i)) }
        for($i=0;$i -lt 8;$i++){ $pmucfg=$pmucfg -bor ((([long]$PmuEvents[$i] -shr 8) -band 3) -shl (2*$i)) }
        & $ptr 4 25 $pmuOffset; $s.Add(@{Op='vxor';d=0;s=0;t=0}); for($k=0;$k -lt [math]::Ceiling((256+64*$pmuCategories.Count)/128);$k++){$s.Add(@{Op='vstore';s=4;t=0;Offset=(128*($k%8))}); if($k%8 -eq 7){$s.Add(@{Op='addi';d=4;s=4;i=1024})}}
        & $ptr 4 25 ($pmuOffset+$pmuSiteOffset); for($k=0;$k -lt [math]::Ceiling(64*$pmuSiteRecordCount/128);$k++){$s.Add(@{Op='vstore';s=4;t=0;Offset=(128*($k%8))}); if($k%8 -eq 7){$s.Add(@{Op='addi';d=4;s=4;i=1024})}}
        foreach($row in $(if($MatrixThread){0,1,2}else{,0})){ & $ptr 4 25 ($lockstepTelemetryOffset-4096*$row); $s.Add(@{Op='vstore';s=4;t=0;Offset=0}); $s.Add(@{Op='vstore';s=4;t=0;Offset=128}) }
        & $ptr 4 25 ($pmuOffset+64); $s.Add(@{Op='store-d';s=4;t=26;Offset=32}); $s.Add(@{Op='upcycle';d=6}); $s.Add(@{Op='store-d';s=4;t=6;Offset=40})
        if($pmuCounters){ $s.Add(@{Op='imm';d=5;i=2}); $s.Add(@{Op='trap0';i=0x55}); & $ptr 2 25 $pmuOffset; $s.Add(@{Op='store';s=2;t=0;Offset=4}) }
        foreach($w in @(@(4,$pmucfg),@(5,$evtcfg),@(10,$evtcfg1))){ $s.Add(@{Op='imm';d=0;i=$w[0]}); & $imm 1 $w[1]; $s.Add(@{Op='imm';d=2;i=1}); if($pmuCounters){ $s.Add(@{Op='trap0';i=0x4a}) } }
        $s.Add(@{Op='imm';d=0;i=0}); $s.Add(@{Op='imm';d=1;i=1}); $s.Add(@{Op='imm';d=2;i=0}); if($pmuCounters){ $s.Add(@{Op='trap0';i=0x4a}) }
        & $ptr 2 25 $pmuOffset; & $imm 4 $pmucfg; $s.Add(@{Op='store';s=2;t=4;Offset=16}); & $imm 4 $evtcfg; $s.Add(@{Op='store';s=2;t=4;Offset=20}); & $imm 4 $evtcfg1; $s.Add(@{Op='store';s=2;t=4;Offset=24})
        & $mark 'Setup'
    }
    # Front sequences (-Front): noise_convs[1] onto a zero residual, then after noise_res[1] the ups[1] phases, interleave,
    # reflection, and the add into the stage input, kept in DDR for the three branches.
    $fillVectors={param([long]$off,[int]$vectors,[long]$pattern)
        & $ptr 4 18 $off; & $imm 6 $pattern; $s.Add(@{Op='vsplat';d=0;s=6}); & $imm 5 $vectors; $s.Add(@{Op='imm';d=7;i=0})
        $n=& $label; $s.Add(@{Op='label';Name=$n});$s.Add(@{Op='vstore';s=4;t=0;Offset=0});$s.Add(@{Op='addi';d=4;s=4;i=128});$s.Add(@{Op='addi';d=5;s=5;i=-1});$s.Add(@{Op='gtu';d=0;s=5;t=7});$s.Add(@{Op='jump-p';u=0;Label=$n})
    }
    $frontNoise={
        & $mark 'Unmarked' -site 1; & $fill $offResidual $tiles 0x80008000L
        & $dma 18 $offFrontWeights 21 $frontWeightOffset 49152
        & $dma 18 $offFrontTables 22 $frontParameterOffset 65536
        for($start=0;$start -lt $tiles;$start+=$batch){
            $count=[math]::Min($batch,$tiles-$start); $first=[math]::Max(0,$start-1); $last=[math]::Min($tiles,$start+$count+1)
            if($start -eq 0){ & $fillVectors $offWin 32 0x80008000L; & $fillVectors $offLow 32 0 }
            if($start+$count -eq $tiles){ & $fillVectors ($offWin+($count+1)*4096) 32 0x80008000L; & $fillVectors ($offLow+($count+1)*4096) 32 0 }
            & $dma 18 ($offWin+($first-$start+1)*4096) $harReg ($harAt+$first*4096L) (($last-$first)*4096L)
            & $dma 18 ($offLow+($first-$start+1)*4096) $harReg ($harAt+$tiles*4096L+$first*4096L) (($last-$first)*4096L)
            & $ptr 0 18 ($offWin+4096); & $ptr 1 18 ($offLow+4096); & $ptr 2 18 $offFrontWeights; & $ptr 3 18 $offFrontTables; & $imm 4 $count; & $ptr 5 18 $offPlanes
            & $call 'body_conv_front_noise'; & $mark 'HmxConv'; & $mark 'Unmarked' -site 2; & $sync
            & $parallel "body_combine_residual$sfx" @($offPlanes,($offResidual+$start*8192),($offFrontTables+8192)) @($true,$true,$false) $count
            & $mark 'Combine'
        }
        & $mark 'Unmarked' -site 3; & $padRows ($offResidual+($tiles-1)*8192) 0x8000
    }
    $frontUps={
        & $mark 'Unmarked' -site 4; & $sync; & $dma 25 $noiseSlot 18 $offResidual $tensorBytes
        $upHi=$offResidual; $upLo=$offResidual+($upTiles+2)*16384L; $harBytes=2L*$tiles*4096
        & $fillVectors $upHi 128 0x80008000L; & $fillVectors ($upHi+($upTiles+1)*16384L) 128 0x80008000L
        & $fillVectors $upLo 128 0; & $fillVectors ($upLo+($upTiles+1)*16384L) 128 0
        if($chained){
            # -Whole: LeakyReLU(0.1) of the 10x mean (same per-channel scales, 41 tiles of 256 channels; rows past its frames
            # hold x = 0, so ups[1]'s extra input frame is zero) straight into the ups[1] input planes.
            if($chainTiles -ne $upTiles){throw 'The 10x mean does not cover the ups[1] input tiles'}
            & $dma 18 $offConv 25 $chainOffset ($upTiles*16384L)
            & $ptr 0 18 $offConv; & $ptr 1 18 ($upHi+16384); & $ptr 2 18 ($upLo+16384); & $imm 3 ($upTiles*128)
            & $call 'body_leaky_up'; & $mark 'Combine'; & $mark 'Unmarked' -site 5; & $sync
        }
        else { & $dma 18 ($upHi+16384) 20 ($inBase+$harBytes) ($upTiles*16384L); & $dma 18 ($upLo+16384) 20 ($inBase+$harBytes+$upTiles*16384L) ($upTiles*16384L) }
        for($c=0;$c -lt 3;$c++){
            & $dma 18 $offFrontWeights 21 ($frontWeightOffset+49152+$c*393216L) 393216
            for($start=0;$start -lt $upTiles;$start+=$upBatch){
                $count=[math]::Min($upBatch,$upTiles-$start)
                & $ptr 0 18 ($upHi+($start+1)*16384L); & $ptr 1 18 ($upLo+($start+1)*16384L); & $ptr 2 18 $offFrontWeights; & $ptr 3 18 ($offFrontTables+16384+12288*$c); & $imm 4 $count; & $ptr 5 18 $offPlanes
                & $call $(if($c -lt 2){'body_conv_front_up_early'}else{'body_conv_front_up_late'}); & $mark 'HmxConv'; & $mark 'Unmarked' -site 6; & $sync
                & $ptr 0 18 $offPlanes; & $ptr 1 18 ($offUpPhase+$start*16384L); & $ptr 2 18 ($offFrontTables+53248+2048*$c-1024); & $imm 3 $count
                & $call 'body_combine_conv256'; & $mark 'Combine'; & $mark 'Unmarked' -site 7; & $sync
            }
            & $ptr 0 18 $offUpPhase; & $ptr 1 18 $offConv; & $imm 2 $c; & $imm 3 ([math]::Ceiling($upFrames/2))
            & $call 'body_front_interleave'; & $mark 'Combine'; & $mark 'Unmarked' -site 8; & $sync
        }
        # Reflection: padded frame 0 is padded frame 2 (even halfwords of row pairs 0 and 1 of tile 0).
        & $imm 6 0xFFFF0000L; $s.Add(@{Op='vsplat';d=30;s=6}); & $imm 6 0x0000FFFFL; $s.Add(@{Op='vsplat';d=31;s=6})
        for($blk=0;$blk -lt 4;$blk++){
            & $ptr 4 18 ($offConv+2048*$blk); $s.Add(@{Op='vload';d=0;s=4;Offset=0}); $s.Add(@{Op='vload';d=1;s=4;Offset=128})
            $s.Add(@{Op='vand';d=0;s=0;t=30}); $s.Add(@{Op='vand';d=1;s=1;t=31}); $s.Add(@{Op='vor';d=0;s=0;t=1}); $s.Add(@{Op='vstore';s=4;t=0;Offset=0})
        }
        if($ExportFrontTensors){ & $sync; & $dma 25 $upsSlot 18 $offConv $tensorBytes }
        & $mark 'Unmarked' -site 9; & $sync; & $dma 18 $offResidual 25 $noiseSlot $tensorBytes
        & $ptr 0 18 $offConv; & $ptr 1 18 $offResidual; & $ptr 2 18 ($offFrontTables+59392); & $imm 3 $tiles
        & $call 'body_front_add'; & $mark 'Combine'
        & $mark 'Unmarked' -site 10; & $padRows ($offResidual+($tiles-1)*8192) 0x8000
        & $mark 'Unmarked' -site 11; & $sync; & $dma 25 $r0Slot 18 $offResidual $tensorBytes
    }
    $front10Noise={
        & $mark 'Unmarked' -site 12; & $fill $offResidual $tiles 0x80008000L
        & $dma 18 $offFrontWeights 21 $frontWeightOffset 393216
        & $dma 18 $offFrontTables 22 $frontParameterOffset 163840
        for($start=0;$start -lt $tiles;$start+=$batch){
            $count=[math]::Min($batch,$tiles-$start); $first=[math]::Max(0,$start-1); $last=[math]::Min($tiles,$start+$count+1)
            if($start -eq 0){ & $mark 'Unmarked' -site 13; & $fill $offWin 1 0x80008000L; & $mark 'Unmarked' -site 14; & $fill $offLow 1 0 }
            if($start+$count -eq $tiles){ & $mark 'Unmarked' -site 15; & $fill ($offWin+($count+1)*$tileBytes) 1 0x80008000L; & $mark 'Unmarked' -site 16; & $fill ($offLow+($count+1)*$tileBytes) 1 0 }
            & $dma 18 ($offWin+($first-$start+1)*$tileBytes) $harReg ($harAt+$first*[long]$tileBytes) (($last-$first)*[long]$tileBytes)
            & $dma 18 ($offLow+($first-$start+1)*$tileBytes) $harReg ($harAt+$tiles*[long]$tileBytes+$first*[long]$tileBytes) (($last-$first)*[long]$tileBytes)
            & $ptr 0 18 ($offWin+$tileBytes); & $ptr 1 18 ($offLow+$tileBytes); & $ptr 2 18 $offFrontWeights; & $ptr 3 18 $offFrontTables; & $imm 4 $count; & $ptr 5 18 $offPlanes
            & $call 'body_conv_front10_noise'; & $mark 'HmxConv'; & $mark 'Unmarked' -site 17; & $sync
            & $parallel "body_combine_residual$sfx" @($offPlanes,($offResidual+$start*$tileBytes),($offFrontTables+12288)) @($true,$true,$false) $count
            & $mark 'Combine'
        }
        & $mark 'Unmarked' -site 18; & $padRows ($offResidual+($tiles-1)*$tileBytes) 0x8000
    }
    $front10Ups={
        & $mark 'Unmarked' -site 19; & $sync; & $dma 25 $noiseSlot 18 $offResidual $tensorBytes
        # Decoder output into the C region, LeakyReLU(0.1) into the ups[0] input planes (zero halo tiles).
        if($Decoder){ & $dma 18 $offConv 25 $decSlot $decBytes } else { & $dma 18 $offConv 20 $inBase $decBytes }
        & $mark 'Unmarked' -site 20; & $fill $upHi 2 0x80008000L; & $mark 'Unmarked' -site 21; & $fill ($upHi+($decTiles+1)*32768L) 2 0x80008000L; & $mark 'Unmarked' -site 22; & $fill $upLo 2 0; & $mark 'Unmarked' -site 23; & $fill ($upLo+($decTiles+1)*32768L) 2 0
        & $ptr 0 18 $offConv; & $ptr 1 18 ($upHi+32768); & $ptr 2 18 ($upLo+32768); & $imm 3 ($decTiles*256)
        & $call 'body_leaky_up'; & $mark 'Unmarked' -site 24; & $sync
        # The phase convolutions run over as many decoder tiles as one plane stride holds.
        $upBatch10=[int][math]::Floor($frontStride/16384)
        for($r=0;$r -lt 10;$r++){
            & $dma 18 $offFrontWeights 21 ($frontWeightOffset+393216+$r*786432L) 786432
            for($start=0;$start -lt $decTiles;$start+=$upBatch10){
                $count=[math]::Min($upBatch10,$decTiles-$start)
                & $ptr 0 18 ($upHi+32768+$start*32768L); & $ptr 1 18 ($upLo+32768+$start*32768L); & $ptr 2 18 $offFrontWeights; & $ptr 3 18 ($offFrontTables+16384+12288*$r); & $imm 4 $count; & $ptr 5 18 $offPlanes
                & $call $(if($r -lt 5){'body_conv_front10_up_early'}else{'body_conv_front10_up_late'}); & $mark 'HmxConv'; & $mark 'Unmarked' -site 25; & $sync
                & $parallel $(if($WeightPlanes -eq 2){"body_combine_conv$sfx"}else{"body_combine_front$sfx"}) @($offPlanes,($(if($r%2){$offUpB}else{$offUpA})+$start*16384L),($offFrontTables+139264+1024*$r-1024)) @($true,$true,$false) $count
                & $mark 'Combine'
            }
            if($r%2){ & $mark 'Unmarked' -site 26; & $sync; & $ptr 0 18 $offUpA; & $ptr 1 18 $offConv; & $imm 2 (($r-1)/2); & $imm 3 $qPairs; & $ptr 4 18 $offUpB; & $call 'body_front10_interleave'; & $mark 'Combine'; & $mark 'Unmarked' -site 27; & $sync }
        }
        if($ExportFrontTensors){ & $sync; & $dma 25 $upsSlot 18 $offConv $tensorBytes }
        & $dma 18 $offResidual 25 $noiseSlot $tensorBytes
        & $ptr 0 18 $offConv; & $ptr 1 18 $offResidual; & $ptr 2 18 ($offFrontTables+149504); & $imm 3 $tiles
        & $call 'body_front10_add'; & $mark 'Combine'
        & $mark 'Unmarked' -site 28; & $padRows ($offResidual+($tiles-1)*$tileBytes) 0x8000
        & $mark 'Unmarked' -site 29; & $sync; & $dma 25 $r0Slot 18 $offResidual $tensorBytes
    }
    # The 10x front's phase-major har in chunks of slow tiles, so VTCM does not grow with the length (spans): each chunk
    # loads the 60x har tiles its rows read (output row m' reads har rows 6 m' .. 6 m' + 5; the last also row 6 m' + 6),
    # runs the same bodies with virtual base pointers (chunk buffer minus chunk start), and writes its tiles to the
    # workspace. Complete output tiles are independent; the partial tile and the last row are done where they fall.
    $harLayoutChunks={param([int]$harFirst=0,[int]$harEnd=-1,[int]$harSpan=0)
        # Span harSpan's Har256 window starts at its origin (0 unless windowed); the low plane follows harPmTiles.
        $harO=& $wsOrigin 'Har256' $harSpan; $h60O=& $wsOrigin 'Har128' $harSpan
        if($harEnd -lt 0){ $harEnd=$tiles10 }
        $chunk=$harChunkTiles; $phaseTileCount=[int][math]::Floor($upFramesWhole/32)
        $al64={param([long]$v) [long]([math]::Ceiling($v/65536)*65536)}
        $cHi=0L; $cLo=& $al64 ((6L*$chunk+1)*4096); $cPmHi=2*$cLo; $cPmLo=$cPmHi+(& $al64 ([long]$chunk*16384))
        for($a=$harFirst;$a -lt $harEnd;$a+=$chunk){
            $b=[math]::Min($harEnd,$a+$chunk); $srcFirst=6*$a; $srcEnd=[math]::Min($tiles60,6*$b+1); $n=$srcEnd-$srcFirst
            & $dma 18 $cHi 25 ($har60At+($srcFirst-$h60O)*4096L) ($n*4096L); & $dma 18 $cLo 25 ($har60At+$har60Tiles*4096L+($srcFirst-$h60O)*4096L) ($n*4096L)
            & $fillVectors $cPmHi (($b-$a)*128) 0x80008000L; & $fillVectors $cPmLo (($b-$a)*128) 0
            & $sync
            $vHi=$cHi-$srcFirst*4096L; $vLo=$cLo-$srcFirst*4096L; $vPmHi=$cPmHi-$a*16384L; $vPmLo=$cPmLo-$a*16384L
            $full=[math]::Min($b,$phaseTileCount)-$a
            if(-not $RuntimeFrames -and $full -gt 0){
                if($SpanSource){ & $parallel 'body_har_phase_major_tiles' @($vHi,$vLo,$cPmHi,$cPmLo,$vPmHi) @($false,$false,$true,$true,$false) $full -Strides @(0,0,$harSplitTileBytes,$harSplitTileBytes,0) }
                else { & $parallel 'body_har_phase_major_tiles' @($vHi,$vLo,$cPmHi,$cPmLo,$vPmHi) @($false,$false,$true,$true,$false) $full }
            }
            if($upFramesWhole%32 -and $phaseTileCount -ge $a -and $phaseTileCount -lt $b){
                & $imm 0 ($upFramesWhole%32); & $ptr 1 18 $vHi; & $ptr 2 18 $vLo; & $ptr 3 18 $vPmHi; & $ptr 4 18 $vPmLo; & $imm 5 (32*$phaseTileCount)
                & $call 'body_har_phase_major'
            }
            if($b -eq $tiles10){ & $imm 0 1; & $ptr 1 18 $vHi; & $ptr 2 18 $vLo; & $ptr 3 18 $vPmHi; & $ptr 4 18 $vPmLo; & $imm 5 $upFramesWhole; & $call 'body_har_phase_major_last' }
            & $sync
            & $dma 25 ($harPmAt+($a-$harO)*16384L) 18 $cPmHi (($b-$a)*16384L); & $dma 25 ($harPmAt+$harPmTiles*16384L+($a-$harO)*16384L) 18 $cPmLo (($b-$a)*16384L)
        }
    }
    $parallelEmitter=if($HvxThreads -gt 1){
        { param($body,$offsets,$strides,$count) & $parallel $body $offsets @() $count -Strides $strides }
    }
    & $poolStart
    if($DocumentStream){
        & $ptr 4 20 $validPcmOffset
        $s.Add(@{Op='dcinva';s=4}); $s.Add(@{Op='syncht'}); $s.Add(@{Op='load';d=4;s=4;Offset=4})
        $s.Add(@{Op='store';s=29;t=4;Offset=52})
        $s.Add(@{Op='store';s=29;t=20;Offset=56})
        $s.Add(@{Op='store';s=29;t=23;Offset=60})
        $s.Add(@{Op='label';Name='document_next'})
        $s.Add(@{Op='load';d=4;s=29;Offset=52}); $s.Add(@{Op='imm';d=5;i=1})
        $s.Add(@{Op='eq';d=0;s=4;t=5}); $s.Add(@{Op='jump-p';u=0;Label='document_wait'})
        & $jump 'document_render'
        $s.Add(@{Op='label';Name='document_wait'}); & $call 'body_stream_wait'
        $s.Add(@{Op='imm';d=5;i=0}); $s.Add(@{Op='eq';d=0;s=0;t=5})
        $s.Add(@{Op='jump-p';u=0;Label='document_done'}); & $jump 'document_render'
        $s.Add(@{Op='label';Name='document_done'}); & $call 'document_exit'
        $s.Add(@{Op='label';Name='document_render'})
    }
    if($ValidPcmSpans){
        & $ptr 4 20 $validPcmOffset; $s.Add(@{Op='load';d=4;s=4;Offset=0}); $s.Add(@{Op='store';s=23;t=4;Offset=96})
        & $ptr 5 25 ($poolOffset+16)
        $s.Add(@{Op='store';s=5;t=4;Offset=0}); $s.Add(@{Op='syncht'})
        & $imm 4 $fastTiles; $s.Add(@{Op='store';s=23;t=4;Offset=100})
    }
    $stopped=$false
    if($Decoder){ & $mark 'Boundary' 'Decoder'; $decJob=Add-KokoroDecoder16JobSteps -Steps $s -Calls $calls -Frames $decIn -InputBase 20 -InputOffset $decInOff -WeightsBase 21 -WeightsOffset $decWOff -TablesBase 22 -TablesOffset $decPOff -OutputBase 25 -OutputOffset $decSlot -Moments $DecoderMoments; & $mark 'Decoder' 'Setup'; & $mark 'Unmarked' -site 30; & $sync }
    if($Source -and $SpanSource){
        if(-not $spanMode -or $chunkTilesOfSource -le 0){ throw 'A span-by-span source needs spans and a chunked source.' }
        if($sourceLayout.Tiles -ne $tiles60){ throw "The source makes $($sourceLayout.Tiles) har tiles where the fronts read $tiles60." }
        $sourceState=@{CarryK=-1}; $sourceDone=0; $harDone=0
        # The layout's parallel split steps its per-tile outputs by the tile bytes bound here, where the whole-window source
        # runs; inside a span another section is bound, so the pieces use this value.
        $harSplitTileBytes=$tileBytes
        # Span k's source piece: har tiles up to its fronts' last tile and halo, source tiles to cover them, on a batch boundary.
        $spanSourceNeed={param($span)
            $harNeed=[math]::Min($tiles10,[int]$span.C1+1); $srcNeed=[math]::Max([int]$span.G1+1,6*$harNeed+1)
            ,@([math]::Min($tiles60,[int]([math]::Ceiling($srcNeed/16.0)*16)),$harNeed)
        }
        $spanSourcePiece={param($span)
            $need=& $spanSourceNeed $span; $srcNeed=$need[0]; $harNeed=$need[1]
            if($srcNeed -gt $sourceDone){
                if($workspace['Har128'] -and $workspace['Har128'].Windowed){ & $wsCheck 'Har128' $span.Index 'Write' $sourceDone $srcNeed }
                Add-KokoroHarmonicSource16JobSteps -EmitParallel $parallelEmitter -Steps $s -Calls $calls -Frames $sourceFrames -InputBase 20 -InputOffset $sourceIn -WeightsBase 21 -WeightsOffset $sourceW -TablesBase 22 -TablesOffset $sourceP -HarBase 25 -HarOffset $har60At -HarOrigin (& $wsOrigin 'Har128' $span.Index) -HarPlaneTiles $har60Tiles -F0Window:$WorkspaceWindows -F0Slot $(if($InputRing){& $ringSlot $span.Index $ringXBytes}else{-1L}) -F0Tag $(if($InputRing){$ringXBytes}else{-1L}) -F0Tagger $(if($InputRing){$ringTag}else{$null}) -F0SlotBase $ringReg -SeedSlot $(if($StreamSeeds){& $ringSlot $span.Index ($ringXBytes+$ringF0Bytes)}else{-1L}) -SeedTag $(if($StreamSeeds){$ringXBytes+$ringF0Bytes}else{-1L}) -IndexBaseAt $(if($StreamSeeds){$ringMailboxAt+72}else{-1L}) -SeededNoise:$SeededNoise -ChunkTiles $chunkTilesOfSource -FirstTile $sourceDone -EndTile $srcNeed -State $sourceState -CarryBase 25 -CarrySlot $sourceCarrySlot
                & $sync; $sourceDone=$srcNeed
            }
            if($harNeed -gt $harDone){
                if($workspace['Har256'].Windowed){ & $wsCheck 'Har256' $span.Index 'Write' $harDone $harNeed }
                . $harLayoutChunks $harDone $harNeed $span.Index; & $sync; $harDone=$harNeed }
        }
    }
    elseif($Source){
        & $mark 'Boundary' 'Source'
        Add-KokoroHarmonicSource16JobSteps -EmitParallel $parallelEmitter -Steps $s -Calls $calls -Frames $sourceFrames -InputBase 20 -InputOffset $sourceIn -WeightsBase 21 -WeightsOffset $sourceW -TablesBase 22 -TablesOffset $sourceP -HarBase 25 -HarOffset $har60At -SeededNoise:$SeededNoise -ChunkTiles $chunkTilesOfSource
        & $mark 'Source' 'HarLayout'
        & $mark 'Unmarked' -site 31; & $sync
        if($spanMode){ . $harLayoutChunks }
        else {
        & $dma 18 $gHi 25 $har60At ($tiles60*4096L); & $dma 18 $gLo 25 ($har60At+$tiles60*4096L) ($tiles60*4096L)
        & $fillVectors $gPmHi ($tiles10*128) 0x80008000L; & $fillVectors $gPmLo ($tiles10*128) 0
        & $mark 'Unmarked' -site 32; & $sync
        $phaseTileCount=[int][math]::Floor($upFramesWhole/32)
        if(-not $RuntimeFrames -and $phaseTileCount -gt 0){
            & $parallel 'body_har_phase_major_tiles' @($gHi,$gLo,$gPmHi,$gPmLo,$gPmHi) @($false,$false,$true,$true,$false) $phaseTileCount
        }
        # Complete output tiles are independent; retain the existing row body for the partial tile.
        if($RuntimeFrames -or $upFramesWhole%32){
        & $imm 0 $(if($RuntimeFrames){$upFramesWhole}else{$upFramesWhole%32}); & $ptr 1 18 $gHi; & $ptr 2 18 $gLo; & $ptr 3 18 $gPmHi; & $ptr 4 18 $gPmLo; & $imm 5 $(if($RuntimeFrames){0}else{32*$phaseTileCount})
        & $call 'body_har_phase_major'
        }
        & $imm 0 1; & $ptr 1 18 $gHi; & $ptr 2 18 $gLo; & $ptr 3 18 $gPmHi; & $ptr 4 18 $gPmLo; & $imm 5 $upFramesWhole
        & $call 'body_har_phase_major_last'
        & $mark 'Unmarked' -site 33; & $sync
        & $dma 25 $harPmAt 18 $gPmHi ($tiles10*16384L); & $dma 25 ($harPmAt+$tiles10*16384L) 18 $gPmLo ($tiles10*16384L)
        }
        & $mark 'Unmarked' -site 34; & $sync
    }
    # Backward schedule (see -Schedule). A step moves a block of $batch tiles. A block operand is a constant block index
    # (the unrolled edge steps) or $null, the runtime step in r17 (free in every body this schedule calls).
    # Controller contact: register r <- the controller word of tile `within` of block (block + delta), one word per tile.
    $controllerPointer={param([int]$r,$block,[int]$delta,[int]$within)
        if($null -ne $block){ & $ptr $r 18 ($tileRegions.Controller+4L*(($block+$delta)*$batch+$within)); return }
        $s.Add(@{Op='addi';d=$r;s=17;i=$delta}); $s.Add(@{Op='asl-i';d=$r;s=$r;i=($batchShift+2)})
        & $imm 15 ($tileRegions.Controller+4L*$within); $s.Add(@{Op='add';d=$r;s=$r;t=15}); $s.Add(@{Op='add';d=$r;s=$r;t=18})
    }
    $dmaRegisters={param([long]$length) if($dmaQueue.InFlight){throw 'A synchronous DMA would start while queued transfers are in flight.'}; & $ledgerAdd 'Tensor' $length; & $imm 3 $length; $s.Add(@{Op='addi';d=0;s=24;i=0}); foreach($step in @(New-PowerMLDmaCopySteps -NoReturn)){$s.Add($step)} }
    # Level banks. A leveled fill takes the switch table in r2 (the fills read no low window) and in r5 the position tile
    # its first tile holds; body_levels moves r3 from bank 0 to that tile's bank.
    $levelTile={param([int]$r,$block,[int]$within)
        if($null -ne $block){ & $imm $r (($batch*[long]$block+$within) -band 0xffffffffL); return }
        $s.Add(@{Op='asl-i';d=$r;s=17;i=$batchShift}); $s.Add(@{Op='addi';d=$r;s=$r;i=$within}) }
    # Span k's banks and table of part q (0, 1 the 256 and 128 sections, 2, 3 their noise_res), after its state is back in VTCM.
    # $origin: the step the run's own tile numbers count from.
    $levelLoad={param([int]$q,[int]$k,[int]$origin=0)
        if(-not $LevelBanks){ return }
        foreach($part in @(@($tileRegions.Kms,$levelBanksAt[$q],(4*$levelBankBytes[$q])),@($tileRegions.LevelTable,(32L*($q % 2)),32L))){
            $from=$s.Count; & $dma 18 $part[0] 20 ($levelRingAt+($k % $InputRing)*$levelSlotBytes+$part[1]) $part[2]
            if($s[$from].Op -cne 'lo'){ throw 'A level slot address is not an immediate.' }
            $s[$from].Ring=@{Base=($levelRingAt+$part[1]);SlotBytes=$levelSlotBytes;Slots=$InputRing}
        }
        # The hands look a tile up with word loads, slow from VTCM: the table goes to cached memory, the span's first tile after it.
        & $sync; & $ptr 1 18 $tileRegions.LevelTable; & $ptr 2 25 $levelTableAt
        for($e=0;$e -lt 8;$e++){ $s.Add(@{Op='load';d=3;s=1;Offset=(4*$e)}); $s.Add(@{Op='store';s=2;t=3;Offset=(4*$e)}) }
        & $imm 1 ([long]$SpanTiles*$(if($q % 2){6}else{1})*$k-[long]$batch*$origin); $s.Add(@{Op='store';s=2;t=1;Offset=32}); $s.Add(@{Op='syncht'}) }
    # Backward schedule. Register r <- tile (BatchTiles block + delta) of a ring of ringTiles tiles (a power of two) at
    # base: a constant block, or at run time the step in r17. Tiles are virtual; the mask is the wrap.
    $tileAt={param([int]$r,[long]$base,[int]$ringTiles,$block,[int]$delta)
        # Tall blocks: slot 0 holds the tile carried from the block before, slots 1.. this block.
        if($tall){ & $ptr $r 18 ($base+($delta+1)*[long]$tileBytes); return }
        if($null -ne $block){ & $ptr $r 18 ($base+(((($batch*$block+$delta) % $ringTiles)+$ringTiles) % $ringTiles)*[long]$tileBytes); return }
        $s.Add(@{Op='asl-i';d=$r;s=17;i=$batchShift}); $s.Add(@{Op='addi';d=$r;s=$r;i=$delta})
        & $imm 15 ($ringTiles-1); $s.Add(@{Op='and';d=$r;s=$r;t=15}); $s.Add(@{Op='asl-i';d=$r;s=$r;i=$tileShift})
        & $imm 15 $base; $s.Add(@{Op='add';d=$r;s=$r;t=15}); $s.Add(@{Op='add';d=$r;s=$r;t=18})
    }
    $tileArg={param([long]$base,$block,[int]$delta) @{Base=$base;RingTiles=$ringTiles;Block=$block;Delta=$delta}}
    # Segmented call: segment k runs its body on HVX thread k (0 the main thread) with its own arguments (VTCM offsets,
    # @{Register=r} the caller's register r, ring tiles from $tileArg, controller words) and count; an optional Extra
    # argument reaches the body in r5 (pool slot 56, loaded by the chunked schedule's workers).
    $dispatch={param([string]$body,[object[]]$segments)
        if($HvxThreads -lt 3 -or $segments.Count -gt $HvxThreads){throw 'A segmented dispatch needs one HVX thread per segment, at least three.'}
        $value={param([int]$r,$a)
            if($a -is [hashtable] -and $a.ContainsKey('Register')){ $s.Add(@{Op='addi';d=$r;s=$a.Register;i=0}) }
            elseif($a -is [hashtable] -and $a.ContainsKey('RingTiles')){ & $tileAt $r $a.Base $a.RingTiles $a.Block $a.Delta }
            elseif($a -is [hashtable] -and $a.Contains('Workspace')){ & $ptr $r 25 $a.Workspace }
            elseif($a -is [hashtable] -and $a.Contains('LevelWithin')){ & $levelTile $r $a.Block $a.LevelWithin }
            elseif($a -is [hashtable] -and $a.Controller){ & $controllerPointer $r $a.Block $a.Delta $a.Within }
            else { & $ptr $r 18 $a } }
        if(@($segments | Where-Object { $_.Contains('Extra') }).Count -and -not $anyChunked){ throw 'Only the chunked schedule loads the Extra argument.' }
        $n=$segments[0].Arguments.Count
        for($k=1;$k -lt $HvxThreads;$k++){
            & $ptr 6 25 ($poolOffset+64*$k)
            $c=if($k -lt $segments.Count){$segments[$k].Count}else{0}
            if($c -gt 0){
                for($i=0;$i -lt $n;$i++){ & $value 0 $segments[$k].Arguments[$i]; $s.Add(@{Op='store';s=6;t=0;Offset=(4*$i)}) }
                if($segments[$k].Contains('Extra')){ & $value 0 $segments[$k].Extra; $s.Add(@{Op='store';s=6;t=0;Offset=56}) }
                & $imm 0 $c; $s.Add(@{Op='store';s=6;t=0;Offset=(4*$n)})
                if($anyChunked -and $n -ge 5 -and -not $segments[$k].Contains('Extra')){ $s.Add(@{Op='store';s=6;t=0;Offset=56}) }
                & $addr 0 $(if($segments[$k].Contains('Body')){$segments[$k].Body}else{$body}); $s.Add(@{Op='store';s=6;t=0;Offset=44})
            }
            & $imm 0 $c; $s.Add(@{Op='store';s=6;t=0;Offset=48})
        }
        & $wake
        for($i=0;$i -lt $n;$i++){ & $value $i $segments[0].Arguments[$i] }
        if($segments[0].Contains('Extra')){ & $value 5 $segments[0].Extra }
        & $imm $n $segments[0].Count; & $call $(if($segments[0].Contains('Body')){$segments[0].Body}else{$body})
        & $join
    }
    # Setup of both depth-first schedules: every stage's record, weights and supplied AdaIN values, its K/M/S computed once.
    $stageSetup={
        foreach($g in $tileStages){
            $index=6*$g.Branch+$g.Stage; $rAt=$tileRegions.Records+$index*$recordBytes
            & $dma 18 $rAt 22 $g.RecordOffset $recordBytes
            if($sectionSchedule -eq 'Backward'){ & $dma 18 $tileWeightAt[$index] 21 $g.WeightOffset $g.WeightBytes }
            $site=$siteByRecord[[long]$g.RecordOffset]
            if($LevelBanks){}
            elseif($HostCoefficients){ & $dma 18 ($tileRegions.Kms+$index*$kmsBytes) 22 ($hostCoefficientsOffset+$site.KmOffset) $site.KmBytes; & $mark 'Coefficients' }
            else {
                & $dma 18 $tileRegions.Moments 22 ($constantsTableOffset+$site.Offset) $site.Bytes
                & $ptr 0 18 $tileRegions.Moments; & $ptr 1 18 $rAt; & $ptr 2 18 ($tileRegions.Kms+$index*$kmsBytes); & $call "body_constant$sfx"; & $mark 'Coefficients'
            }
            if($ControllerContact){ & $dma 18 ($tileRegions.Kms+$index*$kmsBytes+12L*$Channels) 22 ($contactOffset+$index*8L*$Channels) (8L*$Channels) }
        }
        if($ControllerContact){ & $dma 18 $tileRegions.Controller 22 ($contactOffset+18L*8*$Channels) $controllerBytes }
    }
    # Backward schedule geometry. Pair p of branch b (kernel K; dilation 1 + 2p, then 1): the first convolution taps
    # r1 = (1 + 2p)(K - 1)/2 rows late and the second 32 - r1, so every pair emerges exactly one tile late and r1 + r2 <= 30
    # keeps both backward. Stage st's conv-input row R of branch b holds position row R - stageRows; level p's residual
    # tile m holds position tile m - p; the mean tile m holds position tile m - 3.
    $pairReach={param([int]$branch,[int]$p) [int]((1+2*$p)*($sectionKernels[$branch]-1)/2)}
    $stageRows={param([int]$branch,[int]$st) $p=[int][math]::Floor($st/2); $late=32*($p+$(if($p -eq 0){$inputLag}else{0})); if($st % 2){ $late+(& $pairReach $branch $p) } else { $late }}
    $tapDelay={param([int]$branch,[int]$st) $p=[int][math]::Floor($st/2); if($st % 2){ 32-(& $pairReach $branch $p) } else { & $pairReach $branch $p }}
    # A conv-input tile's edge treatment: $null inside the section's frames, 'Zero' wholly outside, else the row range
    # (first, end) outside, set to the conv-input zero after the fill.
    $edgeFix={param([int]$tile,[int]$rows)
        $lo=32*$tile-$rows; $hi=$lo+31
        if($hi -lt 0 -or $lo -ge $Frames){ return 'Zero' }
        if($lo -lt 0){ return ,@(0,(-$lo)) }
        if($hi -ge $Frames){ return ,@(($Frames-$lo),32) }
        $null
    }
    # A step that needs any edge treatment, a partial input or output block, or a residual's padded rows is unrolled.
    $edgeRows=@{}
    $edgeStep={param([int]$block)
        if($batch*$block+$batch -gt $tiles -or $batch*$block -lt 3){ return $true }
        # As $edgeFix over every branch and stage: the first tile with the most rows back, the last with the fewest.
        if(-not [object]::ReferenceEquals($edgeRows.Of,$sectionKernels)){
            $all=foreach($st in $stageList){ for($branch=0;$branch -lt $branches;$branch++){ & $stageRows $branch $st } }
            $edgeRows.Most=($all | Measure-Object -Maximum).Maximum; $edgeRows.Fewest=($all | Measure-Object -Minimum).Minimum; $edgeRows.Of=$sectionKernels
        }
        if(32*$batch*$block -lt $edgeRows.Most -or 32*($batch*$block+$batch-1)-$edgeRows.Fewest+31 -ge $Frames){ return $true }
        for($w=0;$w -lt $batch;$w++){
            for($p=$inputLag;$p -lt 3;$p++){ $lo=32*($batch*$block+$w-$p-1); if($lo -lt $Frames -and $lo+31 -ge $Frames){ return $true } }
        }
        $false
    }
    # Pair p's stage buffer, the next fill's source; tall blocks reuse one for all three pairs.
    $stageAt={param([int]$p) $tileRegions.Stage+[long]$branches*$(if($tall){0}else{$p})*$ringBytes}
    # The level pair p (after the first) starts from and adds to.
    $levelBefore={param([int]$p) if($shortened -and $p -eq 2){0}else{$p-1}}
    $fillSource={param([int]$st)
        if($st -eq 0){ return ,@($tileRegions.Input,'shared') }
        if($st % 2){ return ,@((& $stageAt (($st-1)/2)),'branch') }
        ,@(($tileRegions.Levels+[long]$branches*(& $levelBefore ($st/2))*$ringBytes),'branch')
    }
    # Lockstep threads. QuRT matrix lock traps (Kokoro.HmxMatrixProbe.ps1): try-lock is r5 = 2, trap0(#0x1d), 0 in
    # r0 on success; unlock2(0) is r0 = 0, r5 = 1.
    # Spin limit (-SpinLimitMs), in the pool's unused words 512 to 575: +0 the failure word, +4 + 4 k thread k's wait start.
    # The failure word is kind (1 lock, 2 neighbor) + 16 thread + 256 stage of the wait that ran out. A waiting thread
    # never holds the lock, so it leaves by its program's normal exit ($spinExit); the main thread, outside a program, by
    # 'spin_failed'. A thread stuck inside a kernel never reaches a wait: the join still waits for it.
    $spinExit=$null
    $spinStart={ if($SpinLimitMs){ $k=if($spinExit){$thread}else{0}
        $s.Add(@{Op='hwticks';d=6}); & $ptr 8 25 ($poolOffset+512); $s.Add(@{Op='store';s=8;t=6;Offset=(4+4*$k)}) } }
    $spinLeave={ & $call $(if($spinExit){$spinExit}else{'spin_failed'}) }  # a far jump: neither target returns, and both frames hold r31
    $spinCheck={param([int]$kind) if($SpinLimitMs){ $k=if($spinExit){$thread}else{0}; $live=& $label; $time=& $label
        & $ptr 8 25 ($poolOffset+512); $s.Add(@{Op='load';d=9;s=8;Offset=0}); $s.Add(@{Op='imm';d=7;i=0})
        $s.Add(@{Op='eq';d=0;s=9;t=7}); $s.Add(@{Op='jump-p';u=0;Label=$live}); & $spinLeave
        $s.Add(@{Op='label';Name=$live}); $s.Add(@{Op='hwticks';d=6}); $s.Add(@{Op='load';d=9;s=8;Offset=(4+4*$k)}); $s.Add(@{Op='sub';d=6;s=6;t=9})
        & $imm 9 (19200L*$SpinLimitMs); $s.Add(@{Op='gtu';d=0;s=9;t=6}); $s.Add(@{Op='jump-p';u=0;Label=$time})
        & $imm 9 ($kind+16*$k+$(if($spinExit){256*$st}else{0})); $s.Add(@{Op='store';s=8;t=9;Offset=0}); & $spinLeave
        $s.Add(@{Op='label';Name=$time}) } }
    # Every site has a frame and keeps nothing in caller-saved registers over the lock, so a call may take the trap's place.
    # compute_resource_hmx_lock may wait inside: the holder never waits for anything, so that ends. 0 in r0 is held.
    $matrixCall={param([string]$import) & $ptr 14 25 ($poolOffset+512); $s.Add(@{Op='load';d=0;s=14;Offset=60}); $s.Add(@{Op='got-call';Import=$import;d=14})}
    $matrixTry={ if($MatrixLockApi){ & $matrixCall 'compute_resource_hmx_lock' } else { $s.Add(@{Op='imm';d=5;i=2}); $s.Add(@{Op='trap0';i=0x1d}) } }
    $matrixLock={ $again=& $label; $held=& $label
        $tryLock={ & $matrixTry
            $s.Add(@{Op='imm';d=1;i=0}); $s.Add(@{Op='eq';d=0;s=0;t=1}); $s.Add(@{Op='jump-p';u=0;Label=$held}) }
        if($SpinLimitMs){ & $tryLock; & $spinStart }
        $s.Add(@{Op='label';Name=$again})
        if($SpinLimitMs){ $s.Add(@{Op='pause';i=$poolPause}); & $spinCheck 1; & $tryLock }
        else { & $tryLock; $s.Add(@{Op='pause';i=$poolPause}) }
        & $jump $again
        $s.Add(@{Op='label';Name=$held}) }
    $matrixUnlock={ if($MatrixLockApi){ & $matrixCall 'compute_resource_hmx_unlock'; return }; $s.Add(@{Op='imm';d=0;i=0}); $s.Add(@{Op='imm';d=5;i=1}); $s.Add(@{Op='trap0';i=0x1d}) }
    # Register r <- 6 block + add: a thread's progress count after a stage (block constant, or r17 at run time).
    $progressValue={param([int]$r,$block,[int]$add)
        if($null -ne $block){ & $imm $r (6L*$block+$add); return }
        $s.Add(@{Op='imm';d=15;i=6}); $s.Add(@{Op='mpyi';d=$r;s=17;t=15}); $s.Add(@{Op='addi';d=$r;s=$r;i=$add}) }
    # Wait until the thread holding tile 4 j + k - 1 has published its fenced activation window for stage st (its progress word > 6 j' + st).
    $waitNeighbor={param($block,[int]$thread,[int]$st)
        if($null -ne $block -and $thread -eq 0 -and $block -eq 0){ return }
        $neighbor=($thread+$batch-1) % $batch
        & $progressValue 1 $block $(if($thread -eq 0){$st-6}else{$st})
        & $ptr 2 18 ($tileRegions.Progress+4*$neighbor)
        $again=& $label; $ready=& $label
        $isReady={ $s.Add(@{Op='load';d=3;s=2;Offset=0}); $s.Add(@{Op='gt';d=0;s=3;t=1}); $s.Add(@{Op='jump-p';u=0;Label=$ready}) }
        if($SpinLimitMs){ & $isReady; & $spinStart }
        $s.Add(@{Op='label';Name=$again})
        if($SpinLimitMs){ $s.Add(@{Op='pause';i=$poolPause}); & $spinCheck 2; & $isReady }
        else { & $isReady; $s.Add(@{Op='pause';i=$poolPause}) }
        & $jump $again
        $s.Add(@{Op='label';Name=$ready}) }
    # Lockstep telemetry: start an interval, and add the ticks since its start to one of the thread's sums (r6..r9).
    # With the matrix thread each section has its own rows: 4 is the matrix thread, 5 the main thread's whole runs (+0).
    $tickRows={ $lockstepTelemetryOffset-$(if($MatrixThread){4096*[math]::Max(0,[array]::IndexOf(@('_c128','_n128','_n256'),$sfx))}else{0}) }
    $tickStart={param([int]$thread) if(-not $PmuEvents){ return }
        $s.Add(@{Op='hwticks';d=6}); & $ptr 8 25 ((& $tickRows)+32*$thread); $s.Add(@{Op='store';s=8;t=6;Offset=28}) }
    $tickAdd={param([int]$thread,[int]$slot) if(-not $PmuEvents){ return }
        $s.Add(@{Op='hwticks';d=6}); & $ptr 8 25 ((& $tickRows)+32*$thread); $s.Add(@{Op='load';d=9;s=8;Offset=28}); $s.Add(@{Op='sub';d=6;s=6;t=9})
        $s.Add(@{Op='load';d=9;s=8;Offset=$slot}); $s.Add(@{Op='add';d=9;s=9;t=6}); $s.Add(@{Op='store';s=8;t=9;Offset=$slot}) }
    $publish={param($block,[int]$thread,[int]$st)
        # The caller fences the window writes before the matrix-lock attempt.
        # Lock acquisition does not write the window.
        if(-not $RoundedKernels){ $s.Add(@{Op='syncht'}) }
        & $progressValue 1 $block ($st+1); & $ptr 2 18 ($tileRegions.Progress+4*$thread); $s.Add(@{Op='store';s=2;t=1;Offset=0}) }
    # Thread k's tile of block j through every stage, the mean and its output.
    $lockstepTile={param($block,[int]$parity,[int]$thread)
        $w=$thread; $tile=if($null -eq $block){$null}else{$batch*$block+$w}
        # The mirrored slot and the two-batch ring share the same block parity.
        $ringBlock = if ($RoundedKernels -and $null -eq $block -and $ringTiles -eq 2*$batch) { $parity } else { $block }
        & $tickStart $thread
        if($null -eq $block -or ($tile -ge $inputLag -and $tile-$inputLag -lt $tiles)){
            if($null -ne $block){ & $dma 18 ($tileRegions.Input+($tile % $ringTiles)*[long]$tileBytes) $r0Base ($r0Offset+($tile-$inputLag)*[long]$tileBytes) $tileBytes }
            else {
                # In a looped span's run-time steps a windowed input moves with the span, so its tiles are addressed from
                # the run's end step (r16, which the kernels keep, as they keep r17), keeping the code the same in every
                # looped span. Elsewhere (unrolled step loops, whole tensors) tiles are addressed from step 0.
                if($runtimeStep -and $workspace["$wsRole.Input"] -and $workspace["$wsRole.Input"].Windowed){
                    $s.Add(@{Op='sub';d=1;s=17;t=16}); $s.Add(@{Op='asl-i';d=1;s=1;i=$blockShift}); & $imm 15 ($r0Offset+($batch*[long]$j1+$w-$inputLag)*$tileBytes)
                } else { $s.Add(@{Op='asl-i';d=1;s=17;i=$blockShift}); & $imm 15 ($r0Offset+($w-$inputLag)*[long]$tileBytes) }
                $s.Add(@{Op='add';d=1;s=1;t=15}); $s.Add(@{Op='add';d=1;s=1;t=$r0Base})
                & $tileAt 2 $tileRegions.Input $ringTiles $ringBlock $w
                & $dmaRegisters $tileBytes
            }
        }
        & $tickAdd $thread 24
        foreach($st in $stageList){
            $p=[int][math]::Floor($st/2); $half=$st % 2; $src=& $fillSource $st
            $highBase=$fillAt["High.$st"]+$guardBytes; $lowBase=$fillAt["Low.$st"]+$guardBytes
            & $tileAt 0 $src[0] $ringTiles $ringBlock $w; & $tileAt 1 $highBase $ringTiles $ringBlock $w; & $tileAt 2 $lowBase $ringTiles $ringBlock $w
            & $ptr 3 18 ($tileRegions.Kms+$st*$kmsBytes); $s.Add(@{Op='imm';d=4;i=1})
            if($ControllerContact){ & $controllerPointer 5 $block 0 ($w-$p) }
            & $tickStart $thread
            if($leveled){ & $ptr 2 25 $levelTableAt; & $levelTile 5 $block ($w-$p) }
            & $call $(if($parity -and $w -ge $batch-2){"body_turnsB_$($src[1])_mirror$leveled$sfx"}else{"body_turnsB_$($src[1])$leveled$sfx"})
            & $tickAdd $thread 12
            if($null -ne $block){
                $phys=$tile % $ringTiles
                for($branch=0;$branch -lt $branches;$branch++){
                    $fx=& $edgeFix $tile (& $stageRows $branch $st); if($null -eq $fx){ continue }
                    $deltas=@(0L); if($phys -ge $ringTiles-2){ $deltas+=-$ringBytes }
                    foreach($delta in $deltas){
                        $hiAt=$highBase+$branch*$fillBytes+$phys*[long]$tileBytes+$delta; $loAt=$lowBase+$branch*$fillBytes+$phys*[long]$tileBytes+$delta
                        if($fx -is [string]){ & $fill $hiAt 1 0x80008000L; if(-not $noLowRings){ & $fill $loAt 1 0 } } else { & $padRows $hiAt 0x8000 $fx[0] $fx[1]; if(-not $noLowRings){ & $padRows $loAt 0 $fx[0] $fx[1] } }
                    }
                }
            }
            # The fenced fill and the neighbor dependency are complete when this thread takes the matrix lock.
            # The next tile's residual comes from an earlier stage, already complete at publication.
            # The lock serializes HMX while workers combine disjoint output tiles.
            & $tickStart $thread; & $waitNeighbor $block $thread $st; & $tickAdd $thread 8
            $s.Add(@{Op='syncht'}); & $tickStart $thread; & $matrixLock; & $publish $block $thread $st; & $tickAdd $thread 0; & $tickStart $thread
            for($branch=0;$branch -lt $branches;$branch++){
                $at=6*$branch+$st
                & $tileAt 0 ($highBase+$branch*$fillBytes) $ringTiles $ringBlock $w; & $tileAt 1 ($lowBase+$branch*$fillBytes) $ringTiles $ringBlock $w
                & $ptr 2 18 $tileWeightAt[$at]; & $ptr 3 18 ($tileRegions.Records+$at*$recordBytes+$tablesAt); $s.Add(@{Op='imm';d=4;i=1}); & $ptr 5 18 ($tileRegions.Planes+$branch*$planesStride+$w*[long]$tileBytes)
                & $call "body_convB_b${branch}_s$st$sfx"
            }
            & $matrixUnlock; & $tickAdd $thread 4; $s.Add(@{Op='syncht'})
            & $tickStart $thread
            $rAt=$tileRegions.Records+$st*$recordBytes
            & $ptr 0 18 ($tileRegions.Planes+$w*[long]$tileBytes); & $ptr 2 18 ($rAt+$ratiosAt); $s.Add(@{Op='imm';d=3;i=1})
            if($half -eq 0){ & $tileAt 1 ($tileRegions.Stage+[long]$branches*$p*$ringBytes) $ringTiles $ringBlock $w; & $call "body_combine_convB$sfx" }
            else {
                $residual=if($p -eq 0){@($tileRegions.Input,'shared')}else{@(($tileRegions.Levels+[long]$branches*(& $levelBefore $p)*$ringBytes),'branch')}
                & $tileAt 1 ($tileRegions.Levels+[long]$branches*$p*$ringBytes) $ringTiles $ringBlock $w; & $tileAt 5 $residual[0] $ringTiles $ringBlock ($w-1)
                & $call "body_combine_residualB_$($residual[1])$sfx"
                if($null -ne $block){
                    $lo=32*($tile-$p-1-$(if($p -eq 0){$inputLag}else{0}))
                    if($lo -lt $Frames -and $lo+31 -ge $Frames){ for($branch=0;$branch -lt $branches;$branch++){ & $padRows ($tileRegions.Levels+([long]$branches*$p+$branch)*$ringBytes+($tile % $ringTiles)*[long]$tileBytes) 0x8000 ($Frames-$lo) 32 } }
                }
            }
            & $tickAdd $thread 16

        }
        # The output tile (position m - 3): the three branches' mean, or one branch's last level.
        & $tickStart $thread
        if($branches -eq 3){
            for($branch=0;$branch -lt 3;$branch++){ & $tileAt $branch ($tileRegions.Levels+(6L+$branch)*$ringBytes) $ringTiles $ringBlock $w }
            & $ptr 3 18 ($tileRegions.Mean+$w*[long]$tileBytes); $s.Add(@{Op='imm';d=4;i=1}); & $call "body_mean$sfx"; $s.Add(@{Op='syncht'})
        }
        $outRing=$tileRegions.Levels+2L*$ringBytes
        if($null -ne $block){
            $outAt=if($branches -eq 3){$tileRegions.Mean+$w*[long]$tileBytes}else{$outRing+($tile % $ringTiles)*[long]$tileBytes}
            if($tile-3 -ge 0 -and $tile-3 -lt $tiles){ & $dma 25 ($finalOffset+($tile-3)*[long]$tileBytes) 18 $outAt $tileBytes }
        } else {
            if($branches -eq 3){ & $ptr 1 18 ($tileRegions.Mean+$w*[long]$tileBytes) } else { & $tileAt 1 $outRing $ringTiles $ringBlock $w }
            if($runtimeStep -and $workspace["$wsRole.Final"] -and $workspace["$wsRole.Final"].Windowed){
                $s.Add(@{Op='sub';d=2;s=17;t=16}); $s.Add(@{Op='asl-i';d=2;s=2;i=$blockShift}); & $imm 15 ($finalOffset+($batch*[long]$j1+$w-3L)*$tileBytes)
            } else { $s.Add(@{Op='asl-i';d=2;s=17;i=$blockShift}); & $imm 15 ($finalOffset+($w-3L)*$tileBytes) }
            $s.Add(@{Op='add';d=2;s=2;t=15}); $s.Add(@{Op='add';d=2;s=2;t=25})
            & $dmaRegisters $tileBytes
        }
        & $tickAdd $thread 20
    }
    # Thread k's program: r0 VTCM base, r1 the DDR workspace, r2 the input buffer; r16 to r27 saved; r24 its own DMA
    # descriptor slots in its frame. It runs the section's steps j0 .. j1 - 1.
    # Steps j0 .. j1 - 1 of the bound section: a step that needs edge treatment unrolled at its block, each run of
    # uniform steps as a loop over r17 whose body is `period` steps (ring slot parities), steps the period leaves over
    # unrolled. step: {param($block, $parity)}.
    # Compare in output samples. Every worker takes the same exit after an entire ring period.
    $checkExtent={param([string]$exitLabel,[int]$threshold,[int]$stride=0)
        $continueLabel=& $label
        & $ptr 4 25 ($poolOffset+16)
        $s.Add(@{Op='load';d=4;s=4;Offset=0})
        & $imm 5 $threshold
        if($stride){
            & $imm 6 $stride
            $s.Add(@{Op='mpyi';d=6;s=17;t=6})
            $s.Add(@{Op='add';d=5;s=5;t=6})
            $s.Add(@{Op='imm';d=6;i=0})
            $s.Add(@{Op='max';d=5;s=5;t=6})
        }
        $s.Add(@{Op='gtu';d=0;s=4;t=5})
        $s.Add(@{Op='jump-p';u=0;Label=$continueLabel})
        if($sectionSchedule -eq 'Chunked' -and $AsyncWeights){ $s.Add(@{Op='dmwait';d=0}) }
        & $call $exitLabel
        $s.Add(@{Op='label';Name=$continueLabel})
    }
    $stepRange={param([int]$j0,[int]$j1,[scriptblock]$step,[int]$period)
        if($ValidPcmSpans){
            $rangeDone=& $label
            $samplesPerTile=if($Channels -eq 256){960}else{160}
            # Drain the delayed residual outputs and leave context for both fronts and the tail.
            $halo=if($sec.Source){12}else{8}
            if($j0*$batch -gt $halo){ & $checkExtent $rangeDone (($j0*$batch-$halo)*$samplesPerTile) }
        }
        $j=$j0
        while($j -lt $j1){
            if(& $edgeStep $j){ & $step $j ($j % 2); $j++; continue }
            $end=$j; while($end -lt $j1 -and -not (& $edgeStep $end)){ $end++ }
            $loopEnd=$j+$period*[int][math]::Floor(($end-$j)/$period)
            if($pull -and $pullThread -ge 0 -and $end-$j -ge 2){
                # With the ring mailbox the end follows from the first step: r17 then holds the only word here that depends on
                # the length, a plain immediate pair the stream's end can rewrite per span.
                & $imm 17 $j; if($InputRingMailbox){ $s.Add(@{Op='addi';d=16;s=17;i=($end-$j)}) } else { & $imm 16 $end }
                $outerRepeat=$dmaRepeat; $dmaRepeat=$outerRepeat*[long]($end-$j)
                & $pullRegion $pullThread $(if($ValidPcmSpans){$halo}else{-1}); $dmaRepeat=$outerRepeat
                # A region cut short by the valid PCM ends where the loop below would have left: every hand takes this exit.
                if($ValidPcmSpans){ & $checkExtent $rangeDone (-$halo*$samplesPerTile) ($batch*$samplesPerTile) }
                $j=$end; continue
            }
            if($sectionSchedule -eq 'Chunked' -and $Brigade -and $tall -and $branches -eq 3 -and $period -eq 1 -and $end-$j -ge 2){
                & $brigadeRegion $j $end
                if($ValidPcmSpans){ & $checkExtent $rangeDone (-$halo*$samplesPerTile) ($batch*$samplesPerTile) }
                $j=$end; continue
            }
            if($loopEnd -gt $j){
                & $imm 17 $j
                $steps=& $label; $stepsDone=& $label
                $s.Add(@{Op='label';Name=$steps})
                $outerRepeat=$dmaRepeat; $dmaRepeat=$outerRepeat*[long](($loopEnd-$j)/$period)
                for($i=0;$i -lt $period;$i++){ & $step $null (($j+$i) % 2); $s.Add(@{Op='addi';d=17;s=17;i=1}) }
                $dmaRepeat=$outerRepeat
                if($ValidPcmSpans){
                    & $checkExtent $rangeDone (-$halo*$samplesPerTile) ($batch*$samplesPerTile)
                }
                & $imm 15 $loopEnd; $s.Add(@{Op='eq';d=0;s=17;t=15}); $s.Add(@{Op='jump-p';u=0;Label=$stepsDone}); & $jump $steps
                $s.Add(@{Op='label';Name=$stepsDone})
            }
            for($k=$loopEnd;$k -lt $end;$k++){ & $step $k ($k % 2) }
            $j=$end
        }
        if($ValidPcmSpans){$s.Add(@{Op='label';Name=$rangeDone})}
    }
    # Pull region (-MatrixThread): uniform steps r17 .. r16 - 1, at run time. Tile t's state word is 16 t + phase: 2 st + 1 its
    # convolutions st wait for a hand, 14 a hand or the matrix thread has it, 15 done.
    # A hand claims the oldest tile whose convolutions are ready (locked compare and swap), combines and fills its next
    # stage; with none ready it starts tile n once tile n - 6 is done, so a ring slot's last reader is past before its reuse.
    # Convolutions st of tile t read tiles t - 1 and t - 2: they wait for those tiles' fills st (8 t + fills published).
    # r26 the list, r27 the limit, r21 the next tile, r17 and r19 the claimed tile and phase, r23 set while idle.
    $listSlot={param([int]$r,[int]$tileReg,[int]$at) $s.Add(@{Op='imm';d=15;i=7}); $s.Add(@{Op='and';d=$r;s=$tileReg;t=15}); $s.Add(@{Op='asl-i';d=$r;s=$r;i=2}); $s.Add(@{Op='addi';d=$r;s=$r;i=$at}); $s.Add(@{Op='add';d=$r;s=$r;t=26})}
    $listValue={param([int]$r,[int]$tileReg,[int]$shift,[int]$add) $s.Add(@{Op='asl-i';d=$r;s=$tileReg;i=$shift}); $s.Add(@{Op='addi';d=$r;s=$r;i=$add})}
    # Fills published, 8 t + count, in two copies 32 bytes apart: any eight tiles in a row are eight words in a row.
    $setFills={param([int]$count) & $listSlot 2 17 192; & $listValue 1 17 3 $count; $s.Add(@{Op='store';s=2;t=1;Offset=0}); $s.Add(@{Op='store';s=2;t=1;Offset=32})}
    # Pack the steps from $from on. The address words of $calls stay as they are: the layout fills them in.
    $packControl={param([int]$from) if(-not $VectorPackets){ return }
        foreach($record in $calls){ $record.low.Pack=0; $record.high.Pack=0 }
        $tail=Group-HexagonPackets $s.GetRange($from,$s.Count-$from).ToArray() -Control; $s.RemoveRange($from,$s.Count-$from); foreach($step in $tail){ $s.Add($step) } }
    $tailJoin=$false; $phases=6; $stateShift=4
    # Joined tail (-JoinedTail, a looped span's run): tile t goes on from its mean, the final tensor's tile t - 3, through
    # stage 6, conv_post of tile t - 4 and its spectrum, and stage 7, the iSTFT of tile t - 5 and its PCM. Both
    # convolutions read tiles t - 2 .. t of their ring, as the section's do. Its state words are 32 t + phase: 2 st + 1
    # ready, 30 taken, 31 done. A stage's planes take the tile's slot of the section's planes: six planes of 4 KiB.
    $joinStride=8L*8192
    $copyTiles={param([long]$src,[long]$dst,[long]$bytes) & $ptr 7 18 ($src+1024); & $ptr 8 18 ($dst+1024); & $imm 9 ($bytes/2048); & $call 'history_copy_croutons'}
    # The tile in slot 6 or 7 of a ring goes to its guard tile too. $shift: 13 for 8 KiB tiles, 12 for the spectrum's.
    $joinMirror={param([long[]]$rings,[int]$shift) $plain=& $label; $bytes=1L -shl $shift
        $s.Add(@{Op='imm';d=7;i=7}); $s.Add(@{Op='and';d=6;s=17;t=7}); $s.Add(@{Op='imm';d=7;i=6}); $s.Add(@{Op='gtu';d=0;s=7;t=6}); $s.Add(@{Op='jump-p';u=0;Label=$plain})
        foreach($ring in $rings){ & $joinSlot 7 ($ring+1024) $shift; & $imm 8 (-8*$bytes); $s.Add(@{Op='add';d=8;s=7;t=8}); & $imm 9 ($bytes/2048); & $call 'history_copy_croutons' }
        $s.Add(@{Op='label';Name=$plain}) }
    # r <- tile r17's slot in a ring whose first slot (after the guards) is at base.
    $joinSlot={param([int]$r,[long]$base,[int]$shift) $s.Add(@{Op='imm';d=15;i=7}); $s.Add(@{Op='and';d=$r;s=17;t=15}); $s.Add(@{Op='asl-i';d=$r;s=$r;i=$shift}); & $imm 15 $base; $s.Add(@{Op='add';d=$r;s=$r;t=15}); $s.Add(@{Op='add';d=$r;s=$r;t=18}) }
    # Before the run: the final tensor's four tiles before its first mean through the leaky ReLU, two spectrum tiles, and
    # in the list the address tile 0's PCM would have.
    $joinPrime={
        & $mark 'Boundary' 'Tail'; & $sync
        & $wsCheck 'Main128.Final' $span.Index 'Read' ($span.T0-2) ($span.T1+2)
        $first=$batch*($span.K0-(& $runOrigin $span.K0)); $slot=($first+4)%8
        if($batch -ne 4 -or $span.T0 -ne $batch*$span.K0-5 -or $span.T1 -ne $batch*$span.K1-5 -or $slot%4){ throw 'A joined tail makes the PCM of its own steps.' }
        & $dma 18 $tileRegions.TailWeights 21 $tailWeightOffset 172032; & $dma 18 $tileRegions.TailTables 22 $tailParameterOffset 16384
        & $dma 18 $tileRegions.Mean 25 ($finalOffset+($span.T0-2)*8192L) 32768
        & $ptr 0 18 $tileRegions.Mean; & $ptr 1 18 ($tileRegions.TailHigh+(2+$slot)*8192L); & $ptr 2 18 ($tileRegions.TailLow+(2+$slot)*8192L); & $imm 3 256; & $call 'body_leaky'
        if($slot){ foreach($ring in $tileRegions.TailHigh,$tileRegions.TailLow){ & $copyTiles ($ring+8*8192L) $ring 16384 } }
        $s.Add(@{Op='syncht'})
        & $ptr 0 18 ($tileRegions.TailHigh+(3+$slot)*8192L); & $ptr 1 18 ($tileRegions.TailLow+(3+$slot)*8192L); & $ptr 2 18 $tileRegions.TailWeights; & $ptr 3 18 $tileRegions.TailTables; & $imm 4 2; & $ptr 5 18 $tileRegions.Planes; & $call 'body_conv_post_j'
        $s.Add(@{Op='syncht'})
        & $ptr 0 18 $tileRegions.Planes; & $ptr 1 18 $tileRegions.TailScratch; & $ptr 2 18 ($tileRegions.TailSpectrum+(4+$slot)*4096L); & $ptr 3 18 ($tileRegions.TailTables+8192); & $imm 4 2; & $call 'body_planes_spectrum_j'
        if($slot){ foreach($ring in $tileRegions.TailSpectrum,$tileRegions.TailSpectrumLow){ & $copyTiles ($ring+8*4096L) $ring 8192 } }
        $pcmFrom=$s.Count
        if($PcmRing){ $pcmSlotAt=$pcmRingAt+($span.Index % $InputRing)*$pcmSlotBytes; & $ptr 1 20 ($pcmSlotAt-320L*$first)
            if($s[$pcmFrom].Op -cne 'lo'){ throw 'A PCM slot address is not an immediate.' }; $s[$pcmFrom].Ring=@{Base=($pcmRingAt-320L*$first);SlotBytes=$pcmSlotBytes;Slots=$InputRing} }
        else { & $ptr 1 23 ($pcmOffset+320L*($span.T0-$first)) }
        & $ptr 2 25 $listOffset; $s.Add(@{Op='store';s=2;t=1;Offset=80}); $s.Add(@{Op='syncht'})
        & $mark 'Tail' 'Main128' }
    $setState={param([int]$phase) & $listSlot 2 17 128; & $listValue 1 17 $stateShift $phase; $s.Add(@{Op='store';s=2;t=1;Offset=0})}
    $waitWord={param([int]$baseReg,[int]$offset,[int]$valueReg)   # until the word equals the register
        $again=& $label; $ready=& $label
        $s.Add(@{Op='load';d=3;s=$baseReg;Offset=$offset}); $s.Add(@{Op='eq';d=0;s=3;t=$valueReg}); $s.Add(@{Op='jump-p';u=0;Label=$ready}); & $spinStart
        $s.Add(@{Op='label';Name=$again}); $s.Add(@{Op='pause';i=$poolPause}); & $spinCheck 3
        $s.Add(@{Op='load';d=3;s=$baseReg;Offset=$offset}); $s.Add(@{Op='eq';d=0;s=3;t=$valueReg}); $s.Add(@{Op='jump-p';u=0;Label=$ready}); & $jump $again
        $s.Add(@{Op='label';Name=$ready}) }
    $pullFill={param([int]$st)
        $src=& $fillSource $st; $highBase=$fillAt["High.$st"]+$guardBytes; $mirror=& $label; $filled=& $label
        & $tileAt 0 $src[0] $ringTiles $null 0; & $tileAt 1 $highBase $ringTiles $null 0; $s.Add(@{Op='addi';d=2;s=1;i=0}); & $ptr 3 18 ($tileRegions.Kms+$st*$kmsBytes); $s.Add(@{Op='imm';d=4;i=1})
        if($leveled){ & $ptr 2 25 $levelTableAt; $s.Add(@{Op='addi';d=5;s=17;i=(-[int][math]::Floor($st/2))}) }
        & $tickStart $thread
        $s.Add(@{Op='imm';d=7;i=($ringTiles-1)}); $s.Add(@{Op='and';d=6;s=17;t=7}); $s.Add(@{Op='imm';d=7;i=($ringTiles-3)}); $s.Add(@{Op='gtu';d=0;s=6;t=7}); $s.Add(@{Op='jump-p';u=0;Label=$mirror})
        & $call "body_turnsB_$($src[1])$leveled$sfx"; & $jump $filled
        $s.Add(@{Op='label';Name=$mirror}); & $call "body_turnsB_$($src[1])_mirror$leveled$sfx"
        $s.Add(@{Op='label';Name=$filled}); & $tickAdd $thread 12
        $s.Add(@{Op='syncht'}); & $setFills ($st+1) }
    # The first step after which the loop of $stepRange would leave, in r16: two-step periods from r17, the smallest end e
    # with ($batch e - halo) * samples per tile >= the valid samples, at most the planned end. No limit is a large word.
    $validEnd={param([int]$halo)
        $some=& $label; $shift=if($Channels -eq 256){6}else{5}; $odd=if($Channels -eq 256){15}else{5}
        & $ptr 4 25 ($poolOffset+16); $s.Add(@{Op='load';d=4;s=4;Offset=0}); $s.Add(@{Op='imm';d=5;i=0}); $s.Add(@{Op='gtu';d=0;s=4;t=5}); $s.Add(@{Op='jump-p';u=0;Label=$some}); $s.Add(@{Op='imm';d=4;i=1})
        # Tiles of valid samples, rounded up: (valid - 1) / (odd << shift) + 1, by a reciprocal exact for every 32-bit word. No samples count as one.
        $s.Add(@{Op='label';Name=$some}); $s.Add(@{Op='addi';d=4;s=4;i=-1}); $s.Add(@{Op='lsr-i';d=4;s=4;i=$shift}); & $imm 5 ([long][math]::Ceiling(4294967296/$odd)); $s.Add(@{Op='mpyu-d';d=4;s=4;t=5})
        $s.Add(@{Op='addi';d=4;s=5;i=(1+$halo+$batch-1)}); $s.Add(@{Op='lsr-i';d=4;s=4;i=2}); $s.Add(@{Op='sub';d=4;s=4;t=17}); $s.Add(@{Op='imm';d=5;i=1}); $s.Add(@{Op='max';d=4;s=4;t=5})
        $s.Add(@{Op='addi';d=4;s=4;i=1}); $s.Add(@{Op='lsr-i';d=4;s=4;i=1}); $s.Add(@{Op='asl-i';d=4;s=4;i=1}); $s.Add(@{Op='add';d=4;s=4;t=17}); $s.Add(@{Op='min';d=16;s=4;t=16}) }
    # -halo: at least 0 ends the region at the valid PCM. Hand 0 reads that word once and the others take its limit.
    $pullRegion={param([int]$thread,[int]$halo=-1)
        $phases=if($tailJoin){8}else{6}; $stateShift=if($tailJoin){5}else{4}; $taken=(1 -shl $stateShift)-2; $done=$taken+1
        $from=$s.Count; $st=0; $batchShift=0; $blockShift=$tileShift   # the ring addresses take a tile in r17 here, not a block
        $loop=& $label; $try=& $label; $begin=& $label; $idle=& $label; $wasIdle=& $label; $leave=& $label; $start=& $label; $got=& $label
        & $ptr 26 25 $listOffset
        $s.Add(@{Op='load';d=22;s=26;Offset=(256+4*$thread)}); $s.Add(@{Op='addi';d=22;s=22;i=1}); $s.Add(@{Op='syncht'}); $s.Add(@{Op='store';s=26;t=22;Offset=(256+4*$thread)})
        if($thread -eq 0){
            for($k=1;$k -lt $batch;$k++){ & $waitWord 26 (256+4*$k) 22 }
            $s.Add(@{Op='addi';d=21;s=22;i=-1}); & $waitWord 26 320 21
            if($halo -ge 0){ & $validEnd $halo }
            $s.Add(@{Op='asl-i';d=21;s=17;i=2}); $s.Add(@{Op='store';s=26;t=21;Offset=64}); $s.Add(@{Op='store';s=26;t=21;Offset=72}); $s.Add(@{Op='asl-i';d=1;s=16;i=2}); $s.Add(@{Op='store';s=26;t=1;Offset=68})
            for($k=1;$k -le 8;$k++){ $s.Add(@{Op='addi';d=17;s=21;i=(-$k)}); & $setState $done; & $setFills ($phases+1) }
            & $addr 0 "body_matrix$sfx$(if($tailJoin){'_j'})"; $s.Add(@{Op='store';s=26;t=0;Offset=8}); $s.Add(@{Op='store';s=26;t=18;Offset=12}); $s.Add(@{Op='store';s=26;t=25;Offset=16})
            $s.Add(@{Op='syncht'}); $s.Add(@{Op='store';s=26;t=22;Offset=0}); $s.Add(@{Op='addi';d=0;s=26;i=0}); $s.Add(@{Op='imm';d=1;i=1}); $s.Add(@{Op='trap0';i=0x11})
        } else { & $waitWord 26 0 22 }
        $s.Add(@{Op='load';d=27;s=26;Offset=68}); $s.Add(@{Op='imm';d=23;i=0})
        if($halo -ge 0 -and $thread){ $s.Add(@{Op='lsr-i';d=16;s=27;i=2}) }
        $s.Add(@{Op='label';Name=$loop}); $s.Add(@{Op='load';d=21;s=26;Offset=64})
        for($k=6;$k -ge 1;$k--){ $next=& $label
            $s.Add(@{Op='addi';d=17;s=21;i=(-$k)}); & $listSlot 2 17 128; $s.Add(@{Op='load';d=19;s=2;Offset=0}); $s.Add(@{Op='asl-i';d=4;s=17;i=$stateShift}); $s.Add(@{Op='sub';d=19;s=19;t=4})
            $s.Add(@{Op='imm';d=4;i=(2*$phases)}); $s.Add(@{Op='gtu';d=0;s=4;t=19}); $yes=& $label; $s.Add(@{Op='jump-p';u=0;Label=$yes}); & $jump $next
            $s.Add(@{Op='label';Name=$yes}); $s.Add(@{Op='imm';d=4;i=1}); $s.Add(@{Op='and';d=5;s=19;t=4}); $s.Add(@{Op='eq';d=0;s=5;t=4}); $s.Add(@{Op='jump-p';u=0;Label=$try})
            $s.Add(@{Op='label';Name=$next}) }
        $s.Add(@{Op='gt';d=0;s=27;t=21}); $s.Add(@{Op='jump-p';u=0;Label=$begin})
        # Every tile has started: leave when the last six are done.
        for($k=6;$k -ge 1;$k--){ $next=& $label; $s.Add(@{Op='addi';d=17;s=21;i=(-$k)}); & $listSlot 2 17 128; & $listValue 4 17 $stateShift $done; $s.Add(@{Op='load';d=3;s=2;Offset=0}); $s.Add(@{Op='eq';d=0;s=3;t=4}); $s.Add(@{Op='jump-p';u=0;Label=$next}); & $jump $idle; $s.Add(@{Op='label';Name=$next}) }
        & $jump $leave
        $s.Add(@{Op='label';Name=$begin}); $s.Add(@{Op='addi';d=17;s=21;i=-6}); & $listSlot 2 17 128; & $listValue 4 17 $stateShift $done; $s.Add(@{Op='load';d=3;s=2;Offset=0}); $s.Add(@{Op='eq';d=0;s=3;t=4}); $s.Add(@{Op='jump-p';u=0;Label=$start})
        $s.Add(@{Op='label';Name=$idle}); $s.Add(@{Op='imm';d=4;i=1}); $s.Add(@{Op='eq';d=0;s=23;t=4}); $s.Add(@{Op='jump-p';u=0;Label=$wasIdle}); $s.Add(@{Op='imm';d=23;i=1}); & $tickStart $thread; & $spinStart
        $s.Add(@{Op='label';Name=$wasIdle}); $s.Add(@{Op='pause';i=$poolPause}); & $spinCheck 3; & $jump $loop
        # Claims. A lost race takes the timed wait, then looks again from the oldest tile: no path here can repeat without a time limit.
        $s.Add(@{Op='label';Name=$try}); $s.Add(@{Op='load-locked';d=3;s=2}); $s.Add(@{Op='asl-i';d=4;s=17;i=$stateShift}); $s.Add(@{Op='add';d=5;s=4;t=19}); $same=& $label; $s.Add(@{Op='eq';d=0;s=3;t=5}); $s.Add(@{Op='jump-p';u=0;Label=$same}); & $jump $idle
        $s.Add(@{Op='label';Name=$same}); $s.Add(@{Op='addi';d=4;s=4;i=$taken}); $s.Add(@{Op='store-locked';d=0;s=2;t=4}); $s.Add(@{Op='jump-p';u=0;Label=$got}); & $jump $idle
        $s.Add(@{Op='label';Name=$start}); $s.Add(@{Op='addi';d=2;s=26;i=64}); $s.Add(@{Op='load-locked';d=3;s=2}); $same=& $label; $s.Add(@{Op='eq';d=0;s=3;t=21}); $s.Add(@{Op='jump-p';u=0;Label=$same}); & $jump $idle
        $mine=& $label; $s.Add(@{Op='label';Name=$same}); $s.Add(@{Op='addi';d=4;s=21;i=1}); $s.Add(@{Op='store-locked';d=0;s=2;t=4}); $s.Add(@{Op='jump-p';u=0;Label=$mine}); & $jump $idle
        $s.Add(@{Op='label';Name=$mine}); $s.Add(@{Op='addi';d=17;s=21;i=0}); & $setState $taken; $s.Add(@{Op='imm';d=19;i=($taken-1)})
        $s.Add(@{Op='label';Name=$got}); $busy=& $label; $s.Add(@{Op='imm';d=4;i=0}); $s.Add(@{Op='eq';d=0;s=23;t=4}); $s.Add(@{Op='jump-p';u=0;Label=$busy}); $s.Add(@{Op='imm';d=23;i=0}); & $tickAdd $thread 8; $s.Add(@{Op='label';Name=$busy})
        $jobs=@(for($st=0;$st -lt $phases;$st++){ & $label }); foreach($st in @($stageList)+@(if($tailJoin){6,7})){ $s.Add(@{Op='imm';d=4;i=(2*$st+1)}); $s.Add(@{Op='eq';d=0;s=19;t=4}); $s.Add(@{Op='jump-p';u=0;Label=$jobs[$st]}) }
        $st=0; & $tickStart $thread
        # In a looped span a windowed tensor moves with the span: its tiles are addressed from the region's limit r27, which is
        # there the run's planned end, as $lockstepTile addresses them from r16.
        $windowedIn=$runtimeStep -and $workspace["$wsRole.Input"] -and $workspace["$wsRole.Input"].Windowed; $windowedOut=$runtimeStep -and $workspace["$wsRole.Final"] -and $workspace["$wsRole.Final"].Windowed
        if($windowedIn){ $s.Add(@{Op='sub';d=1;s=17;t=27}); $s.Add(@{Op='asl-i';d=1;s=1;i=$tileShift}); & $imm 15 ($r0Offset+($batch*[long]$j1-$inputLag)*$tileBytes) }
        else { $s.Add(@{Op='asl-i';d=1;s=17;i=$tileShift}); & $imm 15 ($r0Offset-$inputLag*$tileBytes) }
        $s.Add(@{Op='add';d=1;s=1;t=15}); $s.Add(@{Op='add';d=1;s=1;t=$r0Base}); & $tileAt 2 $tileRegions.Input $ringTiles $null 0; & $dmaRegisters $tileBytes
        & $tickAdd $thread 24; & $pullFill 0; & $jump $loop
        foreach($st in $stageList){
            $p=[int][math]::Floor($st/2); $s.Add(@{Op='label';Name=$jobs[$st]}); & $tickStart $thread
            & $tileAt 0 $tileRegions.Planes $ringTiles $null 0; & $ptr 2 18 ($tileRegions.Records+$st*$recordBytes+$ratiosAt); $s.Add(@{Op='imm';d=3;i=1})
            if($st % 2 -eq 0){ & $tileAt 1 ($tileRegions.Stage+[long]$branches*$p*$ringBytes) $ringTiles $null 0; & $call "body_combine_convB$sfx" }
            else {
                $residual=if($p -eq 0){@($tileRegions.Input,'shared')}else{@(($tileRegions.Levels+[long]$branches*(& $levelBefore $p)*$ringBytes),'branch')}
                & $tileAt 1 ($tileRegions.Levels+[long]$branches*$p*$ringBytes) $ringTiles $null 0; & $tileAt 5 $residual[0] $ringTiles $null -1
                & $call "body_combine_residualB_$($residual[1])$sfx" }
            & $tickAdd $thread 16
            if($st -lt 5){ & $pullFill $(if($shortened -and $st -eq 1){4}else{$st+1}); & $jump $loop; continue }
            & $tickStart $thread
            if($branches -eq 3){
                for($branch=0;$branch -lt 3;$branch++){ & $tileAt $branch ($tileRegions.Levels+(6L+$branch)*$ringBytes) $ringTiles $null 0 }
                & $ptr 3 18 ($tileRegions.Mean+$thread*[long]$tileBytes); $s.Add(@{Op='imm';d=4;i=1}); & $call "body_mean$sfx"; $s.Add(@{Op='syncht'}); & $ptr 1 18 ($tileRegions.Mean+$thread*[long]$tileBytes)
            } else { & $tileAt 1 ($tileRegions.Levels+2L*$ringBytes) $ringTiles $null 0 }
            if($tailJoin){ $write=& $label; $written=& $label   # only the next span's tail reads the final tensor: its last four tiles
                $s.Add(@{Op='sub';d=4;s=17;t=27}); & $imm 5 -5; $s.Add(@{Op='gt';d=0;s=4;t=5}); $s.Add(@{Op='jump-p';u=0;Label=$write}); & $jump $written; $s.Add(@{Op='label';Name=$write}) }
            if($windowedOut){ $s.Add(@{Op='sub';d=2;s=17;t=27}); $s.Add(@{Op='asl-i';d=2;s=2;i=$tileShift}); & $imm 15 ($finalOffset+($batch*[long]$j1-3L)*$tileBytes) }
            else { $s.Add(@{Op='asl-i';d=2;s=17;i=$tileShift}); & $imm 15 ($finalOffset-3L*$tileBytes) }
            $s.Add(@{Op='add';d=2;s=2;t=15}); $s.Add(@{Op='add';d=2;s=2;t=25}); & $dmaRegisters $tileBytes
            if($tailJoin){ $s.Add(@{Op='label';Name=$written})
                & $ptr 0 18 ($tileRegions.Mean+$thread*[long]$tileBytes); & $joinSlot 1 ($tileRegions.TailHigh+16384) 13; & $joinSlot 2 ($tileRegions.TailLow+16384) 13; & $imm 3 64; & $call 'body_leaky'
                & $joinMirror @(($tileRegions.TailHigh+16384),($tileRegions.TailLow+16384)) 13
                & $tickAdd $thread 20; $s.Add(@{Op='syncht'}); & $setFills 7; & $jump $loop; continue }
            & $tickAdd $thread 20; $s.Add(@{Op='syncht'}); & $setState $done; & $jump $loop
        }
        if($tailJoin){ $scratch=$tileRegions.TailScratch+$thread*12288L
            $s.Add(@{Op='label';Name=$jobs[6]}); & $tickStart $thread; & $joinSlot 0 $tileRegions.Planes 13; & $ptr 1 18 $scratch; & $joinSlot 2 ($tileRegions.TailSpectrum+8192) 12; & $ptr 3 18 ($tileRegions.TailTables+8192); & $imm 4 1; & $call 'body_planes_spectrum_j'
            & $joinMirror @(($tileRegions.TailSpectrum+8192),($tileRegions.TailSpectrumLow+8192)) 12
            & $tickAdd $thread 0; $s.Add(@{Op='syncht'}); & $setFills 8; & $jump $loop
            $s.Add(@{Op='label';Name=$jobs[7]}); & $tickStart $thread; & $joinSlot 0 $tileRegions.Planes 13; & $ptr 1 18 ($scratch+4096); & $ptr 2 18 ($scratch+8192); & $imm 3 1; & $call 'body_pcm_combine_pack_j'
            $s.Add(@{Op='syncht'}); $s.Add(@{Op='load';d=2;s=26;Offset=80}); $s.Add(@{Op='imm';d=4;i=320}); $s.Add(@{Op='mpyi';d=4;s=17;t=4}); $s.Add(@{Op='add';d=2;s=2;t=4}); & $ptr 1 18 ($scratch+8192); & $dmaRegisters 320
            & $tickAdd $thread 4; $s.Add(@{Op='syncht'}); & $setState $done; & $jump $loop
        }
        # The steps after the region find this hand's progress word as the region's last step would have left it.
        $s.Add(@{Op='label';Name=$leave}); $idled=& $label; $s.Add(@{Op='imm';d=4;i=0}); $s.Add(@{Op='eq';d=0;s=23;t=4}); $s.Add(@{Op='jump-p';u=0;Label=$idled}); & $tickAdd $thread 8; $s.Add(@{Op='label';Name=$idled})
        $s.Add(@{Op='addi';d=17;s=16;i=0}); $s.Add(@{Op='imm';d=15;i=6}); $s.Add(@{Op='mpyi';d=1;s=17;t=15}); & $ptr 2 18 ($tileRegions.Progress+4*$thread); $s.Add(@{Op='syncht'}); $s.Add(@{Op='store';s=2;t=1;Offset=0})
        & $packControl $from
    }
    # The matrix thread's body for one region (r0 VTCM, r1 workspace): it holds the matrix lock and runs the oldest tile whose
    # convolutions can run, until every tile's have. It alone knows what it ran: next[t] = 8 t + the next stage, on its
    # stack in two copies like the fills; a tile with none left gives its slot to tile t + 8. Convolutions can run once the
    # fills of t, t - 1 and t - 2 are past the stage: next[t] < min(fills[t], fills[t - 1] + 8, fills[t - 2] + 16).
    # r21 the oldest tile with convolutions left, r20 its next word, r16 the fills word of tile r21 - 2, r17 the job.
    $matrixProgram={
        $phases=if($tailJoin){8}else{6}; $thread=4; $st=0; $batchShift=0; $from=$s.Count; $spinExit=$(if($SpinLimitMs){& $label}else{$null})
        $loop=& $label; $run=& $label; $wasIdle=& $label; $leave=& $label; $advance=& $label; $nextAt=64
        $go={param([string]$target) $s.Add(@{Op='eq';d=3;s=0;t=0}); $s.Add(@{Op='jump-p';u=3;Label=$target})}
        $s.Add(@{Op='allocframe';Bytes=128}); foreach($r in 16,18,20,22,24,26){ $s.Add(@{Op='store-d';s=29;t=$r;Offset=(($r-16)*4)}) }
        $s.Add(@{Op='addi';d=18;s=0;i=0}); $s.Add(@{Op='addi';d=25;s=1;i=0}); & $ptr 26 25 $listOffset; $s.Add(@{Op='load';d=21;s=26;Offset=72}); $s.Add(@{Op='load';d=27;s=26;Offset=68}); $s.Add(@{Op='imm';d=23;i=0})
        if($PmuEvents){ $s.Add(@{Op='hwticks';d=6}); $s.Add(@{Op='addi';d=22;s=6;i=0}) }  # the region's start
        $s.Add(@{Op='imm';d=15;i=7})
        for($k=0;$k -lt 8;$k++){ $s.Add(@{Op='addi';d=1;s=21;i=$k}); $s.Add(@{Op='and';d=2;s=1;t=15}); $s.Add(@{Op='asl-i';d=2;s=2;i=2}); $s.Add(@{Op='add';d=2;s=2;t=29}); $s.Add(@{Op='asl-i';d=1;s=1;i=3}); $s.Add(@{Op='store';s=2;t=1;Offset=$nextAt}); $s.Add(@{Op='store';s=2;t=1;Offset=($nextAt+32)}) }
        # The pointers of the oldest tile r21; the last tile's convolutions end the region.
        $window={ $s.Add(@{Op='imm';d=15;i=7}); $s.Add(@{Op='addi';d=2;s=21;i=-2}); $s.Add(@{Op='and';d=1;s=21;t=15}); $s.Add(@{Op='and';d=2;s=2;t=15}); $s.Add(@{Op='asl-i';d=1;s=1;i=2}); $s.Add(@{Op='asl-i';d=2;s=2;i=2})
            $s.Add(@{Op='add';d=20;s=1;t=29}); $s.Add(@{Op='add';d=16;s=2;t=26}); $s.Add(@{Op='addi';d=20;s=20;i=$nextAt}); $s.Add(@{Op='addi';d=16;s=16;i=192}) }
        & $matrixLock; & $window
        # Six tiles, oldest first. Fills in r0 .. r7, next words in r8 .. r13; tile k + 1's work shares packets with tile k's branch.
        $s.Add(@{Op='label';Name=$loop}); $hits=@(for($k=0;$k -lt 6;$k++){ & $label }); $scratch=14,15,28
        $loads={param([int]$k) if($k -lt 6){ $s.Add(@{Op='load';d=(8+$k);s=20;Offset=(4*$k)}); $s.Add(@{Op='load';d=($k+2);s=16;Offset=(4*$k+8)}) } }
        $least={param([int]$k) if($k -lt 6){ $x=$scratch[$k % 3]; $s.Add(@{Op='addi';d=$x;s=($k+1);i=8}); $s.Add(@{Op='addi';d=$k;s=$k;i=16}); $s.Add(@{Op='min';d=$x;s=($k+2);t=$x}); $s.Add(@{Op='min';d=$x;s=$x;t=$k}) } }
        $test={param([int]$k) if($k -lt 6){ $s.Add(@{Op='gt';d=($k % 2);s=$scratch[$k % 3];t=(8+$k)}) } }
        $s.Add(@{Op='load';d=0;s=16;Offset=0}); $s.Add(@{Op='load';d=1;s=16;Offset=4}); & $loads 0; & $least 0; & $loads 1; & $test 0; & $least 1; & $loads 2
        for($k=0;$k -lt 6;$k++){ $s.Add(@{Op='jump-p';u=($k % 2);Label=$hits[$k]}); & $test ($k+1); & $least ($k+2); & $loads ($k+3) }
        $s.Add(@{Op='imm';d=4;i=1}); $s.Add(@{Op='eq';d=0;s=23;t=4}); $s.Add(@{Op='jump-p';u=0;Label=$wasIdle}); $s.Add(@{Op='imm';d=23;i=1}); & $tickStart $thread; & $spinStart
        $s.Add(@{Op='label';Name=$wasIdle}); $s.Add(@{Op='pause';i=$poolPause}); & $spinCheck 3; & $go $loop
        for($k=5;$k -ge 0;$k--){ $s.Add(@{Op='label';Name=$hits[$k]}); $s.Add(@{Op='addi';d=17;s=(8+$k);i=0}); if($k){ & $go $run } }
        $s.Add(@{Op='label';Name=$run}); $busy=& $label; $s.Add(@{Op='imm';d=4;i=0}); $s.Add(@{Op='eq';d=0;s=23;t=4}); $s.Add(@{Op='jump-p';u=0;Label=$busy}); $s.Add(@{Op='imm';d=23;i=0}); & $tickAdd $thread 8
        $s.Add(@{Op='label';Name=$busy}); & $tickStart $thread
        $jobs=@(for($st=0;$st -lt $phases;$st++){ & $label })
        $s.Add(@{Op='imm';d=15;i=7}); $s.Add(@{Op='and';d=6;s=17;t=15}); $s.Add(@{Op='lsr-i';d=24;s=17;i=3}); $s.Add(@{Op='and';d=24;s=24;t=15}); $s.Add(@{Op='asl-i';d=24;s=24;i=$tileShift}); $s.Add(@{Op='add';d=24;s=24;t=18})
        if($shortened){ foreach($st in 0,1,4){ $s.Add(@{Op='imm';d=7;i=$st}); $s.Add(@{Op='eq';d=0;s=6;t=7}); $s.Add(@{Op='jump-p';u=0;Label=$jobs[$st]}) } }
        else {
        for($st=0;$st -lt 5;$st++){ $s.Add(@{Op='imm';d=(7+$st);i=$st}) }; foreach($st in 0,1,2){ $s.Add(@{Op='eq';d=$st;s=6;t=(7+$st)}) }
        foreach($st in 0,1,2){ $s.Add(@{Op='jump-p';u=$st;Label=$jobs[$st]}); if($st -lt 2){ $s.Add(@{Op='eq';d=$st;s=6;t=(10+$st)}) } }
        foreach($st in 3,4){ $s.Add(@{Op='jump-p';u=($st-3);Label=$jobs[$st]}) }
        }
        if($tailJoin){ foreach($st in 5,6){ $s.Add(@{Op='imm';d=7;i=$st}); $s.Add(@{Op='eq';d=0;s=6;t=7}); $s.Add(@{Op='jump-p';u=0;Label=$jobs[$st]}) } }
        foreach($st in @(if($tailJoin){7,6})+@($stageList | Sort-Object -Descending)){
            $s.Add(@{Op='label';Name=$jobs[$st]})
            if($st -ge 6){
                if($st -eq 6){ & $ptr 0 24 ($tileRegions.TailHigh+8192); & $ptr 1 24 ($tileRegions.TailLow+8192); & $ptr 2 18 $tileRegions.TailWeights; & $ptr 3 18 $tileRegions.TailTables }
                else { $s.Add(@{Op='sub';d=1;s=24;t=18}); $s.Add(@{Op='lsr-i';d=1;s=1;i=1}); $s.Add(@{Op='add';d=1;s=1;t=18}); & $ptr 0 1 ($tileRegions.TailSpectrum+4096); & $ptr 1 1 ($tileRegions.TailSpectrumLow+4096); & $ptr 2 18 ($tileRegions.TailWeights+114688); & $ptr 3 18 ($tileRegions.TailTables+4096) }
                $s.Add(@{Op='imm';d=4;i=1}); & $ptr 5 24 $tileRegions.Planes; & $call $(if($st -eq 6){'body_conv_post_j'}else{'body_conv_istft_j'})
            } else {
            $highBase=$fillAt["High.$st"]+$guardBytes
            for($branch=0;$branch -lt $branches;$branch++){ $at=6*$branch+$st
                & $ptr 0 24 ($highBase+$branch*$fillBytes); & $ptr 1 24 ($highBase+$branch*$fillBytes); $s.Add(@{Op='imm';d=4;i=1})
                & $ptr 2 18 $tileWeightAt[$at]; & $ptr 3 18 ($tileRegions.Records+$at*$recordBytes+$tablesAt); & $ptr 5 24 ($tileRegions.Planes+$branch*$planesStride)
                & $call "body_convB_b${branch}_s$st$sfx" } }
            $s.Add(@{Op='syncht'}); & $tickAdd $thread 4
            # Ready for a hand: 16 t + 2 st + 1 is twice the job plus one. Then this tile's next stage, or tile t + 8's first.
            $s.Add(@{Op='imm';d=15;i=28}); $s.Add(@{Op='lsr-i';d=2;s=17;i=1}); $s.Add(@{Op='and';d=2;s=2;t=15}); $s.Add(@{Op='asl-i';d=1;s=17;i=1}); $s.Add(@{Op='addi';d=1;s=1;i=1}); if($tailJoin){ $s.Add(@{Op='lsr-i';d=5;s=17;i=3}); $s.Add(@{Op='asl-i';d=5;s=5;i=4}); $s.Add(@{Op='add';d=1;s=1;t=5}) }; $s.Add(@{Op='add';d=3;s=2;t=29}); $s.Add(@{Op='add';d=2;s=2;t=26}); $s.Add(@{Op='addi';d=4;s=17;i=$(if($st -eq $phases-1){65-$phases}elseif($shortened -and $st -eq 1){3}else{1})})
            $s.Add(@{Op='store';s=2;t=1;Offset=128}); $s.Add(@{Op='store';s=3;t=4;Offset=$nextAt}); $s.Add(@{Op='store';s=3;t=4;Offset=($nextAt+32)}); & $go $(if($st -eq $phases-1){$advance}else{$loop})
        }
        # The oldest tile moves on past every tile with no convolutions left.
        $st=0; $s.Add(@{Op='label';Name=$advance}); $s.Add(@{Op='load';d=3;s=20;Offset=0}); $s.Add(@{Op='asl-i';d=4;s=21;i=3}); $s.Add(@{Op='addi';d=4;s=4;i=7}); $more=& $label
        $s.Add(@{Op='gt';d=0;s=3;t=4}); $s.Add(@{Op='jump-p';u=0;Label=$more}); & $go $loop
        $s.Add(@{Op='label';Name=$more}); $s.Add(@{Op='addi';d=21;s=21;i=1}); & $window; $s.Add(@{Op='eq';d=0;s=21;t=27}); $s.Add(@{Op='jump-p';u=0;Label=$leave}); & $go $advance
        $s.Add(@{Op='label';Name=$leave})
        if($PmuEvents){ $s.Add(@{Op='hwticks';d=6}); & $ptr 8 25 ((& $tickRows)+32*$thread); $s.Add(@{Op='sub';d=6;s=6;t=22}); $s.Add(@{Op='load';d=9;s=8;Offset=12}); $s.Add(@{Op='add';d=9;s=9;t=6}); $s.Add(@{Op='store';s=8;t=9;Offset=12}) }
        if($spinExit){ $s.Add(@{Op='label';Name=$spinExit}) }
        & $matrixUnlock; $s.Add(@{Op='syncht'}); $s.Add(@{Op='load';d=1;s=26;Offset=0}); $s.Add(@{Op='store';s=26;t=1;Offset=320})
        foreach($r in 16,18,20,22,24,26){ $s.Add(@{Op='load-d';d=$r;s=29;Offset=(($r-16)*4)}) }; $s.Add(@{Op='dealloc-return'})
        & $packControl $from
    }
    # Runtime: the steps start at r3 and number r4 (the dispatch's register argument and segment count), all uniform,
    # an even count starting on the parity of j0.
    $lockstepProgram={param([int]$thread,[int]$j0,[int]$j1,[switch]$Runtime)
        if($SpinLimitMs){ $spinExit=& $label }
        $s.Add(@{Op='allocframe';Bytes=256})
        foreach($r in 16,18,20,22,24,26){ $s.Add(@{Op='store-d';s=29;t=$r;Offset=(($r-16)*4)}) }
        $s.Add(@{Op='addi';d=18;s=0;i=0}); $s.Add(@{Op='addi';d=25;s=1;i=0}); $s.Add(@{Op='addi';d=20;s=2;i=0})
        $s.Add(@{Op='addi';d=24;s=29;i=(64+63)}); & $imm 0 -64; $s.Add(@{Op='and';d=24;s=24;t=0})
        if($Runtime){
            $s.Add(@{Op='addi';d=17;s=3;i=0}); $s.Add(@{Op='add';d=16;s=3;t=4})
            if($pull){ $dmaRepeat=$dmaRepeat*[long]($j1-$j0); $runtimeStep=$true; & $pullRegion $thread; $runtimeStep=$false }
            else {
            $steps=& $label; $stepsDone=& $label
            $s.Add(@{Op='label';Name=$steps})
            $dmaRepeat=$dmaRepeat*[long][math]::Floor(($j1-$j0)/2)
            $runtimeStep=$true
            foreach($stepInPair in 0,1){ & $lockstepTile $null (($j0+$stepInPair) % 2) $thread; $s.Add(@{Op='addi';d=17;s=17;i=1}) }
            $runtimeStep=$false
            $s.Add(@{Op='eq';d=0;s=17;t=16}); $s.Add(@{Op='jump-p';u=0;Label=$stepsDone}); & $jump $steps
            $s.Add(@{Op='label';Name=$stepsDone})
            }
        }
        # The loop body is two steps (an even and an odd ring slot).
        else { $pullThread=$thread; & $stepRange $j0 $j1 { param($block,$parity) & $lockstepTile $block $parity $thread } 2 }
        if($SpinLimitMs){ $s.Add(@{Op='label';Name=$spinExit}) }
        foreach($r in 16,18,20,22,24,26){ $s.Add(@{Op='load-d';d=$r;s=29;Offset=(($r-16)*4)}) }
        $s.Add(@{Op='dealloc-return'})
    }
    $backwardInit={
        . $stageSetup
        # Conv-input rings and guards start as the conv-input zero; residual and stage rings as x = 0.
        foreach($plane in $(if($noLowRings){,'High'}else{'High','Low'})){ for($st=0;$st -lt 6;$st++){ & $fill $fillAt["$plane.$st"] ($branches*($ringTiles+2)) $(if($plane -eq 'High'){0x80008000L}else{0L}) } }
        & $fill $tileRegions.Input $ringTiles 0x80008000L; & $fill $tileRegions.Levels (3*$branches*$ringTiles) 0x80008000L; & $fill $tileRegions.Stage (3*$branches*$ringTiles) 0x80008000L
        & $mark 'Boundary' "Res${Channels}_0"
    }
    # Steps j0 .. j1 - 1: thread programs as bodies named by runName (no PMU marks inside: four threads would share the
    # records), then one dispatch. The progress words start at zero with the first step and carry across runs.
    # Runtime (a uniform span run in the span loop): the first step goes to the threads in r19 (an immediate the span loop
    # makes span-relative) and the step count as the segment count.
    # With windowed tensors, which the steps address from the run's end, the steps count from the run's first even step
    # instead, so no tile number, progress word or state word grows with the stream. $runOrigin is that step (else 0).
    $runOrigin={param([int]$j0) $in=$workspace["$wsRole.Input"]; $final=$workspace["$wsRole.Final"]
        if($MatrixThread -and $in -and $final -and $in.Windowed -and $final.Windowed){ $j0-($j0 % 2) } else { 0 } }
    $progressSet={param([long]$v) & $ptr 2 18 $tileRegions.Progress; & $imm 1 $v; for($k=0;$k -lt $batch;$k++){ $s.Add(@{Op='store';s=2;t=1;Offset=(4*$k)}) } }
    $backwardRun={param([int]$j0,[int]$j1,[string]$runName,[switch]$Runtime)
        $runSteps=$s; $marksOff=$true
        for($thread=0;$thread -lt $batch;$thread++){ $s=[Collections.Generic.List[hashtable]]::new(); & $lockstepProgram $thread $j0 $j1 -Runtime:$Runtime; $lockstepBodies.Add(@("body_lockstep_t$thread$sfx$runName",$s.ToArray())) }
        $s=$runSteps; $marksOff=$false
        if($j0 -eq 0){ & $ptr 2 18 $tileRegions.Progress; $s.Add(@{Op='imm';d=1;i=0}); for($k=0;$k -lt $batch;$k++){ $s.Add(@{Op='store';s=2;t=1;Offset=(4*$k)}) } }
        $origin=if($Runtime){& $runOrigin $j0}else{0}; if($origin){ & $progressSet (6L*($j0-$origin)) }
        $s.Add(@{Op='syncht'}); if($MatrixThread){ & $tickStart 5 }; & $matrixUnlock
        if($Runtime){
            if(($j1-$j0) % 2 -or ($j1-$j0) -lt 2){throw 'A runtime lockstep run is an even number of steps.'}
            & $imm 19 ($j0-$origin)
            & $dispatch "body_lockstep_t0$sfx$runName" @(for($thread=0;$thread -lt $batch;$thread++){ @{Count=($j1-$j0);Body="body_lockstep_t$thread$sfx$runName";Arguments=@(@{Register=18},@{Register=25},@{Register=20},@{Register=19})} })
        }
        else { & $dispatch "body_lockstep_t0$sfx$runName" @(for($thread=0;$thread -lt $batch;$thread++){ @{Count=1;Body="body_lockstep_t$thread$sfx$runName";Arguments=@(@{Register=18},@{Register=25},@{Register=20})} }) }
        if($SpinLimitMs){
            $ok=& $label
            & $ptr 8 25 ($poolOffset+512); $s.Add(@{Op='load';d=9;s=8;Offset=0}); $s.Add(@{Op='imm';d=7;i=0})
            $s.Add(@{Op='eq';d=0;s=9;t=7}); $s.Add(@{Op='jump-p';u=0;Label=$ok}); & $spinLeave
            $s.Add(@{Op='label';Name=$ok})
        }
        if($origin){ & $progressSet (6L*$j1) }   # the last spans' steps count from the stream's start
        & $matrixLock; if($MatrixThread){ & $tickAdd 5 0 }; & $mark 'Lockstep'
    }
    # Chunked schedule. VTCM bytes srcOff -> destOff on the main thread, 1 KiB at a time.
    # Stage st's saved history of branch b in plane (0 high, 1 low), and its conv-input buffer's tile i (0 and 1 history,
    # 2 + w tile w of the block).
    $historyAt={param([int]$st,[int]$plane,[int]$branch) $tileRegions.History+$(if($tall){[long]$st}else{2L*$st+$plane})*$historyBytes+$branch*$guardBytes}
    $workAt={param([int]$plane,[int]$branch,[int]$i) $fillAt[@('High','Low')[$plane]]+$branch*$fillBytes+$i*[long]$tileBytes}
    # Step: block j (a constant, or $null for the runtime step in r17) through every stage, stage by stage.
    # -AsyncWeights: a run queues its first stage's weights; each stage waits for its own just before its convolutions,
    # and as each branch's convolution returns queues that branch's weights of the next stage (stage 5 the next step's
    # stage 0) into the slot it freed; a step's input and output transfers start with nothing in flight.
    # Workers copy disjoint, whole croutons. The existing dispatch join and publication fence precede HMX reads.
    $historyWrappers=@{}
    $historyBody={param($baseBody,$st,$worker,$saving)
        $name="hist_${baseBody}_${st}_${worker}_${saving}"
        if($historyWrappers.ContainsKey($name)){ return $name }
        $s=[Collections.Generic.List[hashtable]]::new()
        $s.Add(@{Op='allocframe';Bytes=8})
        $baseReg=if($saving){0}else{1}
        $known=if($saving){$tileRegions.Planes+$worker*$share*[long]$tileBytes}else{& $workAt 0 0 (2+$worker*$share)}
        $ranges=@(foreach($plane in $(if($OnePass){0}else{0,1})){for($branch=0;$branch -lt $branches;$branch++){
            $p=[int][Math]::Floor($st/2); $reach=if($st%2){($sectionKernels[$branch]-1)/2}else{& $pairReach $branch $p}
            $needed=[int][Math]::Ceiling(((& $tapDelay $branch $st)+$reach)/32.0); $skip=2-$needed
            $history=(& $historyAt $st $plane $branch)+$skip*$tileBytes
            $work=& $workAt $plane $branch ($skip+$batch*[int]$saving)
            @{Src=$(if($saving){$work}else{$history});Dst=$(if($saving){$history}else{$work});Size=($needed*$tileBytes)}
        }})
        $total=0L;foreach($r in $ranges){$total+=$r.Size}
        $lo=[long]([Math]::Floor($total*$worker*$share/$batch/2048)*2048)
        $hi=[long]([Math]::Floor($total*($worker+1)*$share/$batch/2048)*2048)
        $at=0L
        foreach($r in $ranges){
            $first=[Math]::Max($at,$lo);$last=[Math]::Min(($at+$r.Size),$hi)
            if($last -gt $first){
                & $imm 7 ($r.Src+$first-$at-$known+1024);$s.Add(@{Op='add';d=7;s=$baseReg;t=7})
                & $imm 8 ($r.Dst+$first-$at-$known+1024);$s.Add(@{Op='add';d=8;s=$baseReg;t=8})
                & $imm 9 (($last-$first)/2048)
                & $call 'history_copy_croutons'
            }
            $at+=$r.Size
        }
        & $call $baseBody
        $s.Add(@{Op='dealloc-return'})
        $historyWrappers[$name]=$s.ToArray()
        return $name
    }
    # Branch brigade (-Brigade), interior blocks only. Each branch is its own chain through the six stages; the branches
    # share only the read-only input at stage 0 and the closing mean. Phase i issues branch b's stage s convolution on the
    # controller while workers 2 and 3 save that branch's history of stage s and all three combine the previous phase's
    # branch b' (stage s') and fill its stage s' + 1. Worker 1 takes tiles 2 and 3, workers 2 and 3 tiles 0 and 1.
    if($slowBatch -eq 8){ $brigadeTiles=@($null,@(0,1,2),@(3,4,5),@(6,7)); $brigadeShares=@($null,$null,$null,0); $brigadeParts=1 }
    else { $brigadeTiles=@($null,@(2,3),@(0),@(1)); $brigadeShares=@($null,$null,0,1); $brigadeParts=2 }
    # Where branch b's stage s puts its HMX output. Tall blocks have two slots: phases take them in turn, one convolving
    # while the other is combined.
    $planesOf={param([int]$b,[int]$st)
        if(-not $tall){ return $b*$planesStride }
        $order=@(0..($branches-1) | Sort-Object { -$sectionKernels[$_] })
        (($branches*$st+[array]::IndexOf($order,$b)) % 2)*$planesStride }
    $brigadeRanges={param([int]$st,[int]$branch,[bool]$saving)
        foreach($plane in $(if($OnePass){0}else{0,1})){
            $p=[int][Math]::Floor($st/2); $reach=if($st%2){($sectionKernels[$branch]-1)/2}else{& $pairReach $branch $p}
            $needed=[int][Math]::Ceiling(((& $tapDelay $branch $st)+$reach)/32.0); $skip=2-$needed
            $history=(& $historyAt $st $plane $branch)+$skip*$tileBytes; $work=& $workAt $plane $branch ($skip+$batch*[int]$saving)
            @{Src=$(if($saving){$work}else{$history});Dst=$(if($saving){$history}else{$work});Size=($needed*$tileBytes)}
        }
    }
    # Copies of one branch's history, share $part of two, relative to r0 = VTCM Planes.
    $brigadeCopy={param([object[]]$ranges,[int]$part)
        $total=0L; foreach($r in $ranges){$total+=$r.Size}
        $lo=[long]([Math]::Floor($total*$part/$brigadeParts/2048)*2048); $hi=[long]([Math]::Floor($total*($part+1)/$brigadeParts/2048)*2048); $at=0L
        foreach($r in $ranges){
            $first=[Math]::Max($at,$lo); $last=[Math]::Min(($at+$r.Size),$hi)
            if($last -gt $first){
                & $imm 7 ($r.Src+$first-$at-$tileRegions.Planes+1024); $s.Add(@{Op='add';d=7;s=0;t=7})
                & $imm 8 ($r.Dst+$first-$at-$tileRegions.Planes+1024); $s.Add(@{Op='add';d=8;s=0;t=8})
                & $imm 9 (($last-$first)/2048); & $call 'history_copy_croutons'
            }
            $at+=$r.Size
        }
    }
    # Worker k's body for one phase. r0 VTCM Planes, r1 the combine target ring tile of its first tile (branch b' applied),
    # r2 the residual ring tile before it (branch b' applied).
    $brigadeBody={param([int]$k,$save,$cf)
        $name="brigade_${k}_$(if($save){"$($save[0])_$($save[1])"}else{'x'})_$(if($cf){"$($cf[0])_$($cf[1])"}else{'x'})$sfx"
        if($historyWrappers.ContainsKey($name)){ return $name }
        $s=[Collections.Generic.List[hashtable]]::new()
        $s.Add(@{Op='allocframe';Bytes=16}); foreach($r in 0,1,2){ $s.Add(@{Op='store';s=29;t=$r;Offset=(4*$r)}) }
        if($save -and $null -ne $brigadeShares[$k]){ & $brigadeCopy @(& $brigadeRanges $save[1] $save[0] $true) $brigadeShares[$k] }
        if($cf){
            $b=$cf[0]; $st=$cf[1]; $p=[int][math]::Floor($st/2); $half=$st % 2; $tiles=$brigadeTiles[$k]
            for($i=0;$i -lt $tiles.Count;$i++){
                $w=$tiles[$i]
                $s.Add(@{Op='load';d=0;s=29;Offset=0}); & $imm 15 ((& $planesOf $b $st)+$w*[long]$tileBytes); $s.Add(@{Op='add';d=0;s=0;t=15})
                $s.Add(@{Op='load';d=1;s=29;Offset=4}); & $imm 15 ($i*[long]$tileBytes); $s.Add(@{Op='add';d=1;s=1;t=15})
                $s.Add(@{Op='load';d=2;s=29;Offset=0}); & $imm 15 ($tileRegions.Records+($b*6+$st)*[long]$recordBytes+$ratiosAt-$tileRegions.Planes); $s.Add(@{Op='add';d=2;s=2;t=15})
                $s.Add(@{Op='load';d=5;s=29;Offset=8}); & $imm 15 ($i*[long]$tileBytes); $s.Add(@{Op='add';d=5;s=5;t=15})
                $s.Add(@{Op='imm';d=3;i=1}); $s.Add(@{Op='imm';d=4;i=0})
                & $call $(if($half -eq 0){"body_combine_conv$sfx"}else{"body_combine_residual_separate$sfx"})
            }
            if($st -lt 5){
                if($null -ne $brigadeShares[$k]){ $s.Add(@{Op='load';d=0;s=29;Offset=0}); & $brigadeCopy @(& $brigadeRanges ($st+1) $b $false) $brigadeShares[$k] }
                for($i=0;$i -lt $tiles.Count;$i++){
                    $w=$tiles[$i]
                    $s.Add(@{Op='load';d=0;s=29;Offset=4}); & $imm 15 ($i*[long]$tileBytes); $s.Add(@{Op='add';d=0;s=0;t=15})
                    $s.Add(@{Op='load';d=1;s=29;Offset=0}); & $imm 15 ((& $workAt 0 $b (2+$w))-$tileRegions.Planes); $s.Add(@{Op='add';d=1;s=1;t=15})
                    $s.Add(@{Op='load';d=2;s=29;Offset=0}); & $imm 15 ((& $workAt 1 $b (2+$w))-$tileRegions.Planes); $s.Add(@{Op='add';d=2;s=2;t=15})
                    $s.Add(@{Op='load';d=3;s=29;Offset=0}); & $imm 15 ($tileRegions.Kms+(6*$b+$st+1)*[long]$kmsBytes-$tileRegions.Planes); $s.Add(@{Op='add';d=3;s=3;t=15})
                    $s.Add(@{Op='imm';d=4;i=1}); $s.Add(@{Op='imm';d=5;i=0})
                    & $call "body_turns$sfx"
                }
            }
        }
        $s.Add(@{Op='dealloc-return'})
        $historyWrappers[$name]=$s.ToArray()
        return $name
    }
    # Wake workers 1..3 on their segments, without a share for the controller; & $join collects them.
    $brigadeWake={param([object[]]$segments)
        for($k=1;$k -lt $HvxThreads;$k++){
            & $ptr 6 25 ($poolOffset+64*$k); $seg=$segments[$k]
            foreach($i in 0,1,2){
                $a=$seg.Arguments[$i]
                if($a -is [hashtable]){ & $tileAt 0 $a.Base $a.RingTiles $a.Block $a.Delta } else { & $ptr 0 18 $a }
                $s.Add(@{Op='store';s=6;t=0;Offset=(4*$i)})
            }
            & $imm 0 1; $s.Add(@{Op='store';s=6;t=0;Offset=12})
            & $addr 0 $seg.Body; $s.Add(@{Op='store';s=6;t=0;Offset=44})
            & $imm 0 1; $s.Add(@{Op='store';s=6;t=0;Offset=48})
        }
        & $wake
    }
    $brigadeWaits=@('Moments','Decoder','Tail')
    $brigadeStep={
        if($HvxThreads -ne 4 -or $batch -ne $slowBatch -or $branches -ne 3 -or -not $AsyncWeights){ throw 'The brigade is written for four threads, three branches and queued weights.' }
        $order=@(0..($branches-1) | Sort-Object { -$sectionKernels[$_] })
        # Stage 0's fill of every branch, as today: four threads, the controller one of them, each restoring its history share.
        $src=& $fillSource 0; $segments=[Collections.Generic.List[object]]::new()
        for($w=0;$w -lt $batch;$w+=$share){ $segments.Add(@{Count=$share;Body="body_turnsB_$($src[1])$sfx";Arguments=@((& $tileArg $src[0] $null $w),(& $workAt 0 0 (2+$w)),(& $workAt 1 0 (2+$w)),$tileRegions.Kms)}) }
        for($worker=0;$worker -lt $segments.Count;$worker++){ $segments[$worker].Body=& $historyBody $segments[$worker].Body 0 $worker $false }
        & $dispatch $segments[0].Body $segments.ToArray(); & $mark 'AdaInSnake'; & $sync
        $phases=@(for($st=0;$st -lt 6;$st++){ foreach($b in $order){ ,@($b,$st) } })
        for($i=0;$i -le $phases.Count;$i++){
            $save=if($i -lt $phases.Count){$phases[$i]}else{$null}; $cf=if($i -gt 0){$phases[$i-1]}else{$null}
            $segments=@($null)
            for($k=1;$k -lt $HvxThreads;$k++){
                $first=if($cf){$brigadeTiles[$k][0]}else{0}; $target=$tileRegions.Planes; $residual=$tileRegions.Planes
                if($cf){
                    $b=$cf[0]; $st=$cf[1]; $p=[int][math]::Floor($st/2)
                    if($st % 2 -eq 0){ $target=& $tileArg ((& $stageAt $p)+$b*$ringBytes) $null $first }
                    else {
                        $target=& $tileArg ($tileRegions.Levels+([long]$branches*$p+$b)*$ringBytes) $null $first
                        $residual=if($p -eq 0){ & $tileArg $tileRegions.Input $null ($first-1) } else { & $tileArg ($tileRegions.Levels+([long]$branches*($p-1)+$b)*$ringBytes) $null ($first-1) }
                    }
                }
                $segments+=,@{Arguments=@($tileRegions.Planes,$target,$residual);Body=(& $brigadeBody $k $save $cf)}
            }
            & $brigadeWake $segments
            # A branch's next weights are queued one phase after its convolution, behind this phase's wait, so each transfer
            # has a whole convolution and join to land instead of only the join.
            if($save){ & $dmaWait }
            if($cf){ & $streamQueued (($cf[1]+1) % 6) $cf[0] }
            if($save){
                $b=$save[0]; $st=$save[1]; $at=6*$b+$st
                & $ptr 0 18 (& $workAt 0 $b 2); & $ptr 1 18 (& $workAt 1 $b 2)
                & $ptr 2 18 ($tileRegions.Weights+$streamAt[$b]); & $ptr 3 18 ($tileRegions.Records+$at*$recordBytes+$tablesAt); & $imm 4 $batch; & $ptr 5 18 ($tileRegions.Planes+(& $planesOf $b $st))
                & $call "body_convB_b${b}_s$st$sfx"
                & $mark 'HmxConv'
            }
            & $join; & $mark $(if($save){$brigadeWaits[[array]::IndexOf($order,$save[0])]}else{'Combine'}); & $sync
        }
    }
    $chunkedStep={param($block)
        $inputTiles=if($null -eq $block){$batch}else{[math]::Max(0,[math]::Min($batch,$tiles-$batch*$block))}
        & $dmaWait
        if($inputTiles -gt 0){
            if($null -ne $block){ & $dma 18 ($tileRegions.Input+$(if($tall){1}else{($batch*$block) % $ringTiles})*[long]$tileBytes) $r0Base ($r0Offset+$batch*$block*[long]$tileBytes) ($inputTiles*[long]$tileBytes) }
            else {
                $s.Add(@{Op='asl-i';d=1;s=17;i=$blockShift}); & $imm 15 $r0Offset; $s.Add(@{Op='add';d=1;s=1;t=15}); $s.Add(@{Op='add';d=1;s=1;t=$r0Base})
                & $tileAt 2 $tileRegions.Input $ringTiles $null 0
                & $dmaRegisters $blockBytes; & $mark 'Dma'
            }
        }
        if($Brigade -and $branches -eq 3 -and $null -eq $block -and -not $leveled){ & $brigadeStep }
        else {
        for($st=0;$st -lt 6;$st++){
            $p=[int][math]::Floor($st/2); $half=$st % 2; $src=& $fillSource $st
            if(-not $AsyncWeights){ for($branch=0;$branch -lt $branches;$branch++){ & $dma 18 ($tileRegions.Weights+$streamAt[$branch]) 21 $tileStages[6*$branch+$st].WeightOffset $tileStages[6*$branch+$st].WeightBytes } }

            $segments=[Collections.Generic.List[object]]::new()
            for($w=0;$w -lt $batch;$w+=$share){
                $segment=@{Count=$share;Body="body_turnsB_$($src[1])$sfx";Arguments=@((& $tileArg $src[0] $block $w),(& $workAt 0 0 (2+$w)),(& $workAt 1 0 (2+$w)),($tileRegions.Kms+$st*$kmsBytes))}
                if($ControllerContact){ $segment.Extra=@{Controller=$true;Block=$block;Delta=0;Within=($w-$p)} }
                if($leveled){ $segment.Body="body_turnsB_$($src[1])$leveled$sfx"; $segment.Arguments[2]=@{Workspace=$levelTableAt}; $segment.Extra=@{LevelWithin=($w-$p);Block=$block} }
                $segments.Add($segment)
            }
            for($worker=0;$worker -lt $segments.Count;$worker++){ $segments[$worker].Body=& $historyBody $segments[$worker].Body $st $worker $false }
            & $dispatch $segments[0].Body $segments.ToArray(); & $mark 'AdaInSnake'
            if($null -ne $block){
                for($w=0;$w -lt $batch;$w++){ for($branch=0;$branch -lt $branches;$branch++){
                    $fx=& $edgeFix ($batch*$block+$w) (& $stageRows $branch $st); if($null -eq $fx){ continue }
                    $hiAt=& $workAt 0 $branch (2+$w); $loAt=& $workAt 1 $branch (2+$w)
                    if($fx -is [string]){ & $fill $hiAt 1 0x80008000L; if(-not $tall){ & $fill $loAt 1 0 } } else { & $padRows $hiAt 0x8000 $fx[0] $fx[1]; if(-not $tall){ & $padRows $loAt 0 $fx[0] $fx[1] } }
                } }
            }
            & $sync
            & $dmaWait
            for($branch=0;$branch -lt $branches;$branch++){
                $at=6*$branch+$st
                & $ptr 0 18 (& $workAt 0 $branch 2); & $ptr 1 18 (& $workAt 1 $branch 2)
                & $ptr 2 18 ($tileRegions.Weights+$streamAt[$branch]); & $ptr 3 18 ($tileRegions.Records+$at*$recordBytes+$tablesAt); & $imm 4 $batch; & $ptr 5 18 ($tileRegions.Planes+$(if($tall){0}else{$branch*$planesStride}))
                & $call "body_convB_b${branch}_s$st$sfx"
                # Its slot is free once its convolution returns: queue the next stage's weights of this branch.
                if($AsyncWeights){ & $streamQueued (($st+1) % 6) $branch }
                # Tall unrolled blocks combine each branch before the next convolves; the last one also saves the history.
                if($tall){
                    & $mark 'HmxConv'; & $sync
                    $segments=[Collections.Generic.List[object]]::new(); $ratios=$tileRegions.Records+$at*$recordBytes+$ratiosAt
                    for($w=0;$w -lt $batch;$w+=$share){
                        $planes=$tileRegions.Planes+$w*[long]$tileBytes
                        if($half -eq 0){ $segments.Add(@{Count=$share;Body="body_combine_conv$sfx";Arguments=@($planes,(& $tileArg ((& $stageAt $p)+$branch*$ringBytes) $block $w),$ratios)}) }
                        else {
                            $residual=if($p -eq 0){$tileRegions.Input}else{$tileRegions.Levels+([long]$branches*($p-1)+$branch)*$ringBytes}
                            $segments.Add(@{Count=$share;Body="body_combine_residual_separate$sfx";Arguments=@($planes,(& $tileArg ($tileRegions.Levels+([long]$branches*$p+$branch)*$ringBytes) $block $w),$ratios);Extra=(& $tileArg $residual $block ($w-1))})
                        }
                    }
                    if($branch -eq $branches-1){ for($worker=0;$worker -lt $segments.Count;$worker++){ $segments[$worker].Body=& $historyBody $segments[$worker].Body $st $worker $true } }
                    & $dispatch $segments[0].Body $segments.ToArray(); & $mark 'Combine'; & $sync
                }
            }
            if(-not $tall){
            & $mark 'HmxConv'; & $sync

            $rAt=$tileRegions.Records+$st*$recordBytes; $segments=[Collections.Generic.List[object]]::new()
            for($w=0;$w -lt $batch;$w+=$share){
                $planes=$tileRegions.Planes+$w*[long]$tileBytes
                if($half -eq 0){ $segments.Add(@{Count=$share;Body="body_combine_convB$sfx";Arguments=@($planes,(& $tileArg (& $stageAt $p) $block $w),($rAt+$ratiosAt))}) }
                else {
                    $residual=if($p -eq 0){@($tileRegions.Input,'shared')}else{@(($tileRegions.Levels+[long]$branches*($p-1)*$ringBytes),'branch')}
                    $segments.Add(@{Count=$share;Body="body_combine_residualB_$($residual[1])$sfx";Arguments=@($planes,(& $tileArg ($tileRegions.Levels+[long]$branches*$p*$ringBytes) $block $w),($rAt+$ratiosAt));Extra=(& $tileArg $residual[0] $block ($w-1))})
                }
            }
            for($worker=0;$worker -lt $segments.Count;$worker++){ $segments[$worker].Body=& $historyBody $segments[$worker].Body $st $worker $true }
            & $dispatch $segments[0].Body $segments.ToArray(); & $mark 'Combine'
            }
            if($half -eq 1 -and $null -ne $block){
                for($w=0;$w -lt $batch;$w++){
                    $lo=32*($batch*$block+$w-$p-1); if($lo -ge $Frames -or $lo+31 -lt $Frames){ continue }
                    for($branch=0;$branch -lt $branches;$branch++){ & $padRows ($tileRegions.Levels+([long]$branches*$p+$branch)*$ringBytes+$(if($tall){1+$w}else{($batch*$block+$w) % $ringTiles})*[long]$tileBytes) 0x8000 ($Frames-$lo) 32 }
                }
            }
        }
        }
        # The output: the three branches' mean, or one branch's last level (a block's ring tiles are contiguous).
        & $dmaWait
        if($branches -eq 3){
            $segments=@(for($w=0;$w -lt $batch;$w+=$share){ @{Count=$share;Body="body_mean$sfx";Arguments=@((& $tileArg ($tileRegions.Levels+6L*$ringBytes) $block $w),(& $tileArg ($tileRegions.Levels+7L*$ringBytes) $block $w),(& $tileArg ($tileRegions.Levels+8L*$ringBytes) $block $w),($tileRegions.Mean+$w*[long]$tileBytes))} })
            & $dispatch "body_mean$sfx" $segments; & $mark 'Mean'; & $sync
        }
        # Tall blocks: the last tile of the input and of the levels a residual reads back moves to slot 0.
        if($tall){
            foreach($carried in @($tileRegions.Input)+@(for($b=0;$b -lt 2*$branches;$b++){ $tileRegions.Levels+$b*$ringBytes })){
                & $ptr 7 18 ($carried+$batch*[long]$tileBytes+1024); & $ptr 8 18 ($carried+1024); & $imm 9 ($tileBytes/2048); & $call 'history_copy_croutons'
            }
            & $sync
        }
        $outRing=$tileRegions.Levels+2L*$ringBytes
        if($null -ne $block){
            $first=[math]::Max(0,3-$batch*$block); $last=[math]::Min($batch-1,$tiles+2-$batch*$block)
            $outAt=if($branches -eq 3){$tileRegions.Mean+$first*[long]$tileBytes}else{$outRing+((($batch*$block) % $ringTiles)+$first)*[long]$tileBytes}
            if($first -le $last){ & $dma 25 ($finalOffset+($batch*$block+$first-3)*[long]$tileBytes) 18 $outAt (($last-$first+1)*[long]$tileBytes) }
        } else {
            if($branches -eq 3){ & $ptr 1 18 $tileRegions.Mean } else { & $tileAt 1 $outRing $ringTiles $null 0 }
            $s.Add(@{Op='asl-i';d=2;s=17;i=$blockShift}); & $imm 15 ($finalOffset-3L*$tileBytes); $s.Add(@{Op='add';d=2;s=2;t=15}); $s.Add(@{Op='add';d=2;s=2;t=25})
            & $dmaRegisters $blockBytes; & $mark 'Dma'
        }
    }
    $chunkedInit={
        . $stageSetup
        # Conv-input buffers and saved history start as the conv-input zero; residual and stage rings as x = 0.
        & $fill $fillAt.High ($branches*($batch+2)) 0x80008000L; if(-not $tall){ & $fill $fillAt.Low ($branches*($batch+2)) 0L }
        for($st=0;$st -lt 6;$st++){ & $fill (& $historyAt $st 0 0) (2*$branches) 0x80008000L; if(-not $tall){ & $fill (& $historyAt $st 1 0) (2*$branches) 0L } }
        & $fill $tileRegions.Input $ringTiles 0x80008000L; & $fill $tileRegions.Levels (3*$branches*$ringTiles) 0x80008000L; & $fill $tileRegions.Stage ($(if($tall){1}else{3})*$branches*$ringTiles) 0x80008000L
        & $mark 'Boundary' "Res${Channels}_0"
    }
    # Stage st's weights of one branch, queued into the branch's slot of the stage buffer.
    $streamQueued={param([int]$st,[int]$branch) $g=$tileStages[6*$branch+$st]; & $dmaQueued 18 ($tileRegions.Weights+$streamAt[$branch]) 21 $g.WeightOffset $g.WeightBytes }
    # The brigade over a run of uniform tall blocks. The matrix work and the hands each run their own list and wait only for
    # what they read. The main thread runs convolution i of block n (18 a block, branch by branch, stage by stage); hands 1
    # to 3 run phase i + 1: combine it, fill that branch's next stage (after stage 5 the next block's stage 0), save the
    # history of convolution i + 1; the last phase of a block also takes the mean. Convolution i needs phase i - 2 (its fill,
    # and its output slot of three combined). Counters across the run, in cached DDR: +0 convolutions done, +64 k phases
    # done by hand k, +256 the block's base, 18 per block. Every address of a tall block is a constant.
    $brigadeWords=$listOffset+1024; $brigadeStop=0x40000000L
    $waitPast={param([int]$baseReg,[int]$offset,[int]$valueReg)   # until the word is greater than the register
        $again=& $label; $ready=& $label
        $s.Add(@{Op='load';d=3;s=$baseReg;Offset=$offset}); $s.Add(@{Op='gt';d=0;s=3;t=$valueReg}); $s.Add(@{Op='jump-p';u=0;Label=$ready}); & $spinStart
        $s.Add(@{Op='label';Name=$again}); $s.Add(@{Op='pause';i=$poolPause}); & $spinCheck 3
        $s.Add(@{Op='load';d=3;s=$baseReg;Offset=$offset}); $s.Add(@{Op='gt';d=0;s=3;t=$valueReg}); $s.Add(@{Op='jump-p';u=0;Label=$ready}); & $jump $again
        $s.Add(@{Op='label';Name=$ready}) }
    $brigadeConvs={ $order=@(0..($branches-1) | Sort-Object { -$sectionKernels[$_] }); for($st=0;$st -lt 6;$st++){ foreach($b in $order){ ,@($b,$st) } } }
    # Hand k's program: r0 VTCM, r1 workspace. r26 the counters, r16 the block's base.
    $brigadeHand={param([int]$k)
        $name="brigade_hand_$k$sfx"; if($historyWrappers.ContainsKey($name)){ return $name }
        $s=[Collections.Generic.List[hashtable]]::new(); $thread=$k; $st=0; $spinExit=$(if($SpinLimitMs){& $label}else{$null})
        $convs=@(& $brigadeConvs); $hand=$brigadeTiles[$k]; $n=$hand.Count; $slot={param([long]$ring,[int]$tile) $ring+($tile+1)*[long]$tileBytes}
        $copy={param([object[]]$ranges) foreach($range in $ranges){ & $ptr 7 18 ($range.Src+1024); & $ptr 8 18 ($range.Dst+1024); & $imm 9 ($range.Size/2048); & $call 'history_copy_croutons' } }
        $s.Add(@{Op='allocframe';Bytes=48}); foreach($r in 16,18,24,26){ $s.Add(@{Op='store-d';s=29;t=$r;Offset=$(if($r -eq 16){0}else{8*[array]::IndexOf(@(16,18,24,26),$r)})}) }
        $s.Add(@{Op='addi';d=18;s=0;i=0}); $s.Add(@{Op='addi';d=25;s=1;i=0}); & $ptr 26 25 $brigadeWords; $s.Add(@{Op='imm';d=16;i=0})
        if($leveled){ $s.Add(@{Op='load';d=17;s=26;Offset=320}); $s.Add(@{Op='asl-i';d=17;s=17;i=$batchShift}) }   # the block's first tile
        $loop=& $label; $leave=& $label; $s.Add(@{Op='label';Name=$loop})
        for($i=1;$i -le 18;$i++){
            $s.Add(@{Op='addi';d=1;s=16;i=($i-1)}); & $waitPast 26 0 1
            if($i -eq 1){ $go=& $label; & $imm 4 $brigadeStop; $s.Add(@{Op='gt';d=0;s=4;t=3}); $s.Add(@{Op='jump-p';u=0;Label=$go}); & $jump $leave; $s.Add(@{Op='label';Name=$go}) }
            # The last hand holds the block's last two tiles: it alone saves and restores the history.
            if($k -eq 3){ foreach($c in $(if($i -eq 1){0,1}elseif($i -lt 18){,$i})){ & $copy @(& $brigadeRanges $convs[$c][1] $convs[$c][0] $true) } }
            $b,$st=$convs[$i-1]; $p=[int][math]::Floor($st/2); $half=$st%2
            $target=if($half){$tileRegions.Levels+([long]$branches*$p+$b)*$ringBytes}else{(& $stageAt $p)+$b*$ringBytes}
            foreach($w in $hand){
                & $ptr 0 18 ($tileRegions.Planes+(($i-1)%3)*$planesStride+$w*[long]$tileBytes); & $ptr 1 18 (& $slot $target $w); & $ptr 2 18 ($tileRegions.Records+(6*$b+$st)*[long]$recordBytes+$ratiosAt)
                if($half){ & $ptr 5 18 (& $slot $(if($p){$tileRegions.Levels+([long]$branches*($p-1)+$b)*$ringBytes}else{$tileRegions.Input}) ($w-1)) }
                $s.Add(@{Op='imm';d=3;i=1}); $s.Add(@{Op='imm';d=4;i=0}); & $call $(if($half){"body_combine_residual_separate$sfx"}else{"body_combine_conv$sfx"})
            }
            # The first hand alone reads a residual's carried tile (slot 0): once it has, this block's last tile takes its place.
            if($k -eq 1 -and $half -and ($p -or $i -eq 6)){
                $carried=if($p){$tileRegions.Levels+([long]$branches*($p-1)+$b)*$ringBytes}else{$tileRegions.Input}
                & $copy @(@{Src=$carried+$batch*[long]$tileBytes;Dst=$carried;Size=$tileBytes})
            }
            $next=($st+1)%6; $source=if($st -eq 5){$tileRegions.Input}else{$target}
            if($k -eq 3){ & $copy @(& $brigadeRanges $next $b $false) }
            foreach($w in $hand){
                & $ptr 0 18 (& $slot $source $w); & $ptr 1 18 (& $workAt 0 $b (2+$w)); & $ptr 2 18 (& $workAt 1 $b (2+$w)); & $ptr 3 18 ($tileRegions.Kms+(6*$b+$next)*[long]$kmsBytes)
                $s.Add(@{Op='imm';d=4;i=1}); $s.Add(@{Op='imm';d=5;i=0})
                if($leveled){ & $ptr 2 25 $levelTableAt; $s.Add(@{Op='addi';d=5;s=17;i=($w-[int][math]::Floor($next/2)+$(if($st -eq 5){$batch}else{0}))}) }
                & $call "body_turns$leveled$sfx"
            }
            if($i -eq 18){
                for($level=0;$level -lt 3;$level++){ & $ptr $level 18 (& $slot ($tileRegions.Levels+(6L+$level)*$ringBytes) $hand[0]) }
                & $ptr 3 18 ($tileRegions.Mean+$hand[0]*[long]$tileBytes); & $imm 4 $n; & $call "body_mean$sfx"
            }
            $s.Add(@{Op='syncht'}); $s.Add(@{Op='addi';d=1;s=16;i=$i}); $s.Add(@{Op='store';s=26;t=1;Offset=(64*$k)})
        }
        $s.Add(@{Op='addi';d=16;s=16;i=18}); if($leveled){ $s.Add(@{Op='addi';d=17;s=17;i=$batch}) }; & $jump $loop
        $s.Add(@{Op='label';Name=$leave}); if($spinExit){ $s.Add(@{Op='label';Name=$spinExit}) }
        foreach($r in 16,18,24,26){ $s.Add(@{Op='load-d';d=$r;s=29;Offset=(8*[array]::IndexOf(@(16,18,24,26),$r))}) }; $s.Add(@{Op='dealloc-return'})
        $historyWrappers[$name]=$s.ToArray(); return $name
    }
    # Blocks j .. end - 1 (or, with -ValidPcmSpans, to the block the loop would have left at; r17 then holds the next one).
    $brigadeRegion={param([int]$j,[int]$end)
        $convs=@(& $brigadeConvs); $names=@($null)+@(for($k=1;$k -lt $HvxThreads;$k++){ & $brigadeHand $k })
        $blockIn={param([int]$ahead) $s.Add(@{Op='addi';d=1;s=17;i=$ahead}); if($ahead){ & $imm 15 ($end-1); $s.Add(@{Op='min';d=1;s=1;t=15}) }
            $s.Add(@{Op='asl-i';d=1;s=1;i=$blockShift}); & $imm 15 $r0Offset; $s.Add(@{Op='add';d=1;s=1;t=15}); $s.Add(@{Op='add';d=1;s=1;t=$r0Base}); & $ptr 2 18 ($tileRegions.Input+$tileBytes) }
        $blockOut={ $s.Add(@{Op='addi';d=2;s=17;i=-1}); & $imm 15 $j; $s.Add(@{Op='max';d=2;s=2;t=15}); $s.Add(@{Op='asl-i';d=2;s=2;i=$blockShift}); & $imm 15 ($finalOffset-3L*$tileBytes); $s.Add(@{Op='add';d=2;s=2;t=15}); $s.Add(@{Op='add';d=2;s=2;t=25}); & $ptr 1 18 $tileRegions.Mean }
        $queue={ if($dmaQueue.InFlight -ge 4){throw 'At most four queued DMA transfers.'}; & $ledgerAdd 'Tensor' $blockBytes; & $imm 3 $blockBytes; & $ptr 0 25 ($queueOffset+64L*$dmaQueue.InFlight)
            foreach($step in @(New-PowerMLDmaCopySteps -NoReturn -NoWait -Linked:($dmaQueue.InFlight -gt 0))){ $s.Add($step) }; $dmaQueue.InFlight++ }
        & $imm 17 $j; & $dmaWait
        & $blockIn 0; & $dmaRegisters $blockBytes; & $mark 'Dma'
        $src=& $fillSource 0; $segments=[Collections.Generic.List[object]]::new()
        for($w=0;$w -lt $batch;$w+=$share){ $segments.Add(@{Count=$share;Body="body_turnsB_$($src[1])$sfx";Arguments=@((& $tileArg $src[0] $null $w),(& $workAt 0 0 (2+$w)),(& $workAt 1 0 (2+$w)),$tileRegions.Kms)}) }
        if($leveled){ for($q=0;$q -lt $segments.Count;$q++){ $segments[$q].Body="body_turnsB_$($src[1])$leveled$sfx"; $segments[$q].Arguments[2]=@{Workspace=$levelTableAt}; $segments[$q].Extra=@{LevelWithin=($q*$share);Block=$null} } }
        for($worker=0;$worker -lt $segments.Count;$worker++){ $segments[$worker].Body=& $historyBody $segments[$worker].Body 0 $worker $false }
        & $dispatch $segments[0].Body $segments.ToArray(); & $mark 'AdaInSnake'
        & $ptr 2 25 $brigadeWords; $s.Add(@{Op='imm';d=0;i=0}); foreach($at in 0,64,128,192,256){ $s.Add(@{Op='store';s=2;t=0;Offset=$at}) }
        if($leveled){ $s.Add(@{Op='store';s=2;t=17;Offset=320}) }
        for($k=1;$k -lt $HvxThreads;$k++){
            & $ptr 6 25 ($poolOffset+64*$k); $s.Add(@{Op='store';s=6;t=18;Offset=0}); $s.Add(@{Op='store';s=6;t=25;Offset=4}); & $imm 0 1; $s.Add(@{Op='store';s=6;t=0;Offset=8}); $s.Add(@{Op='store';s=6;t=0;Offset=48})
            & $addr 0 $names[$k]; $s.Add(@{Op='store';s=6;t=0;Offset=44})
        }
        & $wake
        $steps=& $label; $left=& $label; $s.Add(@{Op='label';Name=$steps}); $outerRepeat=$dmaRepeat; $dmaRepeat=$outerRepeat*[long]($end-$j)
        $gate={param([int]$add) & $ptr 2 25 $brigadeWords; $s.Add(@{Op='load';d=1;s=2;Offset=256}); $s.Add(@{Op='addi';d=1;s=1;i=($add-1)}); foreach($k in 3,2,1){ & $waitPast 2 (64*$k) 1 } }
        for($i=0;$i -lt 18;$i++){
            & $mark 'Unmarked' -site 52; & $gate ($i-2); & $mark 'Decoder'
            $dmaQueue.InFlight=[math]::Max(1,$dmaQueue.InFlight); & $dmaWait
            $ahead=$convs[($i+2)%18]; & $streamQueued $ahead[1] $ahead[0]      # into the slot of the convolution that just ended
            if($i -eq 2){ & $blockOut; & $queue }                                # the block before's mean (the first block's own slot at first: written again)
            if($i -eq 8){ & $blockIn 1; & $queue }                              # the next block, once no residual reads this one
            & $mark 'Dma'
            $b,$st=$convs[$i]; $at=6*$b+$st
            & $ptr 0 18 (& $workAt 0 $b 2); & $ptr 1 18 (& $workAt 1 $b 2); & $ptr 2 18 ($tileRegions.Weights+$streamAt[$b]); & $ptr 3 18 ($tileRegions.Records+$at*$recordBytes+$tablesAt); & $imm 4 $batch; & $ptr 5 18 ($tileRegions.Planes+($i%3)*$planesStride)
            & $call "body_convB_b${b}_s$st$sfx"; & $mark 'HmxConv'
            $s.Add(@{Op='syncht'}); & $ptr 2 25 $brigadeWords; $s.Add(@{Op='load';d=1;s=2;Offset=256}); $s.Add(@{Op='addi';d=1;s=1;i=($i+1)}); $s.Add(@{Op='store';s=2;t=1;Offset=0})
        }
        & $ptr 2 25 $brigadeWords; $s.Add(@{Op='load';d=1;s=2;Offset=256}); $s.Add(@{Op='addi';d=1;s=1;i=18}); $s.Add(@{Op='store';s=2;t=1;Offset=256}); $s.Add(@{Op='addi';d=17;s=17;i=1})
        $dmaRepeat=$outerRepeat
        if($ValidPcmSpans){ & $checkExtent $left (-$halo*$samplesPerTile) ($batch*$samplesPerTile) }
        & $imm 15 $end; $s.Add(@{Op='eq';d=0;s=17;t=15}); $s.Add(@{Op='jump-p';u=0;Label=$left}); & $jump $steps
        $s.Add(@{Op='label';Name=$left}); & $gate 0; & $ptr 2 25 $brigadeWords; & $imm 0 $brigadeStop; $s.Add(@{Op='store';s=2;t=0;Offset=0}); & $join; & $mark 'Decoder'
        if($SpinLimitMs){
            $ok=& $label
            & $ptr 8 25 ($poolOffset+512); $s.Add(@{Op='load';d=9;s=8;Offset=0}); $s.Add(@{Op='imm';d=7;i=0})
            $s.Add(@{Op='eq';d=0;s=9;t=7}); $s.Add(@{Op='jump-p';u=0;Label=$ok}); & $spinLeave
            $s.Add(@{Op='label';Name=$ok})
        }
        $dmaQueue.InFlight=1; & $dmaWait; & $streamQueued $convs[2][1] $convs[2][0]; & $blockOut; & $queue; & $dmaWait
    }
    $chunkedRun={param([int]$j0,[int]$j1)
        if($AsyncWeights){ for($branch=0;$branch -lt $branches;$branch++){ & $streamQueued 0 $branch } }
        & $stepRange $j0 $j1 { param($block,$parity) & $chunkedStep $block } 1
        if($dmaQueue.InFlight){throw 'A chunked run ends with queued transfers in flight.'} }
    # The bound section's schedule: its initial state, and its steps j0 .. j1 - 1.
    $sectionInit={ if($sectionSchedule -eq 'Backward'){ . $backwardInit } else { . $chunkedInit } }
    $sectionRun={param([int]$j0,[int]$j1,[string]$runName) if($sectionSchedule -eq 'Backward'){ . $backwardRun $j0 $j1 $runName } else { . $chunkedRun $j0 $j1 } }
    # The tail on the section's final tensor (DDR workspace): PCM into the output buffer.
    $tailSteps={
        & $mark 'Boundary' 'Tail'
        & $mark 'Unmarked' -site 51; & $sync
        Add-KokoroGeneratorTail16JobSteps -EmitParallel $parallelEmitter -Steps $s -Calls $calls -Frames $Frames -InputBase 25 -InputOffset $finalOffset -WeightsBase 21 -WeightsOffset $tailWeightOffset -TablesBase 22 -TablesOffset $tailParameterOffset -PcmBase 23 -PcmOffset $pcmOffset
        & $mark 'Tail' 'Exit'
    }
    $lockstepBodies=[Collections.Generic.List[object]]::new(); $pullThread=-1
    # Span fronts (the layer fronts' arithmetic over a tile range, $spanFront regions). Each reads its input tiles with
    # one tile of halo from the full-length tensor (zero planes past either end), adds the section's supplied source
    # stream and writes the section input to the workspace (r25 + r0Slot) at its tiles.
    # 256-channel front over decoder tiles d0 .. d1 - 1: LeakyReLU(0.1) of x, the ten ups[0] phases, interleave.
    $spanFront0={param([int]$d0,[int]$d1)
        if($ValidPcmSpans){ $frontEnd=& $label; if($d0){ & $checkExtent $frontEnd (960*(10*$d0-8)) } }
        $F=$spanFront; $n=$d1-$d0; $first=[math]::Max(0,$d0-1); $last=[math]::Min($decTiles,$d1+1)
        $t0=10*$d0; $t1=[math]::Min($tiles,10*$d1)
        & $wsCheck 'x' $span.Index 'Read' $first $last; if($Source){ & $wsCheck $(if($SkipPairs){'Source256.Input'}else{'Source256.Final'}) $span.Index 'Read' $t0 $t1 }; & $wsCheck 'Main256.Input' $span.Index 'Write' $t0 $t1
        $pairs=if($d1 -eq $decTiles){[int][math]::Ceiling(($decFrames-32*$d0+1)/2)}else{16*$n}
        & $dma 18 $F.Tables 22 $frontParameterOffset 163840
        if($InputRing){ $ringAtStep=$s.Count; & $dma 18 ($F.Input+($first-$d0+1)*32768L) $ringReg (& $ringSlot $span.Index 0) (($last-$first)*32768L); & $ringTag $ringAtStep 0 }
        else { & $dma 18 ($F.Input+($first-$d0+1)*32768L) 20 ($inBase+$first*32768L) (($last-$first)*32768L) }
        & $parallel 'body_leaky_up' @(($F.Input+($first-$d0+1)*32768L),($F.High+($first-$d0+1)*32768L),($F.Low+($first-$d0+1)*32768L)) @($true,$true,$true) (($last-$first)*256) -Strides @(128,128,128)
        if($d0 -eq 0){ & $fill $F.High 2 0x80008000L; & $fill $F.Low 2 0 }
        if($d1 -eq $decTiles){ & $fill ($F.High+($n+1)*32768L) 2 0x80008000L; & $fill ($F.Low+($n+1)*32768L) 2 0 }
        & $sync
        $upBatch10=[int][math]::Floor($frontStride/16384)
        # -RoundedKernels: two weight slots; the next phase's weights are queued as this phase starts, and waited for after it.
        if($RoundedKernels){ & $dmaQueued 18 $F.Weights 21 ($frontWeightOffset+393216) 786432 }
        $overlap=$F.Contains('PlanesNext'); $step10=0
        $interleave10={param([int]$r) if($r%2){ & $sync; & $ptr 0 18 $F.PhaseA; & $ptr 1 18 $F.Target; & $imm 2 (($r-1)/2); & $imm 3 $pairs; & $ptr 4 18 $F.PhaseB; & $call 'body_front10_interleave'; & $mark 'Combine'; & $sync } }
        for($r=0;$r -lt 10;$r++){
            $phaseWeights=$F.Weights
            if($RoundedKernels){
                & $dmaWait; if($r%2){ $phaseWeights=$F.WeightsNext }
                if($r -lt 9){ & $dmaQueued 18 $(if($r%2){$F.Weights}else{$F.WeightsNext}) 21 ($frontWeightOffset+393216+($r+1)*786432L) 786432 }
            } else { & $dma 18 $F.Weights 21 ($frontWeightOffset+393216+$r*786432L) 786432 }
            for($start=0;$start -lt $n;$start+=$upBatch10){
                $count=[math]::Min($upBatch10,$n-$start); $planesAt=if($overlap -and $step10%2){$F.PlanesNext}else{$F.Planes}
                & $ptr 0 18 ($F.High+32768+$start*32768L); & $ptr 1 18 ($F.Low+32768+$start*32768L); & $ptr 2 18 $phaseWeights; & $ptr 3 18 ($F.Tables+16384+12288*$r); & $imm 4 $count; & $ptr 5 18 $planesAt
                & $call $(if($r -lt 5){'body_conv_front10_up_early'}else{'body_conv_front10_up_late'}); & $mark 'HmxConv'; & $sync
                if($overlap){
                    if($step10){ & $join; & $mark 'Combine'; if($start -eq 0){ & $interleave10 ($r-1) } }
                    & $parallelStart "body_combine_front$sfx" @($planesAt,($(if($r%2){$F.PhaseB}else{$F.PhaseA})+$start*16384L),($F.Tables+139264+1024*$r-1024)) $count @($tileBytes,$tileBytes,0)
                    $step10++; & $mark 'Combine'; continue
                }
                & $parallel $(if($WeightPlanes -eq 2){"body_combine_conv$sfx"}else{"body_combine_front$sfx"}) @($F.Planes,($(if($r%2){$F.PhaseB}else{$F.PhaseA})+$start*16384L),($F.Tables+139264+1024*$r-1024)) @($true,$true,$false) $count
                & $mark 'Combine'
            }
            if(-not $overlap){ & $interleave10 $r }
        }
        if($overlap){ & $join; & $mark 'Combine'; & $interleave10 9 }
        if($ExportFrontTensors){ & $sync; & $dma 25 ($upsSlot+$t0*16384L) 18 $F.Target (($t1-$t0)*16384L) }
        & $dma 18 $F.Sum $sourceBase ($sourceAt+$t0*16384L) (($t1-$t0)*16384L); & $sync
        if(0 -notin $SuppliedSectionInputs){
            if($RoundedKernels){ & $parallel 'body_front10_add' @($F.Target,$F.Sum,($F.Tables+149504)) @($true,$true,$false) ($t1-$t0) -Strides @(16384,16384,0) }
            else { & $ptr 0 18 $F.Target; & $ptr 1 18 $F.Sum; & $ptr 2 18 ($F.Tables+149504); & $imm 3 ($t1-$t0); & $call 'body_front10_add' }
            & $mark 'Combine'
        }
        if($t1 -eq $tiles){ & $padRows ($F.Sum+($tiles-1-$t0)*16384L) 0x8000 }
        & $sync; & $dma 25 ($r0Slot+$t0*16384L) 18 $F.Sum (($t1-$t0)*16384L)
        if($ValidPcmSpans){ $s.Add(@{Op='label';Name=$frontEnd}) }
    }
    # 128-channel front over 256-channel mean tiles s0 .. s1 - 1 (mean at chainOffset): LeakyReLU(0.1), the three ups[1]
    # phase pairs, interleave, the reflection of frame 0 at the start. Tables and the three phase pairs' weights load once;
    # the tiles run in pieces of at most frontPieceTiles, each with its own halo, so VTCM does not grow with the span.
    $spanFront1={param([int]$s0,[int]$s1)
        $F=$spanFront
        & $wsCheck 'Main256.Final' $span.Index 'Read' ([math]::Max(0,$s0-1)) ([math]::Min($upTiles,$s1+1))
        if($Source){ & $wsCheck 'Source128.Final' $span.Index 'Read' (6*$s0) ([math]::Min($tiles,6*$s1)) }; & $wsCheck 'Main128.Input' $span.Index 'Write' (6*$s0) ([math]::Min($tiles,6*$s1))
        & $dma 18 $F.Tables 22 $frontParameterOffset 65536
        $slots=@($F.Weights,$F.Weights1,$F.Weights2)
        for($c=0;$c -lt 3;$c++){ & $dma 18 $slots[$c] 21 ($frontWeightOffset+49152+$c*393216L) 393216 }
        $frontEnd=& $label; $frontRangeStart=$s0
        for($p0=$s0;$p0 -lt $s1;$p0+=$frontPieceTiles){
            if($ValidPcmSpans -and $p0){ & $checkExtent $frontEnd (160*(6*$p0-8)) }
            & $frontPiece1 $p0 ([math]::Min($s1,$p0+$frontPieceTiles)) $slots $s1
        }
        # Behind the label: a run that ends early waits for what it queued too.
        $s.Add(@{Op='label';Name=$frontEnd}); & $dmaWait
    }
    # -RoundedKernels: transfers are queued in order. The next piece's input loads into the buffer the leaky ReLU has read, this
    # piece's source sum loads behind the last piece's store from the same buffer, and one wait before the add covers them.
    $frontPiece1={param([int]$s0,[int]$s1,[long[]]$slots,[int]$rangeEnd)
        $queueAhead=$RoundedKernels
        $F=$spanFront; $n=$s1-$s0; $first=[math]::Max(0,$s0-1); $last=[math]::Min($upTiles,$s1+1)
        $t0=6*$s0; $t1=[math]::Min($tiles,6*$s1)
        $pairs=if($s1 -eq $upTiles){[int][math]::Ceiling(($upFrames-32*$s0)/2)}else{16*$n}
        if(-not $queueAhead -or $s0 -eq $frontRangeStart){ & $dma 18 ($F.Input+($first-$s0+1)*16384L) 25 ($chainOffset+$first*16384L) (($last-$first)*16384L) }
        & $parallel 'body_leaky_up' @(($F.Input+($first-$s0+1)*16384L),($F.High+($first-$s0+1)*16384L),($F.Low+($first-$s0+1)*16384L)) @($true,$true,$true) (($last-$first)*128) -Strides @(128,128,128)
        if($s0 -eq 0){ & $fillVectors $F.High 128 0x80008000L; & $fillVectors $F.Low 128 0 }
        if($s1 -eq $upTiles){ & $fillVectors ($F.High+($n+1)*16384L) 128 0x80008000L; & $fillVectors ($F.Low+($n+1)*16384L) 128 0 }
        & $sync
        if($queueAhead){
            & $dmaQueued 18 $F.Sum $sourceBase ($sourceAt+$t0*8192L) (($t1-$t0)*8192L)
            if($s1 -lt $rangeEnd){
                $nextEnd=[math]::Min($rangeEnd,$s1+$frontPieceTiles); $nextFirst=[math]::Max(0,$s1-1); $nextLast=[math]::Min($upTiles,$nextEnd+1)
                & $dmaQueued 18 ($F.Input+($nextFirst-$s1+1)*16384L) 25 ($chainOffset+$nextFirst*16384L) (($nextLast-$nextFirst)*16384L)
            }
        }
        $overlap=$F.Contains('PlanesNext'); $step1=0
        $interleave1={param([int]$c)
            $wholeTiles=if($RoundedKernels){[int][math]::Floor($pairs/16)}else{0}
            if($wholeTiles){
                & $parallel "body_front_interleave_$c" @($F.Phase,$F.Target) @($true,$true) $wholeTiles -Strides @(16384,49152)
            }
            if($pairs-16*$wholeTiles){
                & $ptr 0 18 ($F.Phase+16384L*$wholeTiles); & $ptr 1 18 ($F.Target+49152L*$wholeTiles)
                & $imm 2 $c; & $imm 3 ($pairs-16*$wholeTiles); & $call 'body_front_interleave'
            }
            & $mark 'Combine'; & $sync
        }
        for($c=0;$c -lt 3;$c++){
            for($start=0;$start -lt $n;$start+=$upBatch){
                $count=[math]::Min($upBatch,$n-$start); $planesAt=if($overlap -and $step1%2){$F.PlanesNext}else{$F.Planes}
                & $ptr 0 18 ($F.High+($start+1)*16384L); & $ptr 1 18 ($F.Low+($start+1)*16384L); & $ptr 2 18 $slots[$c]; & $ptr 3 18 ($F.Tables+16384+12288*$c); & $imm 4 $count; & $ptr 5 18 $planesAt
                & $call $(if($c -lt 2){'body_conv_front_up_early'}else{'body_conv_front_up_late'}); & $mark 'HmxConv'; & $sync
                if($overlap){
                    if($step1){ & $join; & $mark 'Combine'; if($start -eq 0){ & $interleave1 ($c-1) } }
                    & $parallelStart 'body_combine_conv256' @($planesAt,($F.Phase+$start*16384L),($F.Tables+53248+2048*$c-1024)) $count @(16384,16384,0)
                    $step1++; & $mark 'Combine'; continue
                }
                & $parallel 'body_combine_conv256' @($F.Planes,($F.Phase+$start*16384L),($F.Tables+53248+2048*$c-1024)) @($true,$true,$false) $count -Strides @(16384,16384,0); & $mark 'Combine'; & $sync
            }
            if(-not $overlap){ & $interleave1 $c }
        }
        if($overlap){ & $join; & $mark 'Combine'; & $interleave1 2 }
        if($s0 -eq 0){
            # Reflection: padded frame 0 is padded frame 2 (even halfwords of row pairs 0 and 1 of tile 0).
            & $imm 6 0xFFFF0000L; $s.Add(@{Op='vsplat';d=30;s=6}); & $imm 6 0x0000FFFFL; $s.Add(@{Op='vsplat';d=31;s=6})
            for($blk=0;$blk -lt 4;$blk++){
                & $ptr 4 18 ($F.Target+2048*$blk); $s.Add(@{Op='vload';d=0;s=4;Offset=0}); $s.Add(@{Op='vload';d=1;s=4;Offset=128})
                $s.Add(@{Op='vand';d=0;s=0;t=30}); $s.Add(@{Op='vand';d=1;s=1;t=31}); $s.Add(@{Op='vor';d=0;s=0;t=1}); $s.Add(@{Op='vstore';s=4;t=0;Offset=0})
            }
        }
        if($queueAhead){ & $dmaWait }
        if($ExportFrontTensors){ & $sync; & $dma 25 ($upsSlot+$t0*8192L) 18 $F.Target (($t1-$t0)*8192L) }
        if(-not $queueAhead){ & $dma 18 $F.Sum $sourceBase ($sourceAt+$t0*8192L) (($t1-$t0)*8192L) }; & $sync
        if(1 -notin $SuppliedSectionInputs){
            & $parallel 'body_front_add' @($F.Target,$F.Sum,($F.Tables+59392)) @($true,$true,$false) ($t1-$t0) -Strides @(8192,8192,0); & $mark 'Combine'
        }
        if($t1 -eq $tiles){ & $padRows ($F.Sum+($tiles-1-$t0)*8192L) 0x8000 }
        & $sync; & $(if($queueAhead){$dmaQueued}else{$dma}) 25 ($r0Slot+$t0*8192L) 18 $F.Sum (($t1-$t0)*8192L)
    }
    # noise_convs of the bound source section over its tiles c0 .. c1 - 1, from har in the workspace with a tile of halo
    # each side (zero past either end), in batches; the sum goes to the section's input in the workspace.
    $spanNoise={param([int]$c0,[int]$c1)
        if($ValidPcmSpans){
            $noiseEnd=& $label
            if($c0){ & $checkExtent $noiseEnd (($c0-12)*$(if($Channels -eq 256){960}else{160})) }
        }
        $F=$spanFront; $n=$c1-$c0; $harTile=if($Channels -eq 256){16384L}else{4096L}
        # A windowed har is read at tile - origin, its low plane after the window.
        $harO=& $wsOrigin "Har$Channels" $span.Index; $harPlane=if($workspace["Har$Channels"].Windowed){[long]$workspace["Har$Channels"].WindowTiles}else{[long]$tiles}
        & $wsCheck "Source$Channels.Input" $span.Index 'Write' $c0 $c1
        # -RoundedKernels: two pairs of windows; the next batch's har is queued as this batch starts, and waited for after it.
        $loadWindows={param([int]$start)
            $count=[math]::Min($batch,$c1-$start); $first=[math]::Max(0,$start-1); $last=[math]::Min($tiles,$start+$count+1)
            $pair=if((($start-$c0)/$batch)%2){@($F.WindowNext,$F.WindowLowNext)}else{@($F.Window,$F.WindowLow)}
            & $dmaQueued 18 ($pair[0]+($first-$start+1)*$harTile) $sec.HarReg ($sec.HarAt+($first-$harO)*$harTile) (($last-$first)*$harTile)
            & $dmaQueued 18 ($pair[1]+($first-$start+1)*$harTile) $sec.HarReg ($sec.HarAt+$harPlane*$harTile+($first-$harO)*$harTile) (($last-$first)*$harTile) }
        $loadSource=if($RoundedKernels){$dmaQueued}else{$dma}
        & $loadSource 18 $F.Weights 21 $sec.ConvWeights $(if($Channels -eq 256){393216L}else{49152L}); & $loadSource 18 $F.Tables 22 $sec.ConvTables $(if($Channels -eq 256){163840L}else{65536L})
        if($RoundedKernels){ & $loadWindows $c0 }
        for($start=$c0;$start -lt $c1;$start+=$batch){
            $count=[math]::Min($batch,$c1-$start); $first=[math]::Max(0,$start-1); $last=[math]::Min($tiles,$start+$count+1)
            $windowAt=$F.Window; $windowLowAt=$F.WindowLow
            if($RoundedKernels){
                & $dmaWait; if((($start-$c0)/$batch)%2){ $windowAt=$F.WindowNext; $windowLowAt=$F.WindowLowNext }
                if($start+$batch -lt $c1){ & $loadWindows ($start+$batch) }
            }
            if($start -eq 0){ & $fillVectors $windowAt ($harTile/128) 0x80008000L; & $fillVectors $windowLowAt ($harTile/128) 0 }
            if($start+$count -eq $tiles){ & $fillVectors ($windowAt+($count+1)*$harTile) ($harTile/128) 0x80008000L; & $fillVectors ($windowLowAt+($count+1)*$harTile) ($harTile/128) 0 }
            if(-not $RoundedKernels){
            & $dma 18 ($windowAt+($first-$start+1)*$harTile) $sec.HarReg ($sec.HarAt+($first-$harO)*$harTile) (($last-$first)*$harTile)
            & $dma 18 ($windowLowAt+($first-$start+1)*$harTile) $sec.HarReg ($sec.HarAt+$harPlane*$harTile+($first-$harO)*$harTile) (($last-$first)*$harTile)
            }
            & $ptr 0 18 ($windowAt+$harTile); & $ptr 1 18 ($windowLowAt+$harTile); & $ptr 2 18 $F.Weights; & $ptr 3 18 $F.Tables; & $imm 4 $count; & $ptr 5 18 $F.Planes
            & $call $(if($Channels -eq 256){'body_conv_front10_noise'}else{'body_conv_front_noise'}); & $mark 'HmxConv'; & $sync
            & $parallel "body_combine_noise$sfx" @($F.Planes,($F.Sum+($start-$c0)*[long]$tileBytes),($F.Tables+$(if($Channels -eq 256){12288}else{8192}))) @($true,$true,$false) $count
            & $mark 'Combine'
        }
        if($c1 -eq $tiles){ & $padRows ($F.Sum+($tiles-1-$c0)*[long]$tileBytes) 0x8000 }
        & $sync; & $dma 25 ($r0Slot+$c0*[long]$tileBytes) 18 $F.Sum ($n*[long]$tileBytes)
        if($ValidPcmSpans){ $s.Add(@{Op='label';Name=$noiseEnd}) }
    }
    # The bound section's state between spans, step $j the next to run. -LiveState moves these parts (VTCM offset, bytes):
    # the two tiles a convolution reads back, the one tile a residual reads back, the progress words, and on the way in
    # the constants. The level banks are loaded after the state and are no part of it.
    $liveSections=[ordered]@{}
    $liveParts={param([int]$j,[switch]$Constants)
        $slot=($batch*[long]$j) % $ringTiles; $read=if($tall){0L}else{($slot+$ringTiles-1) % $ringTiles}
        if($sectionSchedule -eq 'Chunked'){ if(-not $tall){ throw 'The live state is worked out for tall blocks.' }; ,@($tileRegions.History,(6L*$historyBytes)) }
        else { foreach($plane in $(if($noLowRings){,'High'}else{'High','Low'})){ foreach($st in $stageList){ for($b=0;$b -lt $branches;$b++){ ,@(($fillAt["$plane.$st"]+$b*$fillBytes+$slot*$tileBytes),$guardBytes) } } } }
        ,@(($tileRegions.Input+$read*$tileBytes),[long]$tileBytes)
        for($b=0;$b -lt $(if($shortened){1}else{2})*$branches;$b++){ ,@(($tileRegions.Levels+$b*$ringBytes+$read*$tileBytes),[long]$tileBytes) }
        if($Constants){ $from=if($LevelBanks){$tileRegions.Records}else{$tileRegions.Kms}; ,@($from,($stateFrom+$stateBytes-$from)) }
        elseif($sectionSchedule -eq 'Backward'){ ,@($tileRegions.Progress,128L) } }
    $moveParts={param([object[]]$parts,[switch]$Save)
        foreach($part in $parts){
            if($part[0] -lt $stateFrom -or $part[0]+$part[1] -gt $stateFrom+$stateBytes){ throw 'A live part lies outside the state.' }
            if($dmaQueue.InFlight -eq 4){ & $dmaWait }
            $away=$stateSlot+$part[0]-$stateFrom
            if($Save){ & $dmaQueued 25 $away 18 $part[0] $part[1] } else { & $dmaQueued 18 $part[0] 25 $away $part[1] } }
        & $dmaWait }
    # With -LiveState, labels at both ends of the code Test-KokoroLiveState runs, and the storage it needs to know.
    $liveMark={param([string]$at,[int]$j) if($LiveState){ $s.Add(@{Op='label';Name="live_$at$($sfx)_$($span.Index)"}); $reach=@{}
        for($branch=0;$branch -lt $branches;$branch++){ for($st=0;$st -lt 6;$st++){ $side=$(if($st % 2){1}else{1+$st})*($sectionKernels[$branch]-1)/2; $delay=& $tapDelay $branch $st
            $reach["b${branch}_s$st"]=@([long][math]::Floor((-$side-$delay)/32),[long][math]::Floor(($side-$delay+31)/32)) } }
        if(-not $liveSections.Contains($sfx)){ $liveSections[$sfx]=[ordered]@{StateFrom=[long]$stateFrom;StateBytes=[long]$stateBytes;Slot=[long]$stateSlot;Tile=[long]$tileBytes;Planes=[long]$planesStride;Kms=[long]$kmsBytes;Ring=[long]$ringBytes;JoinPlanes=65536L;JoinLow=$(if($tileRegions.Contains('TailSpectrum')){[long]($tileRegions.TailSpectrumLow-$tileRegions.TailSpectrum)}else{0L});Reach=$reach;Progress=$(if($sectionSchedule -eq 'Backward'){ @{At=[long]$tileRegions.Progress;Count=$batch;Spans=@{}} })} }
        if($at -ceq 'in' -and $liveSections[$sfx].Progress){ $liveSections[$sfx].Progress.Spans[[int]$span.Index]=6L*$j } } }
    $stateIn={param([int]$j) & $liveMark 'in' $j; if($LiveState){ & $moveParts @(& $liveParts $j -Constants) } else { & $dma 18 $stateFrom 25 $stateSlot $stateBytes }; & $sync }
    # Steps $first to $j - 1 have run. The run that began the section saves everything.
    $stateOut={param([int]$first,[int]$j) & $sync; if($LiveState -and $first -gt 0){ & $moveParts @(& $liveParts $j) -Save } else { & $dma 25 $stateSlot 18 $stateFrom $stateBytes }; if($first -gt 0){ & $liveMark 'out' } }
    # A computed source's steps in a span: noise_convs over its tiles, then noise_res steps from its saved state.
    $sourceSpan={param([int]$c0,[int]$c1,[int]$j0,[int]$j1,[int]$stepCount,[switch]$Generic)
        if($c1 -gt $c0){ & $spanNoise $c0 $c1 }
        if($j1 -gt $j0){
            if($j0 -eq 0){ . $sectionInit } else { & $stateIn $j0 }
            & $levelLoad $(if($Channels -eq 256){2}else{3}) $span.Index $(if($Generic -and $sectionSchedule -eq 'Backward'){& $runOrigin $j0}else{0})
            # In the span loop a resident source's lockstep run takes its first step at run time, as the 128-channel run does.
            if($Generic -and $sectionSchedule -eq 'Backward'){ . $backwardRun $j0 $j1 $runName -Runtime } else { . $sectionRun $j0 $j1 $runName }
            if($j1 -lt $stepCount){ & $stateOut $j0 $j1 } elseif($j0 -gt 0){ & $liveMark 'out' }
        }
    }
    # The tail over output tiles t0 .. t1 - 1 of the bound section's final tensor.
    $tailRange={param([int]$t0,[int]$t1)
        if($ValidPcmSpans -and $t0){ & $checkExtent 'valid_pcm_exit' (160*$t0) }
        if($ValidPcmSpans){ & $imm 5 $t1; $s.Add(@{Op='store';s=23;t=5;Offset=100}) }
        if($DocumentStream){
            $normalOutput=& $label
            $s.Add(@{Op='load';d=4;s=29;Offset=52}); & $imm 5 0
            $s.Add(@{Op='eq';d=0;s=4;t=5}); $s.Add(@{Op='jump-p';u=0;Label=$normalOutput})
            & $ptr 23 20 ($streamPcmOffset-$pcmOffset)
            $s.Add(@{Op='label';Name=$normalOutput})
        }
        # The tail reads two tiles of halo each side (Add-KokoroGeneratorTail16JobSteps: conv_post and the spectrum).
        & $wsCheck 'Main128.Final' $span.Index 'Read' ([math]::Max(0,$t0-2)) ([math]::Min($tiles,$t1+2))
        & $mark 'Boundary' 'Tail'; & $sync
        # Keep the final partial batch and its spectrum halo. Test the next batch before issuing DMA.
        $beforeBatch=$null
        if($DocumentStream){
            $beforeBatch={
                param([int]$begin,[int]$end)
                if($begin){ & $checkExtent 'document_tail_end' (160*$begin) }
                $s.Add(@{Op='load';d=6;s=29;Offset=60})
                & $imm 5 $end
                $s.Add(@{Op='store';s=6;t=5;Offset=100})
            }
        }
        $tailPcm=@{PcmBase=23;PcmOffset=$pcmOffset}
        if($PcmRing){
            # Span k's PCM at the front of PCM slot k mod InputRing; each batch's address is tagged for the span loop.
            $pcmSlotAt=$pcmRingAt+($span.Index % $InputRing)*$pcmSlotBytes
            $tailPcm=@{PcmBase=20;PcmOffset=($pcmSlotAt-320L*$t0);PcmTagger={param([int]$from,[long]$value)
                $hits=@(for($q=$from;$q+1 -lt $s.Count;$q++){ if($s[$q].Op -ceq 'lo' -and $s[$q+1].Op -ceq 'hi' -and $s[$q+1].x -eq $s[$q].x -and ((([long]$s[$q].i -band 65535) -bor (([long]$s[$q+1].i -band 65535) -shl 16)) -eq ($value -band 0xffffffffL))){ $q } })
                if($hits.Count -ne 1){throw "A PCM batch address is not one immediate ($($hits.Count)) from $from of $($s.Count): $(($s[$from..([math]::Min($s.Count-1,$from+7))] | ForEach-Object { "$($_.Op):$($_.x):$($_.i)" }) -join " ") want $value"}
                $s[$hits[0]].Ring=@{Base=($pcmRingAt+$value-$pcmSlotAt);SlotBytes=$pcmSlotBytes;Slots=$InputRing} }}
        }
        Add-KokoroGeneratorTail16JobSteps -BatchTiles $tailBatch -BeforePcmBatch $beforeBatch -EmitParallel $parallelEmitter -Steps $s -Calls $calls -Frames $Frames -InputBase 25 -InputOffset $finalOffset -WeightsBase 21 -WeightsOffset $tailWeightOffset -TablesBase 22 -TablesOffset $tailParameterOffset @tailPcm -FirstTile $t0 -EndTile $t1 -LabelPrefix "t16r$t0"
        if($DocumentStream){$s.Add(@{Op='load';d=23;s=29;Offset=60})}
    }
    # Spans ($spans): per span the 256-channel front and section, then the 128-channel front, section and tail. A
    # section's first steps start from its initial state; later ones restore the state its previous steps saved.
    # One span. Generic: the uniform span's code for the span loop (its lockstep runs take their steps at run time).
    # Bind section i for span k: its input and output addressed at tile - origin (no change unless windowed).
    $bindSpan={param([int]$bindIndex,[int]$bindSpanAt)
        . $bind $bindIndex
        $r0Slot-=$tileBytes*(& $wsOrigin "$wsRole.Input" $bindSpanAt); $r0Offset=$r0Slot; $finalOffset-=$tileBytes*(& $wsOrigin "$wsRole.Final" $bindSpanAt) }
    # Before span k: each windowed tensor's carry (tiles from the new origin on) moves to its window's front, through VTCM
    # at 0 (no section state is resident between spans).
    $windowMoves={param([int]$k)
        foreach($t in $workspace.Values){
            if(-not $t.Windowed -or $k -eq 0 -or $t.Carries[$k] -eq 0 -or $t.Shifts[$k] -eq 0){ continue }
            if($t.Role -eq 'Har'){
                # Two planes, each WindowTiles: Har256 phase-major (16384 bytes a tile), Har128 har60 (4096).
                $planeAt,$planeTile=if($t.Tensor -eq 'Har256'){$harPmAt,16384L}else{$har60At,4096L}
                $moveBytes=[long]$t.Carries[$k]*$planeTile
                foreach($plane in 0,1){ $slot=$planeAt+$plane*[long]$t.WindowTiles*$planeTile
                    & $dma 18 0 25 ($slot+$t.Shifts[$k]*$planeTile) $moveBytes; & $dma 25 $slot 18 0 $moveBytes }
                continue }
            . $bind $(if($t.Role -eq 'Main'){$t.Of}else{$sourceSectionOf[$t.Of]})
            $slot=if($t.Tensor -like '*.Input'){$r0Slot}else{$finalOffset}; $moveBytes=[long]$t.Carries[$k]*$t.TileBytes
            & $dma 18 0 25 ($slot+$t.Shifts[$k]*$t.TileBytes) $moveBytes; & $dma 25 $slot 18 0 $moveBytes
        } }
    $emitSpan={param($span,[switch]$Generic)
        $runName=if($Generic){'_su'}else{"_s$($span.Index)"}
        $ledgerSpan=if($Generic){"$u0-$($u1-1)"}else{"$($span.Index)"}
        if($StopAfterSpanStage -eq 'Start'){ $spanStopped=$true }
        if($spanStopped){ return }
        if($PmuEvents){ $pmuStage[0]='Source' }
        & $windowMoves $span.Index
        if($InputRingMailbox){
            # Wait until the producer has filled this span's slot (produced > k), at most InputRingWaitMs; past that the
            # span runs on whatever the slot holds, so a stalled producer shows in the PCM instead of hanging the DSP.
            $ringReady=& $label; $ringPoll=& $label; $ringLate=& $label
            & $ptr 4 20 $ringMailboxAt; & $imm 5 $span.Index; $s.Add(@{Op='hwticks';d=6})
            $s.Add(@{Op='label';Name=$ringPoll}); $s.Add(@{Op='dcinva';s=4}); $s.Add(@{Op='syncht'}); $s.Add(@{Op='load';d=7;s=4;Offset=0})
            # hwticks fills a register pair: r6:r7 at the start, r8:r9 here (the low words count).
            $ringTimeout={ $s.Add(@{Op='hwticks';d=8}); $s.Add(@{Op='sub';d=8;s=8;t=6}); & $imm 3 (19200L*$InputRingWaitMs)
                $s.Add(@{Op='gtu';d=0;s=8;t=3}); $s.Add(@{Op='jump-p';u=0;Label=$ringLate}); $s.Add(@{Op='pause';i=$poolPause}); & $jump $ringPoll }
            $ringFed=if($PcmRing){& $label}else{$ringReady}
            $s.Add(@{Op='gtu';d=0;s=7;t=5}); $s.Add(@{Op='jump-p';u=0;Label=$ringFed}); & $ringTimeout
            if($PcmRing){
                # And PCM slot k mod InputRing is free: consumed + InputRing > k.
                $s.Add(@{Op='label';Name=$ringFed}); $s.Add(@{Op='load';d=7;s=4;Offset=4}); $s.Add(@{Op='addi';d=7;s=7;i=$InputRing})
                $s.Add(@{Op='gtu';d=0;s=7;t=5}); $s.Add(@{Op='jump-p';u=0;Label=$ringReady}); & $ringTimeout
            }
            # A span that gave up waiting counts itself in mailbox byte 132, on the DSP's line.
            $s.Add(@{Op='label';Name=$ringLate}); & $ptr 4 20 ($ringMailboxAt+128); $s.Add(@{Op='load';d=8;s=4;Offset=4}); $s.Add(@{Op='addi';d=8;s=8;i=1}); $s.Add(@{Op='store';s=4;t=8;Offset=4})
            $s.Add(@{Op='label';Name=$ringReady})
            if($SpanClock){ & $ptr 4 20 ($ringMailboxAt+128); $s.Add(@{Op='hwticks';d=6}); $s.Add(@{Op='store-d';s=4;t=6;Offset=16}); $s.Add(@{Op='upcycle';d=6}); $s.Add(@{Op='store-d';s=4;t=6;Offset=24}) }
        }
        if($InputRing -and $InputRingSelfFeed){
            # The test's producer: span k's field tiles and pitch frames into its slot, through VTCM at 0 in pieces no larger
            # than the window moves use there.
            $rr=$ringReads[$span.Index]
            # The field is section 0's input (its input base, whichever section is bound now).
            if($rr.XEnd -gt $rr.XFirst){ & $feedCopy ($bases[0][1]+32768L*$rr.XFirst) 0 (32768L*($rr.XEnd-$rr.XFirst)) }
            if($rr.F0End -gt $rr.F0First){ & $feedCopy ($sourceIn+4L*$rr.F0First) $ringXBytes ([math]::Max(2L,4L*($rr.F0End-$rr.F0First))) }
        }
        if($Source -and $SpanSource){ . $spanSourcePiece $span }
        if($Source){
            . $bindSpan $sourceSectionOf[0] $span.Index; $sourceAt=$finalOffset; $sourceBase=25; & $mark 'Boundary' 'Noise256'
            if($span.C1 -gt $span.C0){ & $spanNoise $span.C0 $span.C1; if($StopAfterSpanStage -eq 'Noise256'){ $spanStopped=$true; return } }
            if($SkipPairs){ $sourceAt=$r0Slot }
            . $sourceSpan $span.C0 $span.C0 $span.R0 $span.R1 $slowSteps -Generic:$Generic; if($span.R1 -gt $span.R0 -and $StopAfterSpanStage -eq 'Source256'){ $spanStopped=$true; return }
        }
        else { $sourceBase=20; $sourceAt=$sourceStreams[0].InputOffset }
        . $bindSpan 0 $span.Index; $slowMean=$finalOffset
        & $mark 'Boundary' 'Front256'
        if($span.D1 -gt $span.D0){ & $spanFront0 $span.D0 $span.D1; if($StopAfterSpanStage -eq 'Front256'){ $spanStopped=$true; return } }
        if($span.J1 -gt $span.J0){
            if($span.J0 -eq 0){ . $sectionInit } else { & $stateIn $span.J0 }
            & $levelLoad 0 $span.Index
            . $sectionRun $span.J0 $span.J1 $runName
            if($span.J1 -lt $slowSteps){ & $stateOut $span.J0 $span.J1 } elseif($span.J0 -gt 0){ & $liveMark 'out' }
            if($StopAfterSpanStage -eq 'Section256'){ $spanStopped=$true; return }
        }
        if($sections.Count -lt 2){ return }
        if($Source){
            . $bindSpan $sourceSectionOf[1] $span.Index; $sourceAt=$finalOffset; $sourceBase=25; & $mark 'Boundary' 'Noise128'
            if($span.G1 -gt $span.G0){ & $spanNoise $span.G0 $span.G1; if($StopAfterSpanStage -eq 'Noise128'){ $spanStopped=$true; return } }
            . $sourceSpan $span.G0 $span.G0 $span.H0 $span.H1 $fastSteps -Generic:$Generic; if($span.H1 -gt $span.H0 -and $StopAfterSpanStage -eq 'Source128'){ $spanStopped=$true; return }
        }
        else { $sourceBase=20; $sourceAt=$sourceStreams[1].InputOffset }
        . $bindSpan 1 $span.Index; $chainOffset=$slowMean
        & $mark 'Boundary' 'Front128'
        if($span.S1 -gt $span.S0){ & $spanFront1 $span.S0 $span.S1; if($StopAfterSpanStage -eq 'Front128'){ $spanStopped=$true; return } }
        $joined=$false
        if($span.K1 -gt $span.K0){
            if($span.K0 -eq 0){ . $sectionInit } else { & $stateIn $span.K0 }
            & $levelLoad 1 $span.Index $(if($Generic -and $sectionSchedule -eq 'Backward'){& $runOrigin $span.K0}else{0})
            $tailJoin=$JoinedTail -and $Generic -and $sectionSchedule -eq 'Backward' -and $span.T1 -gt $span.T0; if($tailJoin){ & $joinPrime }; $joined=$tailJoin
            if($Generic -and $sectionSchedule -eq 'Backward'){ . $backwardRun $span.K0 $span.K1 $runName -Runtime; $tailJoin=$false } else { . $sectionRun $span.K0 $span.K1 $runName }
            if($span.K1 -lt $fastSteps){ & $stateOut $span.K0 $span.K1 } elseif($span.K0 -gt 0){ & $liveMark 'out' }
            if($StopAfterSpanStage -eq 'Section128'){ $spanStopped=$true; return }
        }
        if($span.T1 -gt $span.T0 -and -not $joined){ & $tailRange $span.T0 $span.T1 }
        if($InputRingMailbox){
            # Done = k + 1 on the DSP's own line of the mailbox, cleaned so the producer sees it.
            & $sync; & $ptr 4 20 ($ringMailboxAt+128)
            if($SpanClock){ foreach($at in 16,24){ $s.Add(@{Op='load-d';d=6;s=4;Offset=$at}); $s.Add(@{Op='store-d';s=4;t=6;Offset=($at+16)}) }
                $s.Add(@{Op='hwticks';d=6}); $s.Add(@{Op='store-d';s=4;t=6;Offset=48}); $s.Add(@{Op='upcycle';d=6}); $s.Add(@{Op='store-d';s=4;t=6;Offset=56}) }
            & $imm 5 ($span.Index+1); $s.Add(@{Op='store';s=4;t=5;Offset=0}); $s.Add(@{Op='dccleana';s=4}); $s.Add(@{Op='syncht'})
        }
        if($InputRing -and $InputRingSelfFeed -and -not $global:RingNoJunk){
            # Junk over the slot once its span is done.
            & $sync; & $fillVectors 0 ($feedPiece/128) 0x5A5AA5A5L; & $sync
            for($w=0L;$w -lt $ringSlotBytes;$w+=$feedPiece){ $at=$s.Count; & $dma $ringReg (& $ringSlot $span.Index $w) 18 0 ([math]::Min($feedPiece,$ringSlotBytes-$w)); & $ringTag ($at+3) $w }
        }
    }
    # A uniform span: every range a constant step from the previous span's, and no stage at an edge of the input (no
    # step with edge treatment, no front or tail range touching either end), so its code differs from its neighbours'
    # only in immediates that advance by a constant per span.
    $rangeNames=@('D0','D1','In0','In1','J0','J1','S0','S1','F0','F1','K0','K1','T0','T1') | Where-Object { $spans[0].PSObject.Properties.Name -contains $_ }
    $spanRejections=[Collections.Generic.List[string]]::new()
    $uniformSpan={param([int]$k)
        $no={param([string]$why) $spanRejections.Add("span ${k}: $why"); $false}
        if($k -lt 1 -or $k+1 -ge $spans.Count){ return (& $no 'first or last') }
        $spanBefore=$spans[$k-1]; $spanHere=$spans[$k]; $spanAfter=$spans[$k+1]
        foreach($n in $rangeNames){ $before=$spanHere.$n-$spanBefore.$n; $after=$spanAfter.$n-$spanHere.$n; if($before -ne $after -or $before -le 0){ return (& $no "$n steps $before then $after") } }
        . $bind 0
        if($spanHere.D0 -lt 1 -or $spanHere.D1 -ge $decTiles -or 10*$spanHere.D1 -ge $tiles){ return (& $no '256-channel front at an edge') }
        for($j=$spanHere.J0;$j -lt $spanHere.J1;$j++){ if(& $edgeStep $j){ return (& $no "256-channel step $j at an edge") } }
        if($Source){
            . $bind $sourceSectionOf[0]
            # A resident source's lockstep runs take their first step at run time: an even run, on the previous span's parity.
            foreach($pair in @('R0','R1'),@('H0','H1')){
                if($spanHere.PSObject.Properties.Name -notcontains $pair[0]){ continue }
                $a0=$spanHere.($pair[0]); $a1=$spanHere.($pair[1])
                if($a1 -gt $a0 -and (($a1-$a0) % 2 -or ($a0 % 2) -ne ($spanBefore.($pair[0]) % 2))){ return (& $no "odd resident source run $($pair[0])") }
            }
            . $bind $sourceSectionOf[0]
            if($spanHere.C0 -lt 1 -or $spanHere.C1 -ge $tiles){ return (& $no 'noise_convs.0 at an edge') }
            for($j=$spanHere.R0;$j -lt $spanHere.R1;$j++){ if(& $edgeStep $j){ return (& $no "noise_res.0 step $j at an edge") } }
            if($sections.Count -gt 3){
                . $bind $sourceSectionOf[1]
                if($spanHere.G0 -lt 1 -or $spanHere.G1 -ge $tiles){ return (& $no 'noise_convs.1 at an edge') }
                for($j=$spanHere.H0;$j -lt $spanHere.H1;$j++){ if(& $edgeStep $j){ return (& $no "noise_res.1 step $j at an edge") } }
            }
            . $bind 0
        }
        if($sections.Count -gt 1){
            . $bind 1
            if($spanHere.S0 -lt 1 -or $spanHere.S1 -ge $upTiles -or 6*$spanHere.S1 -ge $tiles -or $spanHere.T0 -lt 2 -or $spanHere.T1+2 -gt $tiles -or [math]::Floor(($Frames-2)/32) -lt $spanHere.T1){ return (& $no '128-channel front or tail at an edge') }
            if(($spanHere.K1-$spanHere.K0) % 2 -or ($spanHere.K0 % 2) -ne ($spanBefore.K0 % 2)){ return (& $no 'odd lockstep run') }
            for($j=$spanHere.K0;$j -lt $spanHere.K1;$j++){ if(& $edgeStep $j){ return (& $no "128-channel step $j at an edge") } }
        }
        $true
    }
    # Span-relative code from three consecutive uniform spans' code: identical operations, and each lo/hi immediate
    # pair either equal in all three or advancing by one constant stride, which becomes base + r16 * stride (r16 the
    # span index; r14 the scratch, free between an immediate and its use).
    $spanRelative={param($A,$B,$C,[int]$first)
        if($A.Count -ne $B.Count -or $A.Count -ne $C.Count){throw 'Uniform spans emit different instruction counts.'}
        $out=[Collections.Generic.List[hashtable]]::new(); $typed=foreach($list in $A,$B,$C){ ,[HexagonStep]::FromTables($script:Hexagon,$list) }
        for($i=0;$i -lt $A.Count;$i++){
            $x=$A[$i]
            if($x.Op -ceq 'lo' -and $i+1 -lt $A.Count -and $A[$i+1].Op -ceq 'hi' -and $A[$i+1].x -eq $x.x){
                $v=foreach($list in $A,$B,$C){ [long]$list[$i].i -bor ([long]$list[$i+1].i -shl 16) }
                if($x.Ring){
                    # A ring slot: base + (r16 & (slots - 1)) * slot bytes, the slot register itself the second scratch.
                    $rg=$x.Ring
                    for($q=0;$q -lt 3;$q++){ if($v[$q] -ne (($rg.Base+(($first+$q)%$rg.Slots)*$rg.SlotBytes) -band 0xffffffffL)){throw "Ring immediate at step $i is not its slot."} }
                    if($x.x -in 14,16){throw 'A ring immediate cannot use r14 or r16.'}
                    $out.Add(@{Op='lo';x=14;i=(($rg.Slots-1) -band 65535)}); $out.Add(@{Op='hi';x=14;i=0}); $out.Add(@{Op='and';d=14;s=14;t=16})
                    $out.Add(@{Op='lo';x=$x.x;i=($rg.SlotBytes -band 65535)}); $out.Add(@{Op='hi';x=$x.x;i=($rg.SlotBytes -shr 16)}); $out.Add(@{Op='mpyi';d=14;s=14;t=$x.x})
                    $out.Add(@{Op='lo';x=$x.x;i=($rg.Base -band 65535)}); $out.Add(@{Op='hi';x=$x.x;i=($rg.Base -shr 16)}); $out.Add(@{Op='add';d=$x.x;s=$x.x;t=14})
                    $i++; continue
                }
                $stride=($v[1]-$v[0]) -band 0xffffffffL
                if($stride -ne (($v[2]-$v[1]) -band 0xffffffffL)){throw "Immediate at step $i does not advance by one stride."}
                if($stride -eq 0){ $out.Add($x); $out.Add($A[$i+1]); $i++; continue }
                if($x.x -in 14,16){throw 'A span-relative immediate cannot use r14 or r16.'}
                $base=($v[0]-$first*$stride) -band 0xffffffffL
                $out.Add(@{Op='lo';x=$x.x;i=($base -band 65535)}); $out.Add(@{Op='hi';x=$x.x;i=($base -shr 16)})
                $out.Add(@{Op='lo';x=14;i=($stride -band 65535)}); $out.Add(@{Op='hi';x=14;i=($stride -shr 16)})
                $out.Add(@{Op='mpyi';d=14;s=14;t=16}); $out.Add(@{Op='add';d=$x.x;s=$x.x;t=14})
                $i++; continue
            }
            if(-not (Test-HexagonSameStep $typed[0][$i] $typed[1][$i]) -or -not (Test-HexagonSameStep $typed[0][$i] $typed[2][$i])){throw "Uniform spans differ at step $i ($($x.Op))."}
            $out.Add($x)
        }
        , $out.ToArray()
    }
    $spanBodies=[Collections.Generic.List[object]]::new()
    $spanStopped=$false
    $spanJob={
        # The longest run of uniform spans [u0, u1), looped when it holds at least three spans.
        $u0=-1; $u1=-1
        for($spanAt=0;$spanAt -lt $spans.Count;$spanAt++){ if(& $uniformSpan $spanAt){ if($u0 -lt 0){$u0=$spanAt}; $u1=$spanAt+1 } elseif($u0 -ge 0){ break } }
        if($u1-$u0 -lt 3){ $u0=$spans.Count; $u1=$spans.Count }
        for($spanAt=0;$spanAt -lt $u0;$spanAt++){ . $emitSpan $spans[$spanAt] }
        if($u0 -lt $spans.Count){
            $jobSteps=$s; $callsAt=$calls.Count; $bodiesAt=$lockstepBodies.Count; $spanCode=@()
            # The ledger keeps the first uniform span's transfers, counted once per looped span.
            $dmaRepeat=[long]($u1-$u0); $ledgerAt=$dmaLedger.Count
            $spanBodySets=@()
            foreach($spanAt in $u0,($u0+1),($u0+2)){
                $bodiesFrom=$lockstepBodies.Count
                $s=[Collections.Generic.List[hashtable]]::new(); . $emitSpan $spans[$spanAt] -Generic; $spanCode+=,$s
                $set=@(for($k=$bodiesFrom;$k -lt $lockstepBodies.Count;$k++){ ,@($lockstepBodies[$k][0],[HexagonStep]::FromTables($script:Hexagon,$lockstepBodies[$k][1])) }); $spanBodySets+=,$set
                if($spanAt -eq $u0){ $callsAt=$calls.Count; $bodiesAt=$lockstepBodies.Count; $ledgerAt=$dmaLedger.Count }
            }
            # The loop keeps the first span's lockstep bodies for every looped span, so they must be the same in each.
            foreach($other in 1,2){
                if($spanBodySets[$other].Count -ne $spanBodySets[0].Count){ throw 'Uniform spans emit different numbers of lockstep bodies.' }
                for($k=0;$k -lt $spanBodySets[0].Count;$k++){ $name,$one=$spanBodySets[0][$k]; $otherName,$two=$spanBodySets[$other][$k]
                    if($name -cne $otherName -or $one.Length -ne $two.Length){ throw "Uniform spans emit different lockstep bodies: $name and $otherName." }
                    for($n=0;$n -lt $one.Length;$n++){ if(-not (Test-HexagonSameStep $one[$n] $two[$n])){ throw "The lockstep body $name differs between uniform spans at step $n." } } }
            }
            $calls.RemoveRange($callsAt,$calls.Count-$callsAt); $lockstepBodies.RemoveRange($bodiesAt,$lockstepBodies.Count-$bodiesAt)
            $dmaLedger.RemoveRange($ledgerAt,$dmaLedger.Count-$ledgerAt); $dmaRepeat=1L
            $body=[Collections.Generic.List[hashtable]]::new(); $body.Add(@{Op='allocframe';Bytes=16})
            foreach($step in (& $spanRelative $spanCode[0] $spanCode[1] $spanCode[2] $u0)){ $body.Add($step) }
            $body.Add(@{Op='dealloc-return'}); $spanBodies.Add(@('body_span_uniform',$body.ToArray()))
            $s=$jobSteps
            & $imm 16 $u0
            $spansLoop=& $label; $spansDone=& $label
            $s.Add(@{Op='label';Name=$spansLoop}); & $call 'body_span_uniform'; $s.Add(@{Op='addi';d=16;s=16;i=1})
            if($SpanEndFromProducer){
                # End mark less the closing spans; the line is read fresh each time (the producer's).
                & $ptr 15 20 ($ringMailboxAt+8); $s.Add(@{Op='dcinva';s=15}); $s.Add(@{Op='syncht'}); $s.Add(@{Op='load';d=15;s=15;Offset=0})
                $s.Add(@{Op='addi';d=15;s=15;i=-($spans.Count-$u1)})
            } else { & $imm 15 $u1 }
            $s.Add(@{Op='eq';d=0;s=16;t=15}); $s.Add(@{Op='jump-p';u=0;Label=$spansDone}); & $jump $spansLoop
            $s.Add(@{Op='label';Name=$spansDone})
            if($SpanEndFromProducer){ & $ptr 15 20 ($ringMailboxAt+136); $s.Add(@{Op='store';s=15;t=16;Offset=0}); $closingFrom=$s.Count; $s.Add(@{Op='label';Name='stream_closing_from'}) }
            if($Source -and $SpanSource){
                # The loop ran spans u0 .. u1 - 1: the source stands where span u1 - 1 left it (the carry holds the P of its end).
                $need=& $spanSourceNeed $spans[$u1-1]; $sourceDone=$need[0]; $harDone=$need[1]
                $sourceState.CarryK=[int][math]::Floor((160L*$sourceDone-214)/300)
            }
        }
        for($spanAt=$u1;$spanAt -lt $spans.Count;$spanAt++){ . $emitSpan $spans[$spanAt] }
        $spanLoop=[pscustomobject]@{First=$u0;End=$u1;ClosingFrom=$(if($SpanEndFromProducer){$closingFrom}else{-1});ClosingTo=$(if($SpanEndFromProducer){$s.Count}else{-1})}
        if($SpanEndFromProducer -and $u0 -ge $spans.Count){ throw 'The run-time end needs a span loop.' }
    }
    if(-not $KernelsOnly){ for($section=0;$section -lt $sections.Count;$section++){
    if($section -gt 0){ $chainOffset=$finalOffset; $chainTiles=$tiles; . $bind $section }
    & $mark 'Boundary' "Front$Channels"
    if($sectionSchedule -ne 'Layer'){
        if($spanMode){ . $spanJob; break }
        . $sectionInit; . $sectionRun 0 ([int][math]::Ceiling(($tiles+3)/$batch)) ''
        continue
    }
    # Blocks: noise_res[1] first with -Front (index -1: its own weights and records, input computed in VTCM, kernel 11
    # bodies of branch 2), then the stage's branches.
    $blocks=[Collections.Generic.List[object]]::new()
    if($front10){ $blocks.Add(@{B=-1;K=7;W=$noiseWeightOffset;P=$noiseParameterOffset;Body=1}) }
    elseif($Front){ $blocks.Add(@{B=-1;K=11;W=$noiseWeightOffset;P=$noiseParameterOffset;Body=2}) }
    for($bb=0;$bb -lt $branches;$bb++){ $blocks.Add(@{B=$bb;K=$sectionKernels[$bb];W=$branchWeights[$bb];P=$pBase+$bb*6L*$recordBytes;Body=$bb}) }
    foreach($blk in $blocks){
        if($stopped){break}
        $b=$blk.B; $K=$blk.K
        if($b -ge 0){ & $mark 'Boundary' "Res${Channels}_$b" }
        if($b -lt 0 -and $front10){ & $front10Noise } elseif($b -lt 0){ & $frontNoise } else { & $dma 18 $offResidual $r0Base $r0Offset $tensorBytes }
        if($b -lt 0){ & $mark 'Boundary' "Noise$Channels" }
        if($RuntimeFrames){ & $mark 'Unmarked' -site 35; & $sync; & $padCapacity $offResidual 0 $tiles 0x8000 }
        if($AdaInMode -ne 'Constants'){
            if($b -le 0){ & $zeroRecord $offMoments; & $moments $offResidual $tiles; if($b -eq 0){ & $copyRecord $offInputMoments $offMoments } }
            else { & $copyRecord $offMoments $offInputMoments }
        }
        for($p=0;$p -lt 3 -and -not $stopped;$p++){
            $dilation=@(1,3,5)[$p]
            foreach($half in 0,1){
                if($stopped){continue}
                $st=2*$p+$half
                & $dma 18 $offParams 22 ($blk.P+$st*$recordBytes) $recordBytes
                & $dma 18 $offWeights 21 ($blk.W+$st*2L*$Channels*$Channels*$K) (2L*$Channels*$Channels*$K)
                $site=$siteByRecord[[long]($blk.P+$st*$recordBytes)]
                if($AdaInMode -eq 'Constants'){& $dma 18 $offMoments 22 ($constantsTableOffset+$site.Offset) $site.Bytes}
                elseif($AdaInMode -eq 'Export'){& $dma 23 ($exportOffset+$site.Offset) 18 $offMoments $site.Bytes}
                & $ptr 0 18 $offMoments; & $ptr 1 18 $offParams; & $ptr 2 18 $offKms
                if($AdaInMode -eq 'Constants'){& $call "body_constant$sfx"}
                else {
                    if($RuntimeFrames){ & $liveFrames 3 }else{ & $imm 3 $Frames }
                    & $call "body_coeff$sfx"; & $mark 'Coefficients'
                }
                if($AdaInMode -eq 'Export'){& $dma 23 ($exportOffset+$momentAt+$site.KmOffset) 18 $offKms $site.KmBytes}
                if($b -ge 0){ & $dma 25 ($coefOffset+($b*6+$st)*$kmsBytes) 18 $offKms $kmsBytes }
                if($AdaInMode -ne 'Constants'){& $zeroRecord $offMoments}
                $convSource=if($half -eq 0){$offResidual}else{$offConv}
                $convLabel="body_conv_b$($blk.Body)_d$(if($half -eq 0){$dilation}else{1})$sfx"
                for($start=0;$start -lt $tiles;$start+=$batch){
                    $count=[math]::Min($batch,$tiles-$start)
                    $first=[math]::Max(0,$start-1);$last=[math]::Min($tiles,$start+$count+1)
                    if($start -eq 0){ & $mark 'Unmarked' -site 36; & $fill $offWin 1 0x80008000L; & $mark 'Unmarked' -site 37; & $fill $offLow 1 0 }
                    if($start+$count -eq $tiles){ & $mark 'Unmarked' -site 38; & $fill ($offWin+($count+1)*$tileBytes) 1 0x80008000L; & $mark 'Unmarked' -site 39; & $fill ($offLow+($count+1)*$tileBytes) 1 0 }
                    & $parallel "body_turns$sfx" @(($convSource+$first*$tileBytes),($offWin+($first-$start+1)*$tileBytes),($offLow+($first-$start+1)*$tileBytes),$offKms) @($true,$true,$true,$false) ($last-$first)
                    & $mark 'AdaInSnake'
                    if($RuntimeFrames){
                        & $padCapacity ($offWin+($first-$start+1)*$tileBytes) $first ($last-$first) 0x8000
                        & $padCapacity ($offLow+($first-$start+1)*$tileBytes) $first ($last-$first) 0
                    }
                    if($last -eq $tiles){ & $mark 'Unmarked' -site 40; & $padRows ($offWin+($tiles-$start)*$tileBytes) 0x8000; & $mark 'Unmarked' -site 41; & $padRows ($offLow+($tiles-$start)*$tileBytes) 0 }
                    & $mark 'Unmarked' -site 42; & $sync
                    if($b -ge 0 -and $b*6+$st -eq $StopAfterStage -and $start -eq 0 -and $DumpPoint -eq 'Windows'){ & $dma 25 $finalOffset 18 $offWin (($batch+2)*[long]$tileBytes); & $dma 25 ($finalOffset+($batch+2)*[long]$tileBytes) 18 $offLow (($batch+2)*[long]$tileBytes); $stopped=$true; break }
                    & $ptr 0 18 ($offWin+$tileBytes); & $ptr 1 18 ($offLow+$tileBytes); & $ptr 2 18 $offWeights; & $ptr 3 18 ($offParams+$tablesAt); & $imm 4 $count; & $ptr 5 18 $offPlanes
                    & $call $convLabel; & $mark 'HmxConv'
                    & $mark 'Unmarked' -site 43; & $sync
                    if($b -ge 0 -and $b*6+$st -eq $StopAfterStage -and $start -eq 0 -and $DumpPoint -eq 'Planes'){ & $dma 25 $finalOffset 18 $offPlanes (6L*$planeStride); $stopped=$true; break }
                    $hasLast=($start+$count -eq $tiles)
                    if($half -eq 0){
                        & $parallel "body_combine_conv$sfx" @($offPlanes,($offConv+$start*$tileBytes),($offParams+$ratiosAt)) @($true,$true,$false) $count
                        & $mark 'Combine'
                        if($hasLast){ & $mark 'Unmarked' -site 44; & $padRows ($offConv+($tiles-1)*$tileBytes) 0x8000 }
                        if($RuntimeFrames){ & $padCapacity ($offConv+$start*$tileBytes) $start $count 0x8000 }
                        & $moments ($offConv+$start*$tileBytes) $count
                    } else {
                        & $parallel "body_combine_residual$sfx" @($offPlanes,($offResidual+$start*$tileBytes),($offParams+$ratiosAt)) @($true,$true,$false) $count
                        & $mark 'Combine'
                        if($hasLast){ & $mark 'Unmarked' -site 45; & $padRows ($offResidual+($tiles-1)*$tileBytes) 0x8000 }
                        if($RuntimeFrames){ & $padCapacity ($offResidual+$start*$tileBytes) $start $count 0x8000 }
                        if($p -lt 2){ & $moments ($offResidual+$start*$tileBytes) $count }
                    }
                }
                if($b -ge 0 -and $b*6+$st -eq $StopAfterStage -and -not $stopped){
                    & $mark 'Unmarked' -site 46; & $sync; & $dma 25 $finalOffset 18 $(if($half -eq 0){$offConv}else{$offResidual}) $tensorBytes; $stopped=$true
                }
            }
        }
        if($b -lt 0 -and -not $stopped){ & $mark 'Boundary' "Ups$Channels" }
        if($b -lt 0 -and -not $stopped -and $front10){ & $front10Ups }
        elseif($b -lt 0 -and -not $stopped){ & $frontUps }
        elseif($b -lt $branches-1 -and -not $stopped){ & $mark 'Unmarked' -site 47; & $sync; & $dma 25 ($ddrBase+$b*$stride) 18 $offResidual $tensorBytes }
    }
    # One block: its output is the final tensor.
    if(-not $stopped -and -not $withMean){ & $mark 'Unmarked' -site 48; & $sync; & $dma 25 $finalOffset 18 $offResidual $tensorBytes }
    # Three-branch mean in two chunks: branches 0 and 1 come back from DDR into the free C region.
    if(-not $stopped -and $withMean){
    & $mark 'Boundary' "Mean$Channels"
    & $mark 'Unmarked' -site 49; & $sync
    $chunk=[int][math]::Ceiling($tiles/2)
    for($j=0;$j*$chunk -lt $tiles;$j++){
        $chunkTiles=[math]::Min($chunk,$tiles-$j*$chunk)
        & $dma 18 $offConv 25 ($ddrBase+$j*$chunk*$tileBytes) ($chunkTiles*$tileBytes)
        & $dma 18 ($offConv+$chunk*$tileBytes) 25 ($ddrBase+$stride+$j*$chunk*$tileBytes) ($chunkTiles*$tileBytes)
        & $parallel "body_mean$sfx" @($offConv,($offConv+$chunk*$tileBytes),($offResidual+$j*$chunk*$tileBytes),$offConv) @($true,$true,$true,$true) $chunkTiles
        & $mark 'Mean'; & $mark 'Unmarked' -site 50; & $sync
        & $dma 25 ($finalOffset+$j*$chunk*$tileBytes) 18 $offConv ($chunkTiles*$tileBytes)
    }
    }
    if($Tail){ . $tailSteps }
    } }
    if($DocumentStream){$s.Add(@{Op='label';Name='document_tail_end'}); $s.Add(@{Op='load';d=23;s=29;Offset=60})}
    if($ValidPcmSpans){$s.Add(@{Op='label';Name='valid_pcm_exit'})}
    if($DocumentStream){
        $s.Add(@{Op='load';d=4;s=29;Offset=52}); $s.Add(@{Op='imm';d=5;i=1})
        $s.Add(@{Op='eq';d=0;s=4;t=5}); $s.Add(@{Op='jump-p';u=0;Label='document_publish'})
        & $jump 'document_exit'
        $s.Add(@{Op='label';Name='document_publish'}); & $call 'body_stream_publish'
        $s.Add(@{Op='load';d=4;s=29;Offset=56})
        $s.Add(@{Op='sub';d=5;s=20;t=4})
        & $imm 6 $streamSlotBytes
        $s.Add(@{Op='sub';d=5;s=6;t=5}); $s.Add(@{Op='add';d=20;s=4;t=5})
        & $call 'document_next'
        $s.Add(@{Op='label';Name='document_exit'})
    }
    & $poolStop
    & $mark 'Boundary' 'Exit'
    if($PmuEvents){
        $s.Add(@{Op='imm';d=0;i=0}); $s.Add(@{Op='imm';d=1;i=0}); $s.Add(@{Op='imm';d=2;i=0}); if($pmuCounters){ $s.Add(@{Op='trap0';i=0x4a}) }
        & $ptr 2 25 $pmuOffset; & $imm 4 0x31554D50L; $s.Add(@{Op='store';s=2;t=4;Offset=0})
    }
    $s.Add(@{Op='hwticks';d=0});$s.Add(@{Op='store-d';s=23;t=26;Offset=0});$s.Add(@{Op='store-d';s=23;t=0;Offset=8})
    $s.Add(@{Op='sub';d=0;s=25;t=23});& $imm 1 $finalOffset;$s.Add(@{Op='add';d=0;s=0;t=1});$s.Add(@{Op='store';s=23;t=0;Offset=40})
    $s.Add(@{Op='imm';d=0;i=$(if($Tail -or $GenericHarness -or -not $withMean){1}else{19})});$s.Add(@{Op='store';s=23;t=0;Offset=44})
    foreach($r in 16,18,20,22,24,26){$s.Add(@{Op='load-d';d=$r;s=29;Offset=(($r-16)*4)})}
    $s.Add(@{Op='dealloc-return'})
    # Spin limit ran out: every thread has left its program. Let queued DMA land, stop the pool, take the lock back if it
    # is free (the wrapper releases it), and return the failure in the completion word.
    if($SpinLimitMs){
        $s.Add(@{Op='label';Name='spin_failed'}); $s.Add(@{Op='dmwait';d=0})
        if($DocumentStream){$s.Add(@{Op='load';d=23;s=29;Offset=60})}
        & $poolStop
        & $matrixTry
        $s.Add(@{Op='hwticks';d=0}); $s.Add(@{Op='store-d';s=23;t=26;Offset=0}); $s.Add(@{Op='store-d';s=23;t=0;Offset=8})
        & $ptr 8 25 ($poolOffset+512); $s.Add(@{Op='load';d=9;s=8;Offset=0}); & $imm 0 0x53500000L; $s.Add(@{Op='add';d=0;s=0;t=9})
        $s.Add(@{Op='store';s=23;t=0;Offset=44})
        foreach($r in 16,18,20,22,24,26){$s.Add(@{Op='load-d';d=$r;s=29;Offset=(($r-16)*4)})}
        $s.Add(@{Op='dealloc-return'})
    }

    if($DocumentStream){
        Add-PowerMLDocumentStreamBodies -Steps $s -ValidPcmOffset $validPcmOffset -PcmOffset $streamPcmOffset -TablesOffset $streamTablesOffset `
            -MaxSamples (5*($sections[1].Frames-1)) -CoefficientsOffset $hostCoefficientsOffset -CoefficientsBytes $kmsAt
    }

    $foldedTables=[Collections.Generic.List[object]]::new(); $pairAverages=[Collections.Generic.List[object]]::new()
    $bodies=[Collections.Generic.List[object]]::new()
    for($section=0;$section -lt $sections.Count;$section++){
    if($sections.Count -gt 1){ . $bind $section }
    $foldHere=$FoldGroups -and $WeightPlanes -eq 1 -and $sectionSchedule -eq 'Backward' -and $sfx -cnotlike '*_c256'
    if($foldHere){ foreach($g in $tileStages){ $foldedTables.Add([pscustomobject]@{Offset=[long]$g.RecordOffset+$tablesAt;Rest=[long]$g.RecordOffset+$ratiosAt+1024;Channels=$Channels}) } }
    if($shortened){ $g=$tileStages[1]; $pairAverages.Add([pscustomobject]@{Convolution='noise_res.1 stage 1';Channels=$Channels;Tables=[long]$g.RecordOffset+$tablesAt;Ratios=[long]$g.RecordOffset+$ratiosAt;RatioForm='Words';Shifts=-1L}) }
    if($SkipPairs -and $sfx -ceq '_n256'){ $pairAverages.Add([pscustomobject]@{Convolution='noise_convs.0';Channels=$Channels;Tables=[long]$sec.ConvTables;Ratios=[long]$sec.ConvTables+12288;RatioForm='HalfwordVectors';Shifts=[long]$sec.ConvTables+13312}) }
    $onePassHere=$OnePass -and $WeightPlanes -eq 1 -and $sfx -clike '*_c256'
    if($ContinuousFill){ if($ControllerContact){ throw 'The continuous fill has no controller input.' }; $bodies.Add(@("body_turns$sfx",@(New-KokoroAdaInSnakeContinuousSteps -NextLabel $(if($FillSetupOnce){"body_turns${sfx}_next"}) -OnePass:$onePassHere -Channels $Channels -LabelPrefix "adainsnaketurns$sfx"))) }
    else { $bodies.Add(@("body_turns$sfx",@(& $fillPackets @(New-KokoroAdaInSnakeTurnsSteps -OnePass:$onePassHere -HighPlaneOnly:($RoundedKernels -and $WeightPlanes -eq 1 -and $sfx -notlike '*_c256') -TurnsBits 22 -Channels $Channels -LabelPrefix "adainsnaketurns$sfx" -ControllerContact:$ControllerContact -Pipelined:$RoundedKernels)))) }
    if($AdaInMode -eq 'Constants'){
        $bodies.Add(@("body_constant$sfx",@(New-KokoroAdaInConstantCoefficientsLoopSteps -Channels $Channels -Turns -LabelPrefix "turnsconstant$sfx")))
    } else {
        $bodies.Add(@("body_moments$sfx",@(New-KokoroAdaInMoments16Steps -Channels $Channels -LabelPrefix "adainmoments16$sfx")))
        $bodies.Add(@("body_coeff$sfx",@(New-KokoroAdaInTurnsCoefficientsSteps -Channels $Channels -LabelPrefix "turnscoeff$sfx")))
    }
    $combineGroups=if($foldHere){@{Groups=1}}elseif($WeightPlanes -eq 2){@{Groups=3;Group3Shifts=$true}}else{@{Groups=2}}
    $convPlanes=if($WeightPlanes -eq 2){@{WeightPlanes=2}}else{@{WeightPlanes=1;TableGroups=3}}
    if($ContinuousCombine -and $foldHere){ $bodies.Add(@("body_combine_conv$sfx",@(New-KokoroPlaneCombineContinuousSteps -Mode Conv -Channels $Channels -PlaneStride $planeStride -LabelPrefix "combineconv$sfx"))) }
    else { $bodies.Add(@("body_combine_conv$sfx",@(& $packets @(New-KokoroPlaneCombineSteps -OnePass:$onePassHere -Mode Conv -Channels $Channels @combineGroups -PlaneStride $planeStride -LabelPrefix "combineconv$sfx")))) }
    # ups.0 convolves both weight planes: with one resblock weight plane its combine is the three-group form.
    if($front10 -and $WeightPlanes -eq 1){ $bodies.Add(@("body_combine_front$sfx",@(if($ContinuousFront){ New-KokoroPlaneCombineContinuousSteps -Mode Conv -Channels $Channels -Groups 3 -PlaneStride $frontStride -LabelPrefix "combinefront$sfx" } else { & $packets @(New-KokoroPlaneCombineSteps -Mode Conv -Channels $Channels -Groups 3 -Group3Shifts -PlaneStride $frontStride -LabelPrefix "combinefront$sfx") }))) }
    $bodies.Add(@("body_combine_residual$sfx",@(& $packets @(New-KokoroPlaneCombineSteps -OnePass:$onePassHere -Mode Residual -Channels $Channels @combineGroups -PlaneStride $planeStride -LabelPrefix "combineresidual$sfx"))))
    if($sectionSchedule -ne 'Layer'){
        # This section's thread programs (body_lockstep_t<k><suffix>_s<run>).
        if($pull -and -not $KernelsOnly){ $mainSteps=$s; $s=[Collections.Generic.List[hashtable]]::new(); $marksOff=$true; & $matrixProgram; $bodies.Add(@("body_matrix$sfx",$s.ToArray()))
            if($JoinedTail -and $sfx -ceq '_c128'){ $s=[Collections.Generic.List[hashtable]]::new(); $tailJoin=$true; & $matrixProgram; $tailJoin=$false; $bodies.Add(@("body_matrix${sfx}_j",$s.ToArray())) }; $s=$mainSteps; $marksOff=$false }
        if($sectionSchedule -eq 'Backward'){ foreach($pair in $lockstepBodies){ if($pair[0] -cmatch "^body_lockstep_t\d+$([regex]::Escape($sfx))_s"){ $bodies.Add($pair) } } }
        # A computed source's noise_convs convolves both weight planes: its sum is the three-group combine.
        if($sec.Source){ $bodies.Add(@("body_combine_noise$sfx",@(if($ContinuousFront){ New-KokoroPlaneCombineContinuousSteps -Mode Residual -Channels $Channels -Groups 3 -PlaneStride $frontStride -LabelPrefix "combinenoise$sfx" } else { & $packets @(New-KokoroPlaneCombineSteps -Mode Residual -Channels $Channels -Groups 3 -Group3Shifts -PlaneStride $frontStride -ZeroResidual -LabelPrefix "combinenoise$sfx") }))) }
        # A body over three branches: the inner body for branch 0 with the caller's r0 to r5, then for branches 1 and 2
        # with each argument advanced by its branch stride (bytes; 0 keeps it). Arguments live in the frame between calls.
        $branchBodies={param([string]$name,[string]$inner,[long[]]$strides)
            $w=[Collections.Generic.List[hashtable]]::new()
            $w.Add(@{Op='allocframe';Bytes=32})
            if($RoundedKernels){ foreach($k in 0,2,4){$w.Add(@{Op='store-d';s=29;t=$k;Offset=(4*$k)})} }
            else { for($k=0;$k -lt 6;$k++){ $w.Add(@{Op='store';s=29;t=$k;Offset=(4*$k)}) } }
            for($b=0;$b -lt $branches;$b++){
                if($b -gt 0){
                    if($RoundedKernels){ foreach($k in 0,2,4){$w.Add(@{Op='load-d';d=$k;s=29;Offset=(4*$k)})} }
                    for($k=0;$k -lt 6;$k++){
                        $delta=$b*$strides[$k]
                        if(-not $RoundedKernels){ $w.Add(@{Op='load';d=$k;s=29;Offset=(4*$k)}) }
                        if(!$delta){continue}
                        if($RoundedKernels -and $delta -ge -32768 -and $delta -le 32767){$w.Add(@{Op='addi';d=$k;s=$k;i=$delta});continue}
                        $u=[long]([uint32]($delta -band 0xffffffffL))
                        $w.Add(@{Op='lo';x=15;i=($u -band 65535)})
                        $w.Add(@{Op='hi';x=15;i=($u -shr 16)})
                        $w.Add(@{Op='add';d=$k;s=$k;t=15})
                    }
                }
                $pc=@{Op='add-pc';d=14;i=0}; $lo=@{Op='lo';x=15;i=0}; $hi=@{Op='hi';x=15;i=0}
                $w.Add($pc); $w.Add($lo); $w.Add($hi); $w.Add(@{Op='add';d=14;s=14;t=15}); $w.Add(@{Op='callr';s=14}); $calls.Add(@{pc=$pc;low=$lo;high=$hi;label=$(if($b -and $FillSetupOnce -and $inner -clike 'body_turns*'){"${inner}_next"}else{$inner})})
            }
            $w.Add(@{Op='dealloc-return'})
            , @($name,$w.ToArray())
        }
        # Fill: source ring tile, conv-input tiles (high, low), K/M/S, count, mirror delta; the input ring is shared by the
        # branches (stride 0). Combines: planes, target ring tile, record, count, residual source.
        if($leveled){
            # r2 table of four (first tile from the span's, bank), then the span's first tile; r5 tile, r3 the stage's K/M/S in
            # bank 0: the last entry at or below the tile, by signed 32-bit differences, so the count may wrap.
            $w=[Collections.Generic.List[hashtable]]::new(); $w.Add(@{Op='load';d=8;s=2;Offset=32}); $w.Add(@{Op='load';d=9;s=2;Offset=4}); $w.Add(@{Op='sub';d=8;s=5;t=8})
            for($e=1;$e -lt 4;$e++){ $w.Add(@{Op='load';d=7;s=2;Offset=(8*$e)}); $w.Add(@{Op='gt';d=0;s=7;t=8}); $w.Add(@{Op='jump-p';u=0;Label="body_levels${sfx}_found"}); $w.Add(@{Op='load';d=9;s=2;Offset=(8*$e+4)}) }
            $w.Add(@{Op='label';Name="body_levels${sfx}_found"}); $u=6L*$branches*$kmsBytes; $w.Add(@{Op='lo';x=7;i=($u -band 65535)}); $w.Add(@{Op='hi';x=7;i=($u -shr 16)})
            $w.Add(@{Op='mpyi';d=9;s=9;t=7}); $w.Add(@{Op='add';d=3;s=3;t=9}); $w.Add(@{Op='return'}); $bodies.Add(@("body_levels$sfx",$w.ToArray()))
            # The fill one tile at a time, so that a switch may fall between two tiles of one call.
            $leveledFill={param([string]$inner)
                $w=[Collections.Generic.List[hashtable]]::new(); $name=$inner.Substring(0,$inner.Length-$sfx.Length)+$leveled+$sfx; $again="${name}_tile"; $w.Add(@{Op='allocframe';Bytes=32})
                $w.Add(@{Op='label';Name=$again}); foreach($k in 0,2,4){ $w.Add(@{Op='store-d';s=29;t=$k;Offset=(4*$k)}) }
                foreach($target in "body_levels$sfx",$inner){
                    if($target -ceq $inner){ $w.Add(@{Op='imm';d=4;i=1}); $w.Add(@{Op='imm';d=5;i=0}) }
                    $pc=@{Op='add-pc';d=14;i=0}; $lo=@{Op='lo';x=15;i=0}; $hi=@{Op='hi';x=15;i=0}
                    $w.Add($pc); $w.Add($lo); $w.Add($hi); $w.Add(@{Op='add';d=14;s=14;t=15}); $w.Add(@{Op='callr';s=14}); $calls.Add(@{pc=$pc;low=$lo;high=$hi;label=$target}) }
                foreach($k in 0,2,4){ $w.Add(@{Op='load-d';d=$k;s=29;Offset=(4*$k)}) }
                $w.Add(@{Op='addi';d=0;s=0;i=$tileBytes}); $w.Add(@{Op='addi';d=1;s=1;i=$tileBytes}); $w.Add(@{Op='addi';d=5;s=5;i=1}); $w.Add(@{Op='addi';d=4;s=4;i=-1})
                $w.Add(@{Op='imm';d=7;i=0}); $w.Add(@{Op='gtu';d=0;s=4;t=7}); $w.Add(@{Op='jump-p';u=0;Label=$again}); $w.Add(@{Op='dealloc-return'})
                , @($name,$w.ToArray()) }
            $bodies.Add((& $leveledFill "body_turns$sfx"))
        }
        if($sectionSchedule -eq 'Backward'){ if($ContinuousFill){ $bodies.Add(@("body_turns_mirror$sfx",@(New-KokoroAdaInSnakeContinuousSteps -NextLabel $(if($FillSetupOnce){"body_turns_mirror${sfx}_next"}) -Channels $Channels -LabelPrefix "adainsnaketurnsmirror$sfx" -MirrorDelta (-$ringBytes)))) } else { $bodies.Add(@("body_turns_mirror$sfx",@(& $fillPackets @(New-KokoroAdaInSnakeTurnsSteps -HighPlaneOnly:($RoundedKernels -and $WeightPlanes -eq 1 -and $sfx -notlike '*_c256') -TurnsBits 22 -Channels $Channels -LabelPrefix "adainsnaketurnsmirror$sfx" -ControllerContact:$ControllerContact -Pipelined:$RoundedKernels -MirrorDelta (-$ringBytes))))) } }
        if($ContinuousCombine -and $foldHere){ $bodies.Add(@("body_combine_residual_separate$sfx",@(New-KokoroPlaneCombineContinuousSteps -Mode Residual -Channels $Channels -PlaneStride $planeStride -LabelPrefix "combineresidualseparate$sfx"))) }
        else { $bodies.Add(@("body_combine_residual_separate$sfx",@(& $packets @(New-KokoroPlaneCombineSteps -OnePass:$onePassHere -Mode Residual -Channels $Channels @combineGroups -PlaneStride $planeStride -LabelPrefix "combineresidualseparate$sfx" -SeparateResidual)))) }
        foreach($sharing in @(@('shared',0L),@('branch',$ringBytes))){
            $bodies.Add((& $branchBodies "body_turnsB_$($sharing[0])$sfx" "body_turns$sfx" @($sharing[1],$fillBytes,$fillBytes,(6L*$kmsBytes),0L,0L)))
            if($leveled){ $bodies.Add((& $leveledFill "body_turnsB_$($sharing[0])$sfx")); if($sectionSchedule -eq 'Backward'){ $bodies.Add((& $leveledFill "body_turnsB_$($sharing[0])_mirror$sfx")) } }
            if($sectionSchedule -eq 'Backward'){ $bodies.Add((& $branchBodies "body_turnsB_$($sharing[0])_mirror$sfx" "body_turns_mirror$sfx" @($sharing[1],$fillBytes,$fillBytes,(6L*$kmsBytes),0L,0L))) }
            $bodies.Add((& $branchBodies "body_combine_residualB_$($sharing[0])$sfx" "body_combine_residual_separate$sfx" @($planesStride,$ringBytes,(6L*$recordBytes),0L,0L,$sharing[1])))
        }
        $bodies.Add((& $branchBodies "body_combine_convB$sfx" "body_combine_conv$sfx" @($planesStride,$ringBytes,(6L*$recordBytes),0L,0L,0L)))
        for($branch=0;$branch -lt $branches;$branch++){ for($st=0;$st -lt 6;$st++){ $bodies.Add(@("body_convB_b${branch}_s$st$sfx",@(New-KokoroHmxConvPlanesSteps -FirstGroupOnly:$foldHere -OnePass:$onePassHere -LowByteOnlyGroup3 -InputChannels $Channels -OutputChannels $Channels -Kernel $sectionKernels[$branch] -Dilation $(if($st % 2){1}else{1+$st}) @convPlanes -PlaneStride $planeStride -TapDelay (& $tapDelay $branch $st) -LabelPrefix "g16b_b${branch}_s$st$sfx"))) } }
    }
    $bodies.Add(@("body_mean$sfx",@(& $packets @(New-KokoroBranchMean16Steps -Channels $Channels -LabelPrefix "branchmean16$sfx"))))
    for($b=0;$b -lt $branches;$b++){foreach($d in 1,3,5){$bodies.Add(@("body_conv_b${b}_d$d$sfx",@(New-KokoroHmxConvPlanesSteps -OnePass:$onePassHere -LowByteOnlyGroup3 -InputChannels $Channels -OutputChannels $Channels -Kernel $sectionKernels[$b] -Dilation $d @convPlanes -PlaneStride $planeStride -LabelPrefix "g16_b${b}_d$d$sfx")))}}
    if($front10){
        $bodies.Add(@('body_conv_front10_noise',@(New-KokoroHmxConvPlanesSteps -LowByteOnlyGroup3 -InputChannels 256 -OutputChannels 256 -Kernel 3 -Dilation 1 -WeightPlanes 2 -PlaneStride $frontStride -ActivePanels @(2,3,4,8,9,10,11,12,16,17,18) -LabelPrefix 'g16tn')))
        $bodies.Add(@('body_conv_front10_up_early',@(New-KokoroHmxConvPlanesSteps -LowByteOnlyGroup3 -InputChannels 512 -OutputChannels 256 -Kernel 3 -Dilation 1 -WeightPlanes 2 -PlaneStride $frontStride -ActivePanels (0..31) -LabelPrefix 'g16tu_early')))

        $bodies.Add(@('body_conv_front10_up_late',@(New-KokoroHmxConvPlanesSteps -LowByteOnlyGroup3 -InputChannels 512 -OutputChannels 256 -Kernel 3 -Dilation 1 -WeightPlanes 2 -PlaneStride $frontStride -ActivePanels (16..47) -LabelPrefix 'g16tu_late')))
        $bodies.Add(@('body_leaky_up',@(& $packets @(New-KokoroLeakyRelu16Steps -Slope 0.1 -LabelPrefix 'leakyup'))))
        $bodies.Add(@('body_front10_interleave',@(& $packets @(New-KokoroPhaseInterleaveSteps -Phases 10 -Channels 256))))
        $bodies.Add(@('body_front10_add',@(& $packets @(New-KokoroResidualAdd16Steps -Channels 256))))
    }
    elseif($Front){
        $bodies.Add(@('body_conv_front_noise',@(New-KokoroHmxConvPlanesSteps -LowByteOnlyGroup3 -InputChannels 64 -OutputChannels 128 -Kernel 3 -Dilation 1 -WeightPlanes 2 -PlaneStride $frontStride -ActivePanels @(2) -LabelPrefix 'g16fn')))
        $bodies.Add(@('body_conv_front_up_early',@(New-KokoroHmxConvPlanesSteps -LowByteOnlyGroup3 -InputChannels 256 -OutputChannels 256 -Kernel 3 -Dilation 1 -WeightPlanes 2 -PlaneStride $frontStride -ActivePanels (0..15) -LabelPrefix 'g16fu_early')))

        $bodies.Add(@('body_conv_front_up_late',@(New-KokoroHmxConvPlanesSteps -LowByteOnlyGroup3 -InputChannels 256 -OutputChannels 256 -Kernel 3 -Dilation 1 -WeightPlanes 2 -PlaneStride $frontStride -ActivePanels (8..23) -LabelPrefix 'g16fu_late')))
        $bodies.Add(@('body_combine_conv256',@(if($ContinuousFront){ New-KokoroPlaneCombineContinuousSteps -Mode Conv -Channels 256 -Groups 3 -PlaneStride $frontStride -LabelPrefix 'combine256' } else { & $packets @(New-KokoroPlaneCombineSteps -Mode Conv -Channels 256 -Groups 3 -Group3Shifts -PlaneStride $frontStride -LabelPrefix 'combine256') })))
        foreach($phasePair in $(if($RoundedKernels){0..2})){
            $bodies.Add(@("body_front_interleave_$phasePair",@(
                @{Op='asl-i';d=3;s=2;i=4}
                @{Op='imm';d=2;i=$phasePair}
                @{Op='eq';d=0;s=0;t=0}
                @{Op='jump-p';u=0;Label='body_front_interleave'}
            )))
        }
        $bodies.Add(@('body_front_interleave',@(& $packets @(New-KokoroFrontInterleaveSteps))))
        $bodies.Add(@('body_front_add',@(& $packets @(New-KokoroFrontAddSteps))))
    }
    if($Tail){
        foreach($pair in (Get-KokoroGeneratorTail16Bodies -PlaneStride $tailLayout.PlaneStride -SpectrumLowDelta ($tailLayout.Regions.SpectrumLow.Offset-$tailLayout.Regions.Spectrum.Offset))){
            if($VectorPackets -and $pair[0] -in 'body_leaky','body_combine','body_pcm_combine','body_spectrum'){ $pair[1]=Group-HexagonPackets $pair[1] }
            $bodies.Add($pair)
        }
        if($JoinedTail){
            foreach($pair in (Get-KokoroGeneratorTail16Bodies -PlaneStride $joinStride -SpectrumLowDelta ($tileRegions.TailSpectrumLow-$tileRegions.TailSpectrum))){
                if($pair[0] -notin 'body_conv_post','body_planes_spectrum','body_conv_istft','body_pcm_combine_pack'){ continue }
                $bodies.Add(@("$($pair[0])_j",@(foreach($step in $pair[1]){ $one=$step.Clone(); foreach($key in 'Name','Label'){ if($one.Contains($key)){ $one[$key]="$($one[$key])_j" } }; $one })))
            }
        }
    }
    }
    if($Decoder){ foreach($pair in (Get-KokoroDecoder16Bodies -Job $decJob)){ $bodies.Add($pair) } }
    if($Source){
        foreach($pair in (Get-KokoroHarmonicSource16Bodies -ParallelLayout $(if($parallelEmitter){$sourceLayout}) -PlaneStride $sourceLayout.Stft.PlaneStride -SeededNoise:$SeededNoise -Chunked:($chunkTilesOfSource -gt 0) -VectorPackets:$VectorPackets)){ if($VectorPackets -and $pair[0] -in 'body_stft_window','body_combine_stft','body_stft_polar'){ $pair[1]=Group-HexagonPackets $pair[1] }; $bodies.Add($pair) }
        $bodies.Add(@('body_har_phase_major',@(& $packets @(New-KokoroHarPhaseMajor16Steps -Phases 6))))
        $bodies.Add(@('body_har_phase_major_tiles',@(& $packets @(New-KokoroHarPhaseMajor16Steps -Phases 6 -TileBatch -LabelPrefix 'harphasemajor16tiles'))))
        $bodies.Add(@('body_har_phase_major_last',@(& $packets @(New-KokoroHarPhaseMajor16Steps -Phases 1 -LabelPrefix 'harphasemajor16last'))))
    }
    foreach($pair in $spanBodies){ $bodies.Add($pair) }
    foreach($entry in $padBodies){
        $width,$halfword=$entry.Split(','); $name="body_padcapacity_${width}_$halfword"
        $bodies.Add(@($name,@(New-KokoroPadCapacity16Steps -Channels ([int]$width) -Halfword ([int]$halfword) -LabelPrefix $name)))
    }
    if($historyWrappers.Count){
        [string[]]$wrapperNames=$historyWrappers.Keys; [array]::Sort($wrapperNames); foreach($name in $wrapperNames){ $bodies.Add(@($name,$historyWrappers[$name])) }
        $cp=[Collections.Generic.List[hashtable]]::new()
        $cp.Add(@{Op='loop0-r';s=9;Label='history_copy_next'})
        $cp.Add(@{Op='label';Name='history_copy_next'})
        $cp.Add(@{Op='vload';d=0;s=7;Offset=-1024})
        for($k=1;$k -lt 16;$k++){
            $cp.Add(@{Op='vload';d=$k;s=7;Offset=(128*$k-1024);Pack=1})
            $cp.Add(@{Op='vstore';s=8;t=($k-1);Offset=(128*($k-1)-1024)})
        }
        $cp.Add(@{Op='vstore';s=8;t=15;Offset=896})
        $cp.Add(@{Op='addi';d=7;s=7;i=2048;Pack=1});$cp.Add(@{Op='addi';d=8;s=8;i=2048})
        $cp.Add(@{Op='endloop0'});$cp.Add(@{Op='return'})
        $bodies.Add(@('history_copy_croutons',$cp.ToArray()))
    }
    # The kernels alone: what the files in src/kernels make for this generator, by name. The job's own bodies are not among them.
    $kernelBodies=@(foreach($pair in $bodies){ if($pair[0] -cnotmatch '^(body_lockstep_|body_matrix_|body_span_|body_padcapacity_|history_)' -and -not $historyWrappers.Contains($pair[0])){ ,$pair } })
    if($KernelsOnly){ foreach($c in $calls){ $c.pc.CallTo=$c.label; $c.low.CallPart=1; $c.high.CallPart=1 }; return $kernelBodies }
    # The closing spans run on to the end of the job's own code (the bodies follow).
    # Passes after the span loop move steps, so the closing spans are marked by labels and found again at the end.
    if($SpanEndFromProducer){ $s.Add(@{Op='label';Name='stream_closing_to'}) }
    foreach($pair in $bodies){$s.Add(@{Op='label';Name=$pair[0]});foreach($step in $pair[1]){$s.Add($step)}}
    if($HvxThreads -gt 1){
        # hvx_worker(r0 = its pool slot): r16 slot, r17 pool block, r18 last sequence seen, r19 zero, r20 body.
        $loop=& $label; $idle=& $label; $done=& $label; $quit=& $label
        $s.Add(@{Op='label';Name='hvx_worker'})
        $s.Add(@{Op='addi';d=16;s=0;i=0}); $s.Add(@{Op='load';d=17;s=16;Offset=32}); $s.Add(@{Op='imm';d=18;i=0}); $s.Add(@{Op='imm';d=19;i=0})
        $s.Add(@{Op='imm';d=0;i=1}); $s.Add(@{Op='imm';d=5;i=0}); $s.Add(@{Op='trap0';i=0x55})
        $s.Add(@{Op='store';s=16;t=0;Offset=52})
        $s.Add(@{Op='label';Name=$loop})
        $s.Add(@{Op='load';d=0;s=17;Offset=0}); $s.Add(@{Op='eq';d=0;s=0;t=18}); $s.Add(@{Op='jump-p';u=0;Label=$idle})
        $s.Add(@{Op='addi';d=18;s=0;i=0})
        $s.Add(@{Op='load';d=1;s=17;Offset=4}); $s.Add(@{Op='gtu';d=0;s=1;t=19}); $s.Add(@{Op='jump-p';u=0;Label=$quit})
        $s.Add(@{Op='load';d=5;s=16;Offset=48}); $s.Add(@{Op='eq';d=0;s=5;t=19}); $s.Add(@{Op='jump-p';u=0;Label=$done})
        foreach($k in 0..4){ $s.Add(@{Op='load';d=$k;s=16;Offset=(4*$k)}) }
        if($anyChunked){ $s.Add(@{Op='load';d=5;s=16;Offset=56}) }
        $s.Add(@{Op='load';d=20;s=16;Offset=44}); $s.Add(@{Op='callr';s=20})
        $s.Add(@{Op='syncht'})
        $s.Add(@{Op='label';Name=$done})
        $s.Add(@{Op='store';s=16;t=18;Offset=20})
        if($PoolWait -eq 'Futex'){ $s.Add(@{Op='addi';d=0;s=16;i=20}); $s.Add(@{Op='imm';d=1;i=1}); $s.Add(@{Op='trap0';i=0x11}) }
        & $jump $loop
        $s.Add(@{Op='label';Name=$idle})
        if($PoolWait -eq 'Futex'){ & $futexWait 17 18 } else { $s.Add(@{Op='pause';i=$poolPause}) }
        & $jump $loop
        $s.Add(@{Op='label';Name=$quit})
        $s.Add(@{Op='imm';d=0;i=3}); $s.Add(@{Op='imm';d=5;i=0}); $s.Add(@{Op='trap0';i=0x55})
        $s.Add(@{Op='imm';d=0;i=0}); $s.Add(@{Op='got-call';Import='qurt_thread_exit';d=14})
    }
    if($MatrixThread){
        # hmx_worker(r0 = the ready list): no HVX lock. It sleeps between regions, and runs the body each region names.
        $loop=& $label; $idle=& $label; $quit=& $label
        $s.Add(@{Op='label';Name='hmx_worker'}); $s.Add(@{Op='addi';d=17;s=0;i=0}); $s.Add(@{Op='imm';d=18;i=0})
        $s.Add(@{Op='label';Name=$loop}); $s.Add(@{Op='load';d=0;s=17;Offset=0}); $s.Add(@{Op='eq';d=0;s=0;t=18}); $s.Add(@{Op='jump-p';u=0;Label=$idle}); $s.Add(@{Op='addi';d=18;s=0;i=0})
        $s.Add(@{Op='load';d=1;s=17;Offset=4}); $s.Add(@{Op='imm';d=2;i=1}); $s.Add(@{Op='eq';d=0;s=1;t=2}); $s.Add(@{Op='jump-p';u=0;Label=$quit})
        $s.Add(@{Op='load';d=0;s=17;Offset=12}); $s.Add(@{Op='load';d=1;s=17;Offset=16}); $s.Add(@{Op='load';d=20;s=17;Offset=8}); $s.Add(@{Op='callr';s=20}); & $jump $loop
        $s.Add(@{Op='label';Name=$idle}); & $futexWait 17 18; & $jump $loop
        $s.Add(@{Op='label';Name=$quit}); $s.Add(@{Op='imm';d=0;i=0}); $s.Add(@{Op='got-call';Import='qurt_thread_exit';d=14})
    }
    if($PmuEvents -and -not $pmuCounters){
        # Clocks only: the ticks since the last mark go to the records at r0 and r1, with a count of marks in each.
        $s.Add(@{Op='label';Name='body_pmu_mark'}); $s.Add(@{Op='hwticks';d=6}); & $ptr 3 25 ($pmuOffset+64)
        $s.Add(@{Op='load';d=4;s=3;Offset=32}); $s.Add(@{Op='store';s=3;t=6;Offset=32}); $s.Add(@{Op='sub';d=6;s=6;t=4})
        foreach($r in 0,1){ $s.Add(@{Op='load';d=4;s=$r;Offset=32}); $s.Add(@{Op='add';d=4;s=4;t=6}); $s.Add(@{Op='store';s=$r;t=4;Offset=32})
            $s.Add(@{Op='load';d=4;s=$r;Offset=48}); $s.Add(@{Op='addi';d=4;s=4;i=1}); $s.Add(@{Op='store';s=$r;t=4;Offset=48}) }
        $s.Add(@{Op='return'})
    }
    elseif($PmuEvents){
        $s.Add(@{Op='label';Name='body_pmu_mark'}); $s.Add(@{Op='allocframe';Bytes=16}); $s.Add(@{Op='store';s=29;t=0;Offset=0}); $s.Add(@{Op='store';s=29;t=1;Offset=4})
        $s.Add(@{Op='imm';d=5;i=0}); $s.Add(@{Op='trap0';i=0x63})
        & $ptr 9 25 ($pmuOffset+128); for($k=0;$k -lt 8;$k++){ $s.Add(@{Op='store';s=9;t=(1+$k);Offset=(4*$k)}) }
        & $ptr 2 25 $pmuOffset; $s.Add(@{Op='load';d=4;s=2;Offset=28}); $s.Add(@{Op='or';d=4;s=4;t=0}); $s.Add(@{Op='store';s=2;t=4;Offset=28})
        & $ptr 2 25 ($pmuOffset+128); & $ptr 3 25 ($pmuOffset+64); $s.Add(@{Op='load';d=1;s=29;Offset=0}); $s.Add(@{Op='load';d=12;s=29;Offset=4})
        $s.Add(@{Op='hwticks';d=6}); $s.Add(@{Op='store-d';s=2;t=6;Offset=32})
        $s.Add(@{Op='upcycle';d=6}); $s.Add(@{Op='store-d';s=2;t=6;Offset=40})
        for($k=0;$k -lt 8;$k++){
            $s.Add(@{Op='load';d=4;s=2;Offset=(4*$k)}); $s.Add(@{Op='load';d=5;s=3;Offset=(4*$k)}); $s.Add(@{Op='sub';d=6;s=4;t=5})
            $s.Add(@{Op='load';d=7;s=1;Offset=(4*$k)}); $s.Add(@{Op='add';d=7;s=7;t=6}); $s.Add(@{Op='store';s=1;t=7;Offset=(4*$k)}); $s.Add(@{Op='store';s=3;t=4;Offset=(4*$k)})
            $s.Add(@{Op='load';d=7;s=12;Offset=(4*$k)}); $s.Add(@{Op='add';d=7;s=7;t=6}); $s.Add(@{Op='store';s=12;t=7;Offset=(4*$k)})
        }
        foreach($o in 32,40){
            $s.Add(@{Op='load-d';d=4;s=2;Offset=$o}); $s.Add(@{Op='load-d';d=6;s=3;Offset=$o}); $s.Add(@{Op='sub-d';d=8;s=4;t=6})
            $s.Add(@{Op='load-d';d=10;s=1;Offset=$o}); $s.Add(@{Op='add-d';d=10;s=10;t=8}); $s.Add(@{Op='store-d';s=1;t=10;Offset=$o}); $s.Add(@{Op='store-d';s=3;t=4;Offset=$o})
            $s.Add(@{Op='load-d';d=10;s=12;Offset=$o}); $s.Add(@{Op='add-d';d=10;s=10;t=8}); $s.Add(@{Op='store-d';s=12;t=10;Offset=$o})
        }
        $s.Add(@{Op='load';d=4;s=1;Offset=48}); $s.Add(@{Op='addi';d=4;s=4;i=1}); $s.Add(@{Op='store';s=1;t=4;Offset=48})
        $s.Add(@{Op='load';d=4;s=12;Offset=48}); $s.Add(@{Op='addi';d=4;s=4;i=1}); $s.Add(@{Op='store';s=12;t=4;Offset=48})
        $s.Add(@{Op='dealloc-return'})
    }
    $byPc=@{}
    if($RoundedKernels){ foreach($record in $calls){$byPc[$record.pc]=$record} }  # none found: every call keeps its form
    $compact=[Collections.Generic.List[hashtable]]::new()
    $converted=0
    for($index=0;$index -lt $s.Count;$index++){
        $start=$s[$index]
        $record=$byPc[$start]
        if($record -and $index+4 -lt $s.Count -and $start.d -eq 14 -and $s[$index+1] -eq $record.low -and $s[$index+2] -eq $record.high -and $s[$index+3].Op -eq 'add' -and $s[$index+3].d -eq 14 -and $s[$index+3].s -eq 14 -and $s[$index+3].t -eq 15 -and $s[$index+4].Op -eq 'callr' -and $s[$index+4].s -eq 14){
            $compact.Add(@{Op='call-direct';Label=$record.label})
            $index+=4
            $converted++
        }else{$compact.Add($start)}
    }
    $s=$compact
    $labels=@{};$pcs=[Collections.Generic.Dictionary[object,long]]::new();$pc=0L;$isa=Get-InstructionSet
    foreach($step in $s){if($step.Op -eq 'label'){if($labels.ContainsKey($step.Name)){throw "Duplicate label $($step.Name)"};$labels[$step.Name]=$pc};$pcs[$step]=$pc;$pc+=$isa.Bytes[$step.Op]}
    foreach($c in $calls){$delta=[long]([uint32](($labels[$c.label]-$pcs[$c.pc]) -band 0xffffffffL));$c.low.i=$delta -band 65535;$c.high.i=$delta -shr 16}
    # The layout describes the last main section (computed sources follow it in $sections).
    . $bind (@(for($i=0;$i -lt $sections.Count;$i++){ if(-not $sections[$i].Source){ $i } })[-1])
    $resultLayout=[ordered]@{Frames=$Frames;Tiles=$tiles;InputBytes=$totalInput;WeightBytes=$totalWeights;ParameterBytes=$totalParameters;OutputBytes=$totalOutput;VtcmBytes=$vtcmTotal;Samples=$(if($Tail){5*($Frames-1)}else{1});PcmOffset=$(if($Tail){$pcmOffset}else{256});BranchStride=$stride;FinalWorkspaceOffset=$finalOffset;CoefficientOffset=$coefOffset;ScratchOffset=$scratchOffset;CompletedStages=$(6*$branches+[int]$withMean);BatchTiles=$batch;HvxThreads=$HvxThreads;Regions=$layout.Regions}
    $resultLayout.AdaInMode=$AdaInMode
    if($ValidPcmSpans){$resultLayout.ValidPcmOffset=$validPcmOffset}
    if($DocumentStream){
        $resultLayout.StreamSlotBytes=$streamSlotBytes
        $resultLayout.StreamTablesOffset=$streamTablesOffset
        $resultLayout.StreamPcmOffset=$streamPcmOffset
    }
    $resultLayout.RoundedKernels=[bool]$RoundedKernels
    if($FoldGroups){$resultLayout.FoldedTables=$foldedTables.ToArray()}
    if($SkipPairs){$resultLayout.PairAverages=$pairAverages.ToArray()}
    $resultLayout.WeightRegions=$weightRegions.ToArray()
    $resultLayout.SourceStreams=@($sourceStreams | Where-Object { $null -ne $_ })
    $resultLayout.Spans=$spans
    $resultLayout.SpanLoop=$spanLoop; $resultLayout.SpanRejections=$spanRejections.ToArray()
if($LiveState){ $resultLayout.LiveState=[ordered]@{Pool=[long]$poolOffset;List=[long]$listOffset;Threads=$HvxThreads;LoopSpan=$(if($spanLoop){[int]$spanLoop.First}else{-1});Sections=$liveSections} }
    $resultLayout.DmaLedger=@($dmaLedger | Group-Object Section,Span,Class | ForEach-Object { $first=$_.Group[0]; [pscustomobject]@{Section=$first.Section;Span=$first.Span;Class=$first.Class;Transfers=[long]($_.Group | Measure-Object Count -Sum).Sum;Bytes=[long]($_.Group | Measure-Object Bytes -Sum).Sum} })
    # Each section's tensors in the workspace: its input after the front (fronted sections) and its output.
    $resultLayout.Sections=@(for($i=0;$i -lt $sections.Count;$i++){ . $bind $i
        [pscustomobject]@{Section=$i;Channels=$Channels;Tiles=$tiles;Bytes=$tensorBytes;InputWorkspaceOffset=$(if($Front){$r0Slot}else{-1L});FinalWorkspaceOffset=$finalOffset;SourceOf=$(if($sec.Source){[int]$sec.Of}else{-1});Schedule=$sectionSchedule;StateBytes=$(if($spanMode -and $sectionSchedule -ne 'Layer'){[long]$stateBytes}else{0L})
            InputWindowed=[bool]$workspace["$wsRole.Input"].Windowed;FinalWindowed=[bool]$workspace["$wsRole.Final"].Windowed} })
    # Span stage hand-offs: per tensor its producer, consumer, halo, window and the tiles carried into each span.
    $resultLayout.Workspace=@($workspace.Values | Select-Object Tensor,Producer,Consumer,Tiles,TileBytes,HaloBefore,HaloAfter,Windowed,WindowTiles,MaxCarry,InteriorCarries,Carries,Shifts,Origins)
    # The har tensors in the workspace: the 60x planes and the 10x front's phase-major planes.
    if($inputRingLayout){ $resultLayout.InputRing=$inputRingLayout }
    if($Source){ $resultLayout.Har=[pscustomobject]@{SixtyOffset=$har60At;SixtyBytes=2L*$har60Tiles*4096;PhaseMajorOffset=$harPmAt;PhaseMajorBytes=2L*$harPmTiles*16384} }
    if($Source){ $resultLayout.SourceNoise=[pscustomobject]@{InputOffset=$sourceIn+$sourceLayout.F0Bytes;Bytes=$sourceLayout.HalfwordBytes;Seeded=$SeededNoise.IsPresent} }
    if($ControllerContact){ $resultLayout.ControllerContact=[pscustomobject]@{Offset=$contactOffset;SensitivityBytesPerStage=8L*$Channels;ControllerOffset=$contactOffset+18L*8*$Channels;ControllerBytes=$controllerBytes;Tiles=$tiles} }
    if($PmuEvents){$resultLayout.PmuProfile=[pscustomobject]@{Categories=$pmuCategories;SiteRecordOffset=$pmuSiteOffset;SiteRecordCount=$pmuSiteRecordCount;Sites=$pmuSites;LockstepTelemetryOffset=$lockstepTelemetryOffset;LockstepThreads=$BatchTiles}}
    $resultLayout.ConstantPacking=[pscustomobject]@{Frames=$Frames;ParameterBytes=$constantsTableOffset;ConstantsTableOffset=$constantsTableOffset;
        ConstantsBytes=$momentAt;ConstantsParameterBytes=$constantsTableOffset+$momentAt;OutputBytes=$exportOffset;
        MomentSites=$momentSites.ToArray();MomentsBytes=$momentAt;KmBytes=$kmsAt;HostCoefficientsOffset=$(if($HostCoefficients){$hostCoefficientsOffset}else{-1L})}
    # Ring tags are for the span loop only; the assembler takes no extra fields.
    if($InputRing -and -not $KeepRingTags){ foreach($step in $s){ if($step.ContainsKey('Ring')){ $step.Remove('Ring') } } }
    # A merge moves code, so it resolves the calls again: each call's add-pc names its target, its lo/hi are marked.
    if($KeepRingTags){ foreach($c in $calls){ $c.pc.CallTo=$c.label; $c.low.CallPart=1; $c.high.CallPart=1 } }
    if($SpanEndFromProducer){
        $spanLoop.ClosingFrom=-1; $spanLoop.ClosingTo=-1
        for($q=0;$q -lt $s.Count;$q++){ if($s[$q].Op -ceq 'label'){ if($s[$q].Name -ceq 'stream_closing_from'){ $spanLoop.ClosingFrom=$q }; if($s[$q].Name -ceq 'stream_closing_to'){ $spanLoop.ClosingTo=$q } } }
        if($spanLoop.ClosingFrom -lt 0 -or $spanLoop.ClosingTo -lt $spanLoop.ClosingFrom){ throw 'The closing spans lost their labels.' }
    }
    [pscustomobject]@{Steps=$s.ToArray();Layout=$resultLayout;Kernels=$kernelBodies}
}

# One build for any length: the generator with -SpanEndFromProducer at three lengths a span apart, merged. Their steps are
# the same except in the closing spans (after the loop), where an immediate either steps by a constant per span or is a ring
# slot; there each becomes a function of r16 as the loop left it (kept at mailbox byte 136). The run's length is then
# Layout.Frames + Layout.Stream.SpanFrames * (spans - Layout.Spans.Count), its spans the end mark the producer writes.
function New-KokoroGenerator60x16StreamSteps {
    param([Parameter(Mandatory)][hashtable]$Options,[object[]]$Built)
    $o=$Options.Clone(); $o.SpanEndFromProducer=$true; $o.KeepRingTags=$true
    # -Built: the three builds, a span apart, made beforehand (tools/Export-LiveGenerator.ps1 makes them side by side).
    $jobs=[Collections.Generic.List[object]]::new(); $jobs.Add($(if($Built){$Built[0]}else{New-KokoroGenerator60x16RunSteps @o}))
    $first=$jobs[0].Layout; $u1=$first.SpanLoop.End; $loopSpan=$first.Spans[$first.SpanLoop.First]
    $spanFrames=32L*($loopSpan.T1-$loopSpan.T0)
    foreach($j in 1,2){ $o.Frames=$Options.Frames+$j*$spanFrames; $jobs.Add($(if($Built){$Built[$j]}else{New-KokoroGenerator60x16RunSteps @o})); if($jobs[$j].Layout.Frames -ne $o.Frames){ throw 'The builds are not a span apart.' } }
    foreach($job in $jobs[1],$jobs[2]){ if($job.Layout.SpanLoop.ClosingFrom -ne $first.SpanLoop.ClosingFrom -or $job.Layout.SpanLoop.ClosingTo -ne $first.SpanLoop.ClosingTo){throw 'Builds a span apart close at different steps.'} }
    $typed=[Collections.Generic.List[HexagonStep[]]]::new(); foreach($job in $jobs){ $typed.Add(($job.Steps -is [HexagonStep[]] ? $job.Steps : [HexagonStep]::FromTables($script:Hexagon,$job.Steps))) }
    # PSC does the merge. Where a lo/hi pair that changes was packed apart it is first brought together, the same way in all three.
    $series=[HexagonSeries]::new(); $series.From=$first.SpanLoop.ClosingFrom; $series.To=$first.SpanLoop.ClosingTo; $series.FirstCount=$u1; $series.BaseRegister=20; $series.CountAt=$first.InputRing.MailboxAt+136
    # Past the job's own code only the closing spans' lockstep bodies may change: their threads get r20 as the input base too, but
    # r14 may be live there, so it is kept in the frame (bytes 48-51, unused) meanwhile.
    $series.Scratch=14; $series.FrameSlot=48; $series.BodyPrefix='body_'; $series.MayFollow=[Collections.Generic.HashSet[string]]::new()
    foreach($step in $typed[0]){ if($step.Name -cmatch '^body_lockstep_t\d+.*_s(\d+)$' -and [int]$Matches[1] -ge $u1){ $null=$series.MayFollow.Add($step.Name) } }
    # The one other: the admitted config tile count, which the producer passes as the first build's Tiles.
    $series.AdmitValue=$first.Tiles; $series.AdmitLabel='admitted'
    $steps=[HexagonSeries]::Merge($series,$script:Hexagon,$typed[0],$typed[1],$typed[2]); $moved=$series.Moved; $gathered=$series.Gathered
    $layout=$first; $stream=[pscustomobject]@{SpanFrames=$spanFrames;ClosingSpans=($first.Spans.Count-$u1);MovedImmediates=$moved;GatheredPairs=$gathered
        Layouts=@($jobs | ForEach-Object { $_.Layout })}
    if($layout -is [Collections.IDictionary]){ $layout.Stream=$stream } else { $layout | Add-Member -NotePropertyName Stream -NotePropertyValue $stream }
    [pscustomobject]@{Steps=$steps;Layout=$layout}
}
